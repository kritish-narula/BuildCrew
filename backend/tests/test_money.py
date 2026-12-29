"""Money v2: worker keeps 100%, per-worker + per-day city fees with GST on top, Govt GST on work (flagged trades, GSTIN
exemption), card charges, launch offers (non-stacking, device guard, contractor trial), fee wallet + cash wages, daily
check-in charging, "Paisa mila" / "Nahi mila", city config + trade flags in admin. Requires the seed."""
import uuid
from datetime import timedelta

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import select

from app.config import get_settings
from app.db import SessionLocal
from app.domain import billing, cities, fees, offers, pricing
from app.domain.flows import today_ist
from app.main import app
from app.models import Assignment, Attendance, Dispute, FeeWallet, Job, Payment, User, WalletTxn
from app.security import _hits, issue_token

client = TestClient(app)
PHOTOS = ["https://picsum.photos/seed/m1/800/600", "https://picsum.photos/seed/m2/800/600"]
DESC = "Work needs doing properly; material is already on the site and water and power are available all day."
DELHI = (28.6139, 77.2090)
ADMIN = "9000000001"


@pytest.fixture(autouse=True)
def _clear():
    _hits.clear()


def tok(phone: str) -> dict:
    with SessionLocal() as db:
        return {"Authorization": f"Bearer {issue_token(db.scalar(select(User).where(User.phone == phone)))}"}


def signup(phone: str, name: str, *, device: str | None = None, ctype: str | None = None, code: str | None = None) -> dict:
    client.post("/auth/otp/request", json={"phone": phone})
    body = {"phone": phone, "code": "123456", "role": "customer", "language_code": "en"}
    if device:
        body["device_id"] = device
    if ctype:
        body["customer_type"] = ctype
    if code:
        body["referral_code"] = code
    r = client.post("/auth/otp/verify", json=body)
    assert r.status_code == 200, r.text
    h = {"Authorization": f"Bearer {r.json()['token']}"}
    client.patch("/me", headers=h, json={"name": name})
    return h


def phone() -> str:
    return "97" + str(uuid.uuid4().int)[:8]


def post_single(h, trade="electrician", city="Delhi"):
    r = client.post("/customer/jobs", headers=h, json={
        "location_lat": DELHI[0], "location_lng": DELHI[1], "address_text": "H-12 Lajpat Nagar", "city": city,
        "start_date": str(today_ist() + timedelta(days=1)),
        "work_items": [{"trade": trade, "text_description": DESC, "description_language": "en", "photo_keys": PHOTOS}]})
    assert r.status_code == 200, r.text
    return r.json()["id"]


def post_team(h, trade="helper", days=3, wage=800, city="Delhi", headcount=2):
    r = client.post("/customer/jobs", headers=h, json={
        "location_lat": DELHI[0], "location_lng": DELHI[1], "address_text": "Site 4, Okhla", "city": city, "kind": "team",
        "start_date": str(today_ist()),
        "work_items": [{"trade": trade, "text_description": DESC, "description_language": "en", "photo_keys": PHOTOS,
                        "headcount": headcount, "days": days, "daily_wage_inr": wage}]})
    assert r.status_code == 200, r.text
    return r.json()["id"]


def hire(h, worker_phone, jid, price):
    b = client.post("/worker/bids", headers=tok(worker_phone), json={"job_id": jid, "price_inr": price})
    assert b.status_code == 200, b.text
    return client.post(f"/customer/jobs/{jid}/bids/{b.json()['id']}/accept", headers=h)


def err(r):
    return r.json()["error"]["code"]


# ------------------------------------------------------------------ pure fee math
def test_fee_formula_city_days_gst_exclusive_and_worker_keeps_100():
    assert pricing.city_key("New Delhi") == "delhi" and pricing.city_key(" Gurugram ") == "gurgaon"
    assert pricing.city_key("Greater Noida") == "noida" and pricing.city_key("Pune") == "default"
    assert fees.base_fee(1, "Pune") == 3000 and fees.base_fee(4, "Pune") == 3000 + 3 * 500
    assert fees.base_fee(1, "Delhi") == 5000 and fees.base_fee(3, "faridabad") == 5000 + 2 * 500
    for city in ("Delhi", "Gurgaon", "Noida", "Faridabad", "Ghaziabad"):
        assert fees.hire_fee(city) == 5000 and fees.day_fee(city) == 500
    f = fees.compute_fees(80_000, days=3, city="Delhi")
    assert f.base_fee_paise == 6000 and f.fee_gst_paise == 1080 and f.labour_gst_paise == 0
    assert f.customer_pays_paise == 80_000 + 6000 + 1080 and f.worker_payout_paise == 80_000  # 100% to the worker
    # Govt GST on work, card charges (2% of the whole amount, half-up), offers capped at the fee
    g = fees.compute_fees(1_000_00, city="Pune", labour_gst=True, method="card")
    assert g.labour_gst_paise == 5_000 and g.labour_gst_bp == 500 and g.subtotal_paise == 100_000 + 5_000 + 3000 + 540  # 5% (s.9(5))
    assert g.card_charge_paise == (g.subtotal_paise * 200 + 5000) // 10000 and g.customer_pays_paise == g.subtotal_paise + g.card_charge_paise
    o = fees.compute_fees(50_000, city="Delhi", offer_paise=9999, offer_code="first_booking")
    assert o.offer_paise == 5000 and o.platform_fee_paise == 0 and o.fee_gst_paise == 0 and o.customer_pays_paise == 50_000
    # GST rounding never drifts: CGST + SGST always equals the exclusive GST
    for fee in range(0, 20_001, 7):
        t = fees.pct_of(fee, 18)
        x = billing.gst_lines(t, igst=False)
        assert x["cgst_paise"] + x["sgst_paise"] == t and abs(x["cgst_paise"] - x["sgst_paise"]) <= 1
    assert fees.gst_on_labour(["plumber"], False) and fees.gst_on_labour(["carpenter"], False)
    assert not fees.gst_on_labour(["plumber"], True) and not fees.gst_on_labour(["mason", "painter"], False)
    assert fees.labour_gst_bp(["plumber"], False) == 500 and fees.labour_gst_bp(["plumber"], True) == 0
    assert fees.labour_gst_bp(["mason"], False) == 0 and fees.rate_label(500) == "5" and fees.rate_label(250) == "2.5"


def test_city_wage_floors_drive_the_fair_wage_shield():
    assert pricing.min_wage_per_day("mason", "Delhi") == 862 and pricing.min_wage_per_day("helper", "Gurugram") == 585
    assert pricing.min_wage_per_day("painter", "Noida") == 550 and pricing.min_wage_per_day("mason", "Jalandhar") == 610
    assert pricing.min_wage_per_day("mason", "Pune") == 954  # default row
    assert pricing.day_wage_range("helper", "Delhi")["min_wage"] == 710
    h = tok("9100000002")
    body = lambda city, wage: {"location_lat": DELHI[0], "location_lng": DELHI[1], "address_text": "Site 9", "city": city,  # noqa: E731
                               "kind": "team", "start_date": str(today_ist() + timedelta(days=1)),
                               "work_items": [{"trade": "mason", "text_description": DESC, "description_language": "en",
                                               "photo_keys": PHOTOS, "headcount": 1, "days": 1, "daily_wage_inr": wage}]}
    r = client.post("/customer/jobs", headers=h, json=body("Pune", 900))
    assert r.status_code == 422 and err(r) == "err.wage_below_minimum" and "954" in r.json()["error"]["message"]
    ok = client.post("/customer/jobs", headers=h, json=body("Delhi", 900))  # Delhi floor for a mason is 862
    assert ok.status_code == 200, ok.text
    client.post(f"/customer/jobs/{ok.json()['id']}/cancel", headers=h)
    cfg = client.get("/meta/city-config", params={"city": "Gurugram"}).json()
    assert cfg["key"] == "gurgaon" and cfg["fee_per_worker_inr"] == 50 and cfg["fee_per_day_inr"] == 5 and cfg["state_code"] == "06"
    assert cfg["min_wage"] == {"unskilled": 585, "semi_skilled": 645, "skilled": 712} and cfg["fee_gst_exclusive"]
    assert client.get("/meta/city-config", params={"city": "Noida"}).json()["placeholder"] is True
    assert client.get("/meta/config").json()["worker_keeps_pct"] == 100


def test_admin_edits_city_and_trade_flags():
    a = tok(ADMIN)
    rows = client.get("/admin/cities", headers=a).json()
    assert rows[0]["key"] == "default" and {r["key"] for r in rows} >= {"delhi", "gurgaon", "faridabad", "noida", "ghaziabad", "jalandhar"}
    r = client.put("/admin/cities/jalandhar", headers=a, json={"fee_per_worker_inr": 40, "min_wage_skilled_inr": 650})
    assert r.status_code == 200 and r.json()["fee_per_worker_paise"] == 4000 and r.json()["min_wage"]["skilled"] == 650
    assert fees.hire_fee("Jalandhar") == 4000 and pricing.min_wage_per_day("mason", "Jalandhar") == 650
    assert client.get("/meta/city-config", params={"city": "jalandhar"}).json()["fee_per_worker_inr"] == 40
    assert client.put("/admin/cities/jalandhar", headers=a, json={"state_code": "X1"}).status_code == 422
    client.put("/admin/cities/jalandhar", headers=a, json={"fee_per_worker_inr": 30, "min_wage_skilled_inr": 610})
    assert client.put("/admin/cities/x", headers=tok("9100000001"), json={}).status_code == 403
    trades = {t["trade"]: t for t in client.get("/admin/trades", headers=a).json()}
    assert trades["plumber"]["gst_on_labour"] and trades["carpenter"]["gst_on_labour"] and not trades["painter"]["gst_on_labour"]
    assert trades["painter"]["note"] == "pending CA confirmation"
    assert client.put("/admin/trades/painter", headers=a, json={"gst_on_labour": True}).json()["gst_on_labour"]
    assert fees.gst_on_labour(["painter"], False)
    client.put("/admin/trades/painter", headers=a, json={"gst_on_labour": False})
    assert not fees.gst_on_labour(["painter"], False)
    # v1.1.1: per-trade labour GST rate (default 5%, pending CA confirmation), editable next to the flag
    assert trades["plumber"]["labour_gst_bp"] == 500 and trades["plumber"]["labour_gst_pct"] == 5
    assert client.get("/meta/city-config").json()["trade_labour_gst_bp"]["carpenter"] == 500
    r = client.put("/admin/trades/plumber", headers=a, json={"labour_gst_bp": 1200})
    assert r.status_code == 200 and r.json()["labour_gst_bp"] == 1200 and r.json()["gst_on_labour"] is True
    assert fees.labour_gst_bp(["plumber"], False) == 1200 and fees.labour_gst_bp(["plumber", "carpenter"], False) == 1200
    assert fees.compute_fees(100_000, labour_gst_bp=fees.labour_gst_bp(["plumber"], False)).labour_gst_paise == 12_000
    assert client.put("/admin/trades/plumber", headers=a, json={"labour_gst_bp": 3000}).status_code == 422
    assert client.put("/admin/trades/plumber", headers=a, json={"labour_gst_bp": 500}).json()["labour_gst_bp"] == 500
    assert fees.labour_gst_bp(["plumber"], False) == 500


# ------------------------------------------------------------------ Govt GST on work + worker GSTIN
def test_labour_gst_only_without_worker_gstin_and_bill_line():
    cust = tok("9100000003")
    w = tok("9200000014")  # plumber
    assert client.patch("/worker/profile", headers=w, json={"gstin": "07AAACG2115R1Z"}).status_code == 422
    assert client.patch("/worker/profile", headers=w, json={"gstin": " 07aaacg2115r1zn "}).json()["gstin"] == "07AAACG2115R1ZN"
    try:
        jid = post_single(cust, "plumber")
        p = hire(cust, "9200000014", jid, 2000).json()["payment"]
        # v3: 25% advance + Delhi Rs 50 fee + Rs 20 visiting fee + 18% on both fees; no Govt GST on work
        assert p["labour_gst_inr"] == 0 and p["amount_inr"] == 500 + 50 + 20 + 12.6
        client.post(f"/customer/jobs/{jid}/cancel", headers=cust)
    finally:
        client.patch("/worker/profile", headers=w, json={"gstin": ""})
    assert client.get("/worker/profile", headers=w).json()["gstin"] is None
    jid = post_single(cust, "plumber")
    p = hire(cust, "9200000014", jid, 2000).json()["payment"]
    # Govt GST on work is on the FULL Rs 2000 price, though only the Rs 500 advance goes through BuildCrew
    assert p["labour_gst_inr"] == 100 and p["labour_gst_pct"] == 5 and p["worker_payout_inr"] == 500
    assert p["amount_inr"] == 500 + 100 + 50 + 20 + 12.6
    assert client.post(f"/customer/jobs/{jid}/pay", headers=cust, json={"method": "upi"}).json()["escrow_state"] == "held"
    b = client.get(f"/customer/jobs/{jid}/bill", headers=cust).json()
    # Delhi site, Maharashtra platform, no customer GSTIN -> place of supply Delhi -> IGST
    assert b["gst"]["type"] == "igst" and b["gst"]["igst_paise"] == 1260 and b["gst"]["labour_gst"]["igst_paise"] == 10000  # 5% IGST
    assert [l["kind"] for l in b["lines"]] == ["advance", "labour_gst", "platform_fee", "visiting_fee", "fee_gst"]
    assert b["lines"][1]["description"] == "Govt GST on work (5%)" and sum(l["amount_paise"] for l in b["lines"]) == b["total_paise"]
    k = client.get("/admin/kpis", headers=tok(ADMIN)).json()
    assert k["gst_collected_inr"] >= 0 and "labour_gst_collected_inr" in k  # GST is a liability, reported apart from revenue
    client.post(f"/customer/jobs/{jid}/cancel", headers=cust)


# ------------------------------------------------------------------ card charges
def test_card_adds_payment_charges_upi_does_not():
    cust = tok("9100000003")
    jid = post_single(cust, "electrician")
    acc = hire(cust, "9200000015", jid, 1000).json()["payment"]
    upi = 332.6  # 250 + 50 + 20 + 12.6 - v3 upfront: advance + fee + visiting fee + GST on both
    assert acc["amount_inr"] == upi and acc["card_charge_inr"] == 0 and acc["card_charge_if_card_inr"] == round(upi * 0.02, 2)
    paid = client.post(f"/customer/jobs/{jid}/pay", headers=cust, json={"method": "card"}).json()
    assert paid["method"] == "card" and paid["card_charge_inr"] == 6.65 and paid["amount_inr"] == round(upi + 6.65, 2)  # 2% of the upfront amount only
    b = client.get(f"/customer/jobs/{jid}/bill", headers=cust).json()
    assert b["lines"][-1] == {"kind": "card_charge", "description": "Payment charges (card)", "amount_paise": 665}
    assert b["total_paise"] == 33260 + 665 and b["payment"]["method"] == "card"
    client.post(f"/customer/jobs/{jid}/cancel", headers=cust)


# ------------------------------------------------------------------ launch offers
def test_first_and_second_booking_offers_and_device_guard():
    h = signup(phone(), "Kavya", device="dev-offer-1")
    assert client.get("/customer/offers", headers=h).json()["first_booking"] is True
    j1 = post_single(h)
    assert client.get(f"/customer/jobs/{j1}", headers=h).json()["offer_preview"] == {"code": "first_booking", "amount_inr": 50}
    p1 = hire(h, "9200000015", j1, 1200).json()["payment"]
    assert p1["offer_code"] == "first_booking" and p1["offer_discount_inr"] == 50 and p1["fee_gst_inr"] == 3.6  # GST on visiting only
    assert p1["amount_inr"] == 300 + 20 + 3.6  # Delhi Rs 50 fee fully waived (cap Rs 50 per booking); never the visiting fee
    client.post(f"/customer/jobs/{j1}/pay", headers=h, json={"method": "upi"})
    assert client.get("/customer/offers", headers=h).json()["first_booking"] is False
    # second booking, paid within 30 days of the first: Rs 25 off the fee
    j2 = post_single(h)
    p2 = hire(h, "9200000016", j2, 1200).json()["payment"]
    assert p2["offer_code"] == "second_booking" and p2["offer_discount_inr"] == 25 and p2["fee_gst_inr"] == 8.1
    # ... but only within 30 days: backdate the first payment -> re-checked at payment time
    with SessionLocal() as db:
        first = db.scalar(select(Payment).join(Assignment).where(Assignment.job_id == uuid.UUID(j1)))
        first.paid_at -= timedelta(days=31)
        db.commit()
    paid = client.post(f"/customer/jobs/{j2}/pay", headers=h, json={"method": "upi"}).json()
    assert paid["offer_code"] is None and paid["amount_inr"] == 300 + 50 + 20 + 12.6
    # a third booking gets nothing
    j3 = post_single(h)
    assert hire(h, "9200000005", j3, 1200).json()["payment"]["offer_code"] is None
    client.post(f"/customer/jobs/{j3}/cancel", headers=h)
    # another account on the SAME phone (device id) cannot take the first-booking offer again
    h2 = signup(phone(), "Kavya Alt", device="dev-offer-1")
    assert client.get("/customer/offers", headers=h2).json()["first_booking"] is False
    j4 = post_single(h2)
    assert hire(h2, "9200000015", j4, 1200).json()["payment"]["offer_code"] is None
    client.post(f"/customer/jobs/{j4}/cancel", headers=h2)


def test_first_booking_cap_is_per_booking_not_per_worker():
    with SessionLocal() as db:
        u = User(phone=phone(), role=__import__("app.enums", fromlist=["Role"]).Role.customer, name="X")
        db.add(u)
        db.flush()
        job = Job(customer_id=u.id, location_lat=1, location_lng=1, address_text="x", city="Delhi", locality="x",
                  start_date=today_ist(), kind="team")
        db.add(job)
        db.flush()
        assert offers.first_booking(db, u, job) == 5000
        assert offers.best(db, u, job, 6000) == ("first_booking", 5000)
        db.rollback()


def test_offer_vs_referral_larger_one_wins(monkeypatch):
    s = get_settings()
    ref = signup(phone(), "Referrer")
    code = client.get("/me/referral", headers=ref).json()["code"]
    monkeypatch.setattr(s, "referral_customer_discount_inr", 20)  # a small referral: the Rs 50 offer is larger
    h = signup(phone(), "Small Ref", device="dev-ref-small", code=code)
    assert client.get("/me/referral", headers=h).json()["pending_credit_inr"] == 20
    jid = post_single(h)
    p = hire(h, "9200000015", jid, 1000).json()["payment"]
    assert p["offer_code"] == "first_booking" and p["referral_discount_inr"] == 0 and p["amount_inr"] == 250 + 20 + 3.6
    assert client.get("/me/referral", headers=h).json()["pending_credit_inr"] == 20  # the credit was NOT used up
    client.post(f"/customer/jobs/{jid}/cancel", headers=h)


def test_contractor_trial_waives_team_fees_for_7_days():
    h = signup(phone(), "Trial Builder", ctype="contractor", device="dev-trial-1")
    jid = post_team(h, days=3, wage=800)
    r = hire(h, "9200000023", jid, 800)
    assert r.status_code == 200, r.text
    p = r.json()["payment"]
    assert p["offer_code"] == "contractor_trial" and p["base_fee_inr"] == 50 + 2 * 5 and p["amount_inr"] == 2400
    assert client.get("/customer/offers", headers=h).json()["contractor_trial_active"] is True
    with SessionLocal() as db:  # 8 days later: the trial is over
        for pay in db.scalars(select(Payment).join(Assignment).where(Assignment.job_id == uuid.UUID(jid))):
            pay.created_at -= timedelta(days=8)
        db.commit()
    p2 = hire(h, "9200000024", jid, 800).json()["payment"]
    assert p2["offer_code"] is None and p2["amount_inr"] == 2400 + 60 + 10.8
    tm = client.post(f"/customer/jobs/{jid}/pay", headers=h, json={"method": "upi"}).json()
    # offers are re-checked at payment: worker 1's trial ended meanwhile, so this (first) booking's Rs 50 first-booking
    # offer now covers most of his Rs 60 fee; worker 2 pays the full fee (the booking's Rs 50 cap is used up)
    assert tm["count"] == 2 and tm["paid_inr"] == (2400 + 10 + 1.8) + 2470.8 and tm["offer_discount_inr"] == 50


# ------------------------------------------------------------------ cash wages, fee wallet, check-in fees, Paisa mila
def _contractor_past_trial():
    h = signup(phone(), "Cash Builder", ctype="contractor", device="dev-cash-" + uuid.uuid4().hex[:6])
    me = client.get("/me", headers=h).json()
    with SessionLocal() as db:  # pretend the first team hire was 10 days ago (trial over)
        db.add(WalletTxn(user_id=uuid.UUID(me["id"]), kind="hire_fee", amount_paise=0, fee_paise=0, gst_paise=0,
                         created_at=__import__("datetime").datetime.now(__import__("datetime").timezone.utc) - timedelta(days=10)))
        db.commit()
    return h, me["id"]


def _backdate_checkins(aid, days=1):
    """Time travel: every check-in (and the day fee charged for it) moves `days` into the past."""
    with SessionLocal() as db:
        for row in db.scalars(select(Attendance).where(Attendance.assignment_id == uuid.UUID(aid))):
            row.checkin_at -= timedelta(days=days)
        for t in db.scalars(select(WalletTxn).where(WalletTxn.assignment_id == uuid.UUID(aid), WalletTxn.day.is_not(None))
                            .order_by(WalletTxn.day)):  # oldest first: never collides with the unique (assignment, day)
            t.day -= timedelta(days=days)
            db.flush()
        db.commit()


def test_cash_site_wallet_hire_fee_daily_fee_and_low_balance():
    h, uid = _contractor_past_trial()
    jid = post_team(h, days=3, wage=800)
    r = client.post(f"/customer/jobs/{jid}/wage-mode", headers=h, json={"mode": "cash"})
    assert r.status_code == 200 and r.json()["wage_mode"] == "cash"
    r = hire(h, "9200000021", jid, 800)
    assert r.status_code == 409 and err(r) == "err.wallet_low"  # empty wallet: no new hire
    assert client.post("/customer/wallet/topup", headers=h, json={"amount_inr": 50}).status_code == 422
    w = client.post("/customer/wallet/topup", headers=h, json={"amount_inr": 500}).json()
    assert w["balance_inr"] == 500 and w["items"][0]["kind"] == "topup"
    assert hire(h, "9200000021", jid, 800).status_code == 200
    w = client.get("/customer/wallet", headers=h).json()
    assert w["balance_inr"] == 500 - 59 and w["items"][0]["kind"] == "hire_fee" and w["items"][0]["gst_inr"] == 9
    ros = client.get(f"/customer/jobs/{jid}/team", headers=h).json()
    row = ros["workers"][0]
    assert ros["wage_mode"] == "cash" and row["payment"] is None and row["cash"] and row["start_code"]["code"]
    assert client.post(f"/customer/jobs/{jid}/pay", headers=h, json={"method": "upi"}).json()["error"]["code"] == "err.cash_job_no_escrow"
    # worker feed / job: "Cash payment" tag, 100% label
    wk = tok("9200000021")
    aid = row["assignment_id"]
    asg = next(a for a in client.get("/worker/assignments", headers=wk).json() if a["id"] == aid)
    assert asg["cash_payment"] and asg["job"]["wage_mode"] == "cash" and asg["job"]["insured"]
    att = {"assignment_id": aid, "kind": "in", "lat": DELHI[0], "lng": DELHI[1], "start_code": row["start_code"]["code"]}
    assert client.post("/worker/attendance", headers=wk, json=att).status_code == 200  # day 1: covered by the hire fee
    assert client.get("/customer/wallet", headers=h).json()["balance_inr"] == 441
    _backdate_checkins(aid)  # next day: per-day fee Rs 5 + 18%
    code = client.get(f"/customer/jobs/{jid}/team", headers=h).json()["workers"][0]["start_code"]["code"]
    assert client.post("/worker/attendance", headers=wk, json={**att, "start_code": code}).status_code == 200
    w = client.get("/customer/wallet", headers=h).json()
    assert w["balance_inr"] == 441 - 5.9 and w["items"][0]["kind"] == "day_fee" and w["items"][0]["fee_inr"] == 5
    # replaying the same day never charges twice
    client.post("/worker/attendance", headers=wk, json={**att, "start_code": code})
    assert client.get("/customer/wallet", headers=h).json()["balance_inr"] == 441 - 5.9
    # day 3 with an empty wallet: the worker's check-in is refused (before any code attempt), so is "mark present"
    _backdate_checkins(aid)
    with SessionLocal() as db:
        db.get(FeeWallet, uuid.UUID(uid)).balance_paise = 100
        db.commit()
    r = client.post("/worker/attendance", headers=wk, json={**att, "start_code": "0000"})
    assert r.status_code == 409 and err(r) == "err.site_wallet_low"
    r = client.post(f"/customer/jobs/{jid}/team/{aid}/present", headers=h)
    assert r.status_code == 409 and err(r) == "err.wallet_low"
    client.post("/customer/wallet/topup", headers=h, json={"amount_inr": 500})
    assert client.post(f"/customer/jobs/{jid}/team/{aid}/present", headers=h).json() == {"ok": True, "already": False}
    w = client.get("/customer/wallet", headers=h).json()
    assert w["balance_inr"] == 1 + 500 - 5.9
    # mode is locked once wallet fees were taken for hires
    assert err(client.post(f"/customer/jobs/{jid}/wage-mode", headers=h, json={"mode": "escrow"})) == "err.wage_mode_locked"
    # settle: rating only, no money moves through BuildCrew
    out = client.post(f"/customer/jobs/{jid}/team/{aid}/settle", headers=h,
                      json={"quality": 5, "timeliness": 5, "behaviour": 5, "value_for_money": 5}).json()
    assert out["cash"] and out["days_worked"] == 3 and out["refund_inr"] == 0
    adm = client.get("/admin/wallets", headers=tok(ADMIN)).json()
    mine = next(x for x in adm if x["user_id"] == uid)
    assert mine["fees_inr"] == 50 + 5 + 5 and mine["gst_inr"] == 9 + 0.9 + 0.9


def test_switching_to_cash_voids_unpaid_orders_and_charges_wallet():
    h, _ = _contractor_past_trial()
    jid = post_team(h, days=2, wage=800)
    assert hire(h, "9200000022", jid, 800).status_code == 200  # escrow order created, not paid
    r = client.post(f"/customer/jobs/{jid}/wage-mode", headers=h, json={"mode": "cash"})
    assert r.status_code == 409 and err(r) == "err.wallet_low"
    client.post("/customer/wallet/topup", headers=h, json={"amount_inr": 1000})
    r = client.post(f"/customer/jobs/{jid}/wage-mode", headers=h, json={"mode": "cash"}).json()
    assert r["wage_mode"] == "cash" and r["wallet"]["balance_inr"] == 1000 - 59
    ros = client.get(f"/customer/jobs/{jid}/team", headers=h).json()
    assert ros["payment_due_count"] == 0 and ros["workers"][0]["payment"] is None
    feed = client.get("/worker/feed", headers=tok("9200000023")).json()
    card = next((f for f in feed if f["id"] == jid), None)
    assert card is None or card["cash_payment"] is True


def test_paisa_mila_nahi_mila_complaints_score_and_block():
    h, uid = _contractor_past_trial()
    client.post("/customer/wallet/topup", headers=h, json={"amount_inr": 2000})
    jid = post_team(h, days=5, wage=900, headcount=1)
    client.post(f"/customer/jobs/{jid}/wage-mode", headers=h, json={"mode": "cash"})
    assert hire(h, "9200000024", jid, 900).status_code == 200
    wk = tok("9200000024")
    aid = client.get(f"/customer/jobs/{jid}/team", headers=h).json()["workers"][0]["assignment_id"]
    for _ in range(3):  # three worked days
        assert client.post(f"/customer/jobs/{jid}/team/{aid}/present", headers=h).status_code == 200
        _backdate_checkins(aid)
    days = [c["day"] for c in next(a for a in client.get("/worker/assignments", headers=wk).json() if a["id"] == aid)["wage_confirms"]]
    assert len(days) == 3
    r = client.post(f"/worker/assignments/{aid}/wage-confirm", headers=wk, json={"day": days[0], "paid": True}).json()
    assert r["status"] == "paid"
    assert client.post(f"/worker/assignments/{aid}/wage-confirm", headers=wk, json={"day": "2020-01-01", "paid": False}).status_code == 409
    r = client.post(f"/worker/assignments/{aid}/wage-confirm", headers=wk, json={"day": days[1], "paid": False}).json()
    assert r["status"] == "not_paid"
    with SessionLocal() as db:
        d = db.scalar(select(Dispute).where(Dispute.assignment_id == uuid.UUID(aid), Dispute.kind == "cash_unpaid"))
        assert d is not None and d.status.value == "open" and "900" in d.reason
    from app.domain import reputation
    with SessionLocal() as db:
        s = reputation.customer_summary(db, uuid.UUID(uid))
    assert s["unpaid_reports"] == 1 and s["risk"] == "unpaid_cash"
    adm = client.get("/admin/disputes?status=open", headers=tok(ADMIN)).json()
    row = next(x for x in adm if x["job_id"] == jid)
    assert row["dispute_kind"] == "cash_unpaid" and row["cash_payment"]
    # "Paisa mila" later closes it
    client.post(f"/worker/assignments/{aid}/wage-confirm", headers=wk, json={"day": days[1], "paid": True})
    with SessionLocal() as db:
        assert db.get(Dispute, d.id).status.value == "resolved"
    # three OPEN "Nahi mila" -> no new cash hires (and no switching another site to cash)
    jid2 = post_team(h, days=1, wage=900, headcount=1)
    assert client.post(f"/customer/jobs/{jid2}/wage-mode", headers=h, json={"mode": "cash"}).status_code == 200
    for day in days:
        client.post(f"/worker/assignments/{aid}/wage-confirm", headers=wk, json={"day": day, "paid": False})
    r = hire(h, "9200000023", jid2, 900)
    assert r.status_code == 409 and err(r) == "err.cash_blocked"
    jid3 = post_team(h, days=1, wage=900, headcount=1)
    assert err(client.post(f"/customer/jobs/{jid3}/wage-mode", headers=h, json={"mode": "cash"})) == "err.cash_blocked"
    # admin closes one complaint (no money involved) -> allowed again
    open_ids = [x["id"] for x in client.get("/admin/disputes?status=open", headers=tok(ADMIN)).json() if x["job_id"] == jid]
    rr = client.post(f"/admin/disputes/{open_ids[0]}/resolve", headers=tok(ADMIN), json={"worker_share_pct": 0, "note": "paid on call"})
    assert rr.status_code == 200 and rr.json()["status"] == "resolved"
    assert hire(h, "9200000023", jid2, 900).status_code == 200
    for x in client.get("/admin/disputes?status=open", headers=tok(ADMIN)).json():  # leave other suites' KPIs untouched
        if x["job_id"] == jid:
            client.post(f"/admin/disputes/{x['id']}/resolve", headers=tok(ADMIN), json={"worker_share_pct": 0})


def test_quotes_sorted_by_best_match_not_cheapest():
    cust = tok("9100000003")
    jid = post_single(cust, "electrician")
    client.post("/worker/bids", headers=tok("9200000006"), json={"job_id": jid, "price_inr": 600})   # cheaper, lower rated
    client.post("/worker/bids", headers=tok("9200000005"), json={"job_id": jid, "price_inr": 900})   # best rated
    bids = client.get(f"/customer/jobs/{jid}", headers=cust).json()["bids"]
    scores = [b["match_score"] for b in bids]
    assert scores == sorted(scores, reverse=True)
    client.post(f"/customer/jobs/{jid}/cancel", headers=cust)
