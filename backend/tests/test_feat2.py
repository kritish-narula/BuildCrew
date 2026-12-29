"""feat2: worker availability calendar, referrals + rewards, GST bills. Requires the seed."""
import uuid
from datetime import timedelta

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import select

from app.db import SessionLocal
from app.domain import availability, billing, matching
from app.domain.flows import today_ist
from app.main import app
from app.models import Referral, User, WalletCredit
from app.security import _hits, issue_token

client = TestClient(app)
PHOTOS = ["https://picsum.photos/seed/t1/800/600", "https://picsum.photos/seed/t2/800/600"]
DESC = "Kitchen sink leaks under the basin and the water pipe joint is dripping all day, needs repair."
LAT, LNG = 18.5986, 73.7604


@pytest.fixture(autouse=True)
def _clear():
    _hits.clear()


_TOK: dict[str, dict] = {}


def tok(phone: str) -> dict:
    if phone not in _TOK:
        with SessionLocal() as db:
            _TOK[phone] = {"Authorization": f"Bearer {issue_token(db.scalar(select(User).where(User.phone == phone)))}"}
    return dict(_TOK[phone])


def signup(phone: str, role: str, name: str, *, code: str | None = None, device: str | None = None, ctype: str | None = None):
    client.post("/auth/otp/request", json={"phone": phone})
    body = {"phone": phone, "code": "123456", "role": role, "language_code": "en"}
    if code:
        body["referral_code"] = code
    if device:
        body["device_id"] = device
    if ctype:
        body["customer_type"] = ctype
    r = client.post("/auth/otp/verify", json=body)
    assert r.status_code == 200, r.text
    h = {"Authorization": f"Bearer {r.json()['token']}"}
    client.patch("/me", headers=h, json={"name": name})
    return h, r.json()


def make_worker_ready(phone: str, trade: str = "plumber"):
    """KYC level 1 + UPI + trade + location (what a worker needs to be hired)."""
    with SessionLocal() as db:
        u = db.scalar(select(User).where(User.phone == phone))
        u.kyc_level = 1
        wp = u.worker_profile
        wp.upi_id, wp.trades, wp.home_lat, wp.home_lng, wp.city, wp.is_online = "new@okaxis", [trade], LAT, LNG, "Pune", False
        db.commit()


def post_job(cust, day_offset=1, trade="plumber"):
    r = client.post("/customer/jobs", headers=cust, json={
        "location_lat": LAT, "location_lng": LNG, "address_text": "B-402 Wakad, Pune", "city": "Pune",
        "start_date": str(today_ist() + timedelta(days=day_offset)),
        "work_items": [{"trade": trade, "text_description": DESC, "description_language": "en", "photo_keys": PHOTOS}]})
    assert r.status_code == 200, r.text
    return r.json()["id"]


def hire(cust, worker, jid, price=1000):
    b = client.post("/worker/bids", headers=worker, json={"job_id": jid, "price_inr": price})
    assert b.status_code == 200, b.text
    acc = client.post(f"/customer/jobs/{jid}/bids/{b.json()['id']}/accept", headers=cust)
    assert acc.status_code == 200, acc.text
    return acc.json()


def pay(cust, jid):
    r = client.post(f"/customer/jobs/{jid}/pay", headers=cust, json={"method": "upi"})
    assert r.status_code == 200, r.text
    return r.json()


def finish(cust, worker, jid, asg):
    code = client.get(f"/customer/jobs/{jid}", headers=cust).json()["assignment"]["start_code"]["code"]
    r = client.post("/worker/attendance", headers=worker, json={"assignment_id": asg, "kind": "in", "lat": LAT, "lng": LNG,
                                                                "start_code": code, "client_ref": uuid.uuid4().hex})
    assert r.status_code == 200, r.text
    assert client.post(f"/worker/assignments/{asg}/done", headers=worker, json={"photos": ["https://picsum.photos/seed/p/400/300"]}).status_code == 200
    assert client.post(f"/customer/jobs/{jid}/complete", headers=cust).status_code == 200
    stars = {"quality": 5, "timeliness": 5, "behaviour": 5, "value_for_money": 5}
    r = client.post(f"/customer/jobs/{jid}/rate", headers=cust, json=stars)
    assert r.status_code == 200, r.text
    # v3: the balance is paid directly; "Paisa mila" releases the advance (and counts as the first finished job)
    assert client.post(f"/customer/jobs/{jid}/balance-paid", headers=cust, json={"method": "cash"}).status_code == 200
    assert client.post(f"/worker/assignments/{asg}/balance-confirm", headers=worker, json={"paid": True}).status_code == 200
    return r.json()


# ================================================================== availability
def test_default_week_sunday_rest_and_set_days():
    w = tok("9200000021")  # not online-flagged tests: Sunday default busy, others available
    d = client.get("/worker/availability", headers=w).json()
    assert len(d["days"]) == 14 and d["horizon_days"] == 14
    for x in d["days"][1:]:  # day 0 may be overridden by the online switch
        from datetime import date
        assert x["state"] == ("busy" if date.fromisoformat(x["day"]).weekday() == 6 else "available")
    day = (today_ist() + timedelta(days=9)).isoformat()
    r = client.put("/worker/availability", headers=w, json={"days": [{"day": day, "state": "half_am"}]}).json()
    assert next(x for x in r["days"] if x["day"] == day) == {"day": day, "state": "half_am", "source": "manual", "default": False}
    # back to the default state removes the override
    default = availability.default_state(today_ist() + timedelta(days=9))
    r = client.put("/worker/availability", headers=w, json={"days": [{"day": day, "state": default}]}).json()
    assert next(x for x in r["days"] if x["day"] == day)["default"] is True


def test_range_and_validation():
    w = tok("9200000002")
    far = (today_ist() + timedelta(days=30)).isoformat()
    r = client.put("/worker/availability", headers=w, json={"days": [{"day": far, "state": "busy"}]})
    assert r.status_code == 422 and r.json()["error"]["code"] == "err.avail_range"
    past = (today_ist() - timedelta(days=1)).isoformat()
    assert client.put("/worker/availability", headers=w, json={"days": [{"day": past, "state": "busy"}]}).status_code == 422
    assert client.put("/worker/availability", headers=w, json={"days": [{"day": far, "state": "nope"}]}).status_code == 422
    assert client.put("/worker/availability", headers=tok("9100000001"), json={"days": []}).status_code in (403, 422)


def test_online_switch_overrides_today():
    w = tok("9200000001")  # seeded online
    today = today_ist().isoformat()
    client.put("/worker/availability", headers=w, json={"days": [{"day": today, "state": "busy"}]})
    assert client.get("/worker/availability", headers=w).json()["days"][0]["state"] == "available"  # online wins
    client.patch("/worker/profile", headers=w, json={"is_online": False})
    assert client.get("/worker/availability", headers=w).json()["days"][0]["state"] == "busy"
    client.patch("/worker/profile", headers=w, json={"is_online": True})
    client.put("/worker/availability", headers=w, json={"days": [{"day": today, "state": availability.default_state(today_ist())}]})


def test_hire_books_the_day_and_release_frees_it():
    cust, worker = tok("9100000003"), tok("9200000003")
    jid = post_job(cust, day_offset=11)
    day = (today_ist() + timedelta(days=11)).isoformat()
    acc = hire(cust, worker, jid)
    days = {x["day"]: x for x in client.get("/worker/availability", headers=worker).json()["days"]}
    assert days[day]["state"] == "busy" and days[day]["source"] == "job"
    r = client.put("/worker/availability", headers=worker, json={"days": [{"day": day, "state": "available"}]})
    assert r.status_code == 409 and r.json()["error"]["code"] == "err.day_booked"
    # customers see it on the worker card
    card = next(w for w in client.get("/customer/workers?trade=plumber", headers=cust).json() if w["name"].startswith("Imran"))
    assert card["availability"][day] == "busy"
    # cancelling the hire (not started) frees the day
    assert client.post(f"/customer/jobs/{jid}/cancel", headers=cust).status_code == 200
    days = {x["day"]: x for x in client.get("/worker/availability", headers=worker).json()["days"]}
    assert days[day]["source"] == "default" and acc["assignment_id"]


def test_browse_free_on_filter_and_card_map():
    cust = tok("9100000003")
    busy_day = today_ist() + timedelta(days=3)
    client.put("/worker/availability", headers=tok("9200000013"), json={"days": [{"day": busy_day.isoformat(), "state": "busy"}]})
    if busy_day.weekday() == 6:
        busy_day += timedelta(days=1)  # keep the assertion independent of the weekday the suite runs
        client.put("/worker/availability", headers=tok("9200000013"), json={"days": [{"day": busy_day.isoformat(), "state": "busy"}]})
    allw = client.get("/customer/workers?trade=plumber", headers=cust).json()
    free = client.get(f"/customer/workers?trade=plumber&free_on={busy_day.isoformat()}", headers=cust).json()
    assert {w["name"] for w in allw} - {w["name"] for w in free} >= {"Murugan S"}
    assert all(w["availability"][busy_day.isoformat()] != "busy" for w in free)
    assert len(next(w for w in allw if w["name"] == "Murugan S")["availability"]) == 14


def test_matching_penalty_is_small_and_pure():
    assert availability.schedule_adjustment(None) == (0, None)
    assert availability.schedule_adjustment("busy") == (-15, "busy_on_day")
    assert availability.schedule_adjustment("half_pm") == (-5, "half_day")
    assert matching.apply_schedule(80, "busy") == (65, "busy_on_day")
    assert matching.apply_schedule(10, "busy") == (0, "busy_on_day")
    assert matching.apply_schedule(80, None) == (80, None)


def test_quote_from_worker_busy_that_day_is_deprioritised():
    cust = tok("9100000003")
    day_off = 8
    day = today_ist() + timedelta(days=day_off)
    jid = post_job(cust, day_offset=day_off)
    plain, busy = tok("9200000013"), tok("9200000014")
    client.put("/worker/availability", headers=busy, json={"days": [{"day": day.isoformat(), "state": "busy" if day.weekday() != 6 else "half_am"}]})
    client.put("/worker/availability", headers=plain, json={"days": [{"day": day.isoformat(), "state": "available" if day.weekday() != 6 else "half_am"}]})
    for h in (plain, busy):
        client.post("/worker/bids", headers=h, json={"job_id": jid, "price_inr": 1200})
    bids = client.get(f"/customer/jobs/{jid}", headers=cust).json()["bids"]
    flags = {b["worker"]["name"]: b["schedule_flag"] for b in bids}
    assert flags["Shamshad Alam"] in ("busy_on_day", "half_day") and flags["Murugan S"] is None
    client.post(f"/customer/jobs/{jid}/cancel", headers=cust)


# ================================================================== referrals
def test_code_is_stable_and_named():
    h = tok("9200000001")
    a = client.get("/me/referral", headers=h).json()
    assert a["code"].startswith("RAMESH") and a["link"] == f"https://buildcrew.app/r/{a['code']}"
    assert client.get("/me/referral", headers=h).json()["code"] == a["code"]
    assert a["rules"] == {"referrer_inr": 50, "referee_inr": 50, "kind": "earnings"}
    assert len(a["items"]) >= 2 and {i["status"] for i in a["items"]} >= {"joined", "first_job_done"}
    assert client.get("/me/referral", headers=tok("9000000001")).status_code == 403


def test_worker_referral_pays_both_after_first_job_only_once():
    ref_h = tok("9200000003")
    code = client.get("/me/referral", headers=ref_h).json()["code"]
    new_h, auth = signup("9876500011", "worker", "Kiran Naik", code=code, device="dev-w1")
    assert auth["referral_applied"] is True and auth["referral_error"] is None
    make_worker_ready("9876500011")
    mine = client.get("/me/referral", headers=new_h).json()
    assert mine["referred_by"] and mine["can_apply"] is False
    inv = next(i for i in client.get("/me/referral", headers=ref_h).json()["items"] if i["name"] == "Kiran Naik")
    assert inv["status"] == "joined" and inv["reward_inr"] == 0

    before_ref = client.get("/worker/earnings", headers=ref_h).json()
    cust = tok("9100000003")
    jid = post_job(cust)
    acc = hire(cust, new_h, jid, 1000)
    pay(cust, jid)
    assert client.get("/me/referral", headers=ref_h).json()["items"][0]["status"] in ("joined", "first_job_done", "reward_paid")
    finish(cust, new_h, jid, acc["assignment_id"])

    inv = next(i for i in client.get("/me/referral", headers=ref_h).json()["items"] if i["name"] == "Kiran Naik")
    assert inv["status"] == "reward_paid" and inv["reward_inr"] == 50
    earn_new = client.get("/worker/earnings", headers=new_h).json()
    assert any(r["kind"] == "referral" and r["amount_inr"] == 50 for r in earn_new["history"])
    total_new = earn_new["total_earned_inr"]
    assert total_new == 250 + 50  # v3: the 25% advance via BuildCrew (750 came directly) + the referral reward
    after_ref = client.get("/worker/earnings", headers=ref_h).json()
    assert after_ref["total_earned_inr"] == before_ref["total_earned_inr"] + 50

    # a second job pays nothing more
    jid2 = post_job(cust)
    acc2 = hire(cust, new_h, jid2, 900)
    pay(cust, jid2)
    finish(cust, new_h, jid2, acc2["assignment_id"])
    assert client.get("/worker/earnings", headers=new_h).json()["total_earned_inr"] == 300 + 225  # v3: advances only (250 + 50 referral, then 225)
    with SessionLocal() as db:
        assert len(db.scalars(select(WalletCredit).where(WalletCredit.kind == "worker_referral")).all()) >= 2


def test_abuse_guards():
    owner = tok("9200000005")
    code = client.get("/me/referral", headers=owner).json()["code"]
    # unknown code never blocks sign-up, it is reported
    h0, a0 = signup("9876500021", "worker", "Anil Test", code="NOSUCH99", device="dev-a")
    assert a0["referral_applied"] is False and a0["referral_error"] == "err.referral_invalid"
    # self referral
    r = client.post("/me/referral/apply", headers=owner, json={"code": code})
    assert r.status_code == 409 and r.json()["error"]["code"] == "err.referral_self"
    # a customer cannot use a worker's code
    hc, _ = signup("9876500022", "customer", "Cust Test")
    r = client.post("/me/referral/apply", headers=hc, json={"code": code})
    assert r.status_code == 409 and r.json()["error"]["code"] == "err.referral_role"
    # first valid use on device X works; the same device can't be referred again
    h1, a1 = signup("9876500023", "worker", "Dev One", code=code, device="dev-shared")
    assert a1["referral_applied"] is True
    h2, a2 = signup("9876500024", "worker", "Dev Two", code=code, device="dev-shared")
    assert a2["referral_applied"] is False and a2["referral_error"] == "err.referral_device"
    # applying twice
    r = client.post("/me/referral/apply", headers=h1, json={"code": code, "device_id": "dev-other"})
    assert r.status_code == 409 and r.json()["error"]["code"] == "err.referral_already"
    # the owner's own phone (same install) can't be the referee
    with SessionLocal() as db:
        db.scalar(select(User).where(User.phone == "9200000005")).device_id = "dev-owner"
        db.commit()
    h3, a3 = signup("9876500025", "worker", "Sneaky", code=code, device="dev-owner")
    assert a3["referral_error"] == "err.referral_device"


def test_cap_of_20_rewards_per_referrer():
    from app.domain import referrals
    with SessionLocal() as db:
        owner = db.scalar(select(User).where(User.phone == "9200000006"))
        referrals.code_for(db, owner)
        for i in range(20):
            u = User(phone=f"98765{60000 + i}", role=owner.role, name=f"Bulk{i}", language_code="en")
            db.add(u)
            db.flush()
            db.add(Referral(referrer_id=owner.id, referee_id=u.id, code=owner.referral_code, role="worker", status="reward_paid",
                            referrer_reward_paise=5000, referee_reward_paise=5000))
        extra = User(phone="9876570000", role=owner.role, name="Extra", language_code="en")
        db.add(extra)
        db.flush()
        ref = Referral(referrer_id=owner.id, referee_id=extra.id, code=owner.referral_code, role="worker")
        db.add(ref)
        db.flush()
        assert referrals.paid_count(db, owner.id) == 20
        referrals.on_first_job_done(db, extra.id)
        assert ref.status == "reward_paid" and ref.referrer_reward_paise == 0 and ref.referee_reward_paise == 5000  # newcomer still paid
        db.rollback()


def test_customer_referral_discount_and_credit():
    ref_h, _ = signup("9876500031", "customer", "Meera Joshi")
    code = client.get("/me/referral", headers=ref_h).json()["code"]
    assert code.startswith("MEERA")
    new_h, auth = signup("9876500032", "customer", "Farhan", code=code, device="dev-c1")
    assert auth["referral_applied"] is True
    me = client.get("/me/referral", headers=new_h).json()
    assert me["pending_credit_inr"] == 100 and me["rules"] == {"referrer_inr": 100, "referee_inr": 100, "kind": "job_discount"}

    worker = tok("9200000003")
    jid = post_job(new_h)
    acc = hire(new_h, worker, jid, 1500)
    # plumber Rs 1500 (v3): 25% advance 375 + Govt GST on work 75 (5%) + fee 30 + visiting 20 + GST 9 on fees; the Rs 100
    # referral beats the first-booking offer (Rs 30 fee waiver) - offers never stack with a referral, the larger one applies
    assert acc["payment"]["amount_inr"] == 509 - 100 and acc["payment"]["referral_discount_inr"] == 100
    assert acc["payment"]["offer_code"] is None and acc["payment"]["offer_discount_inr"] == 0
    assert client.get("/me/referral", headers=new_h).json()["pending_credit_inr"] == 0  # reserved on this payment
    paid = pay(new_h, jid)
    assert paid["amount_inr"] == 409 and paid["worker_payout_inr"] == 375  # worker unaffected; platform absorbs
    # referrer: nothing until the friend's job completes
    assert client.get("/me/referral", headers=ref_h).json()["pending_credit_inr"] == 0
    finish(new_h, worker, jid, acc["assignment_id"])
    r = client.get("/me/referral", headers=ref_h).json()
    assert r["pending_credit_inr"] == 100 and r["items"][0]["status"] == "reward_paid" and r["items"][0]["reward_inr"] == 100
    # referrer's next job gets 100 off, and only one job
    jid2 = post_job(ref_h)
    acc2 = hire(ref_h, worker, jid2, 1000)
    assert acc2["payment"]["amount_inr"] == 250 + 50 + 30 + 20 + 9 - 100
    jid3 = post_job(ref_h)
    assert hire(ref_h, tok("9200000004"), jid3, 1000)["payment"]["amount_inr"] == 250 + 50 + 30 + 20 + 9  # not a first booking
    # ending the unpaid hire hands the credit back
    client.post(f"/customer/jobs/{jid2}/cancel", headers=ref_h)
    assert client.get("/me/referral", headers=ref_h).json()["pending_credit_inr"] == 100


# ================================================================== bills
def test_gst_split_is_exact_for_every_fee():
    for gross in range(0, 5001):
        s = billing.gst_split(gross)
        assert s["taxable_paise"] + s["cgst_paise"] + s["sgst_paise"] == gross
        assert abs(s["cgst_paise"] - s["sgst_paise"]) <= 1
        assert abs(s["taxable_paise"] * 1.18 - gross) <= 1.0
        i = billing.gst_split(gross, igst=True)
        assert i["taxable_paise"] + i["igst_paise"] == gross and i["cgst_paise"] == 0
    assert billing.gst_split(3000) == {"rate_pct": 18, "taxable_paise": 2542, "cgst_paise": 229, "sgst_paise": 229, "igst_paise": 0}


def test_gstin_format_and_fiscal_year():
    assert billing.valid_gstin("27AABCD1234E1Z5") and billing.valid_gstin("07AAACG2115R1ZN")
    for bad in ("27AABCD1234E1Z", "27aabcd1234e1z5x", "00AABCD1234E1Z5", "27AABCD1234E1X5", "27AABC01234E1Z5", ""):
        assert not billing.valid_gstin(bad), bad
    from datetime import datetime
    assert billing.fiscal_year(datetime(2026, 11, 30)) == "2627" and billing.fiscal_year(datetime(2027, 3, 31)) == "2627"
    assert billing.fiscal_year(datetime(2027, 4, 1)) == "2728"
    assert billing.bill_no("2627", 12) == "BC-2627-000012"


def test_profile_gstin_validation():
    h, _ = signup("9876500041", "customer", "Biz Owner", ctype="contractor")
    r = client.patch("/me", headers=h, json={"gstin": "27AABCD1234"})
    assert r.status_code == 422 and r.json()["error"]["code"] == "err.gstin_invalid"
    ok = client.patch("/me", headers=h, json={"gstin": " 27aabcd1234e1z5 ", "billing_address": "Shop 1, Pune"}).json()
    assert ok["gstin"] == "27AABCD1234E1Z5" and ok["billing_address"] == "Shop 1, Pune"
    assert client.patch("/me", headers=h, json={"gstin": ""}).json()["gstin"] is None


def test_single_job_bill_numbers_totals_and_gst():
    cust, worker = tok("9100000003"), tok("9200000003")
    jid = post_job(cust)
    acc = hire(cust, worker, jid, 1500)
    r = client.get(f"/customer/jobs/{jid}/bill", headers=cust)
    assert r.status_code == 409 and r.json()["error"]["code"] == "err.bill_not_ready"  # unpaid
    pay(cust, jid)
    b = client.get(f"/customer/jobs/{jid}/bill", headers=cust).json()
    # plumber (gst_on_labour trade, worker without GSTIN), v3: only what BuildCrew collected - 25% advance held for the
    # worker + Govt GST on work (on the full 1500) + fee + visiting fee + 18% GST on both fees (exclusive)
    assert b["bill_no"].startswith("BC-") and b["scope"] == "job" and b["total_paise"] == 37500 + 7500 + 3000 + 2000 + 900
    assert b["labour_paise"] == 37500 and b["price_paise"] == 150000 and b["platform_fee_paise"] == 3000 and b["discount_paise"] == 0
    assert b["visiting_fee_paise"] == 2000 and b["labour_gst_paise"] == 7500 and b["fee_gst_paise"] == 900 and b["gst"]["inclusive"] is False
    assert b["gst"]["type"] == "cgst_sgst" and b["gst"]["cgst_paise"] == 450 and b["gst"]["sgst_paise"] == 450
    # Govt GST on work: 5% (CGST s.9(5)), intra-state split 2.5% + 2.5%
    assert b["gst"]["fee_taxable_paise"] == 5000 and b["gst"]["labour_gst"]["cgst_paise"] == 3750 and b["gst"]["labour_gst"]["sgst_paise"] == 3750
    assert b["gst"]["labour_gst"]["taxable_paise"] == 150000 and b["gst"]["labour_gst"]["rate_bp"] == 500 and b["gst"]["labour_gst"]["rate_pct"] == 5
    assert b["lines"][1]["description"] == "Govt GST on work (5%)" and b["lines"][4]["description"] == "GST 18% on fees"
    assert [l["kind"] for l in b["lines"]] == ["advance", "labour_gst", "platform_fee", "visiting_fee", "fee_gst"]
    assert sum(l["amount_paise"] for l in b["lines"]) == b["total_paise"]
    assert b["lines"][0]["unit"] == "advance" and b["lines"][0]["worker"].startswith("Imran") and b["lines"][0]["price_paise"] == 150000
    # the 75% paid directly to the worker is a separate non-tax note, outside the total
    assert b["direct_payment"]["amount_paise"] == 112500 and b["direct_payment"]["state"] == "due"
    assert "outside BuildCrew" in b["direct_payment"]["note"]
    assert b["verify_url"].endswith("/" + b["bill_no"]) and b["site_address"] == "B-402 Wakad, Pune"
    assert "Govt GST on work" in b["note"]
    # same number every time; next job gets the next number
    assert client.get(f"/customer/jobs/{jid}/bill", headers=cust).json()["bill_no"] == b["bill_no"]
    jid2 = post_job(cust)
    acc2 = hire(cust, tok("9200000013"), jid2, 800)
    pay(cust, jid2)
    b2 = client.get(f"/customer/jobs/{jid2}/bill", headers=cust).json()
    assert int(b2["bill_no"][-6:]) == int(b["bill_no"][-6:]) + 1
    # other customers can't read it
    assert client.get(f"/customer/jobs/{jid}/bill", headers=tok("9100000001")).status_code == 404
    # public check
    pub = client.get(f"/public/bill/{b['bill_no']}").json()
    assert pub["valid"] and pub["bill_no"] == b["bill_no"] and "total" not in str(pub).lower()
    assert client.get("/public/bill/BC-0000-000000").status_code == 404
    assert "Genuine" in client.get(f"/b/{b['bill_no']}").text
    assert acc["assignment_id"] and acc2["assignment_id"]


def test_bill_shows_referral_discount_line_and_balances():
    ref_h, _ = signup("9876500051", "customer", "Rina Das")
    code = client.get("/me/referral", headers=ref_h).json()["code"]
    new_h, _ = signup("9876500052", "customer", "Tarun", code=code, device="dev-b1")
    jid = post_job(new_h)
    hire(new_h, tok("9200000003"), jid, 1000)
    pay(new_h, jid)
    b = client.get(f"/customer/jobs/{jid}/bill", headers=new_h).json()
    assert b["discount_paise"] == 10000 and b["total_paise"] == 25000 + 5000 + 3000 + 2000 + 900 - 10000
    assert [l["kind"] for l in b["lines"]] == ["advance", "labour_gst", "platform_fee", "visiting_fee", "fee_gst", "discount"]
    assert b["lines"][5]["amount_paise"] == -10000
    assert (b["labour_paise"] + b["labour_gst_paise"] + b["platform_fee_paise"] + b["visiting_fee_paise"] + b["fee_gst_paise"]
            - b["discount_paise"]) == b["total_paise"]
    assert b["gst"]["base_paise"] == 5000  # tax is on the full fees; the discount is BuildCrew's cost


def test_igst_when_customer_gstin_is_from_another_state():
    h, _ = signup("9876500061", "customer", "Delhi Builder", ctype="contractor")
    client.patch("/me", headers=h, json={"business_name": "Delhi Builders", "gstin": "07AAACG2115R1ZN", "billing_address": "Karol Bagh, Delhi"})
    jid = post_job(h)
    hire(h, tok("9200000003"), jid, 1000)
    pay(h, jid)
    b = client.get(f"/customer/jobs/{jid}/bill", headers=h).json()
    # a brand-new account: first booking -> the Rs 30 fee is waived (offer line, never the visiting fee), so GST only on the
    # Rs 20 visiting fee; all GST is IGST (labour: 5% IGST)
    assert b["gst"]["type"] == "igst" and b["gst"]["cgst_paise"] == 0 and b["gst"]["igst_paise"] == 360 and b["offer_paise"] == 3000
    assert b["gst"]["labour_gst"]["igst_paise"] == 5000 and b["gst"]["labour_gst"]["cgst_paise"] == 0 and b["gst"]["labour_gst"]["sgst_paise"] == 0
    assert [l["kind"] for l in b["lines"]] == ["advance", "labour_gst", "platform_fee", "offer", "visiting_fee", "fee_gst"]
    assert b["lines"][3]["description"] == "First booking offer" and b["total_paise"] == 25000 + 5000 + 2000 + 360
    assert b["customer"]["gstin"] == "07AAACG2115R1ZN" and b["customer"]["business"] == "Delhi Builders"


def test_team_site_consolidated_and_per_worker_bill():
    anil = tok("9100000002")
    mason, helper = tok("9200000002"), tok("9200000022")
    body = {"location_lat": 18.5089, "location_lng": 73.9260, "address_text": "Plot 9, Hadapsar", "city": "Pune", "kind": "team",
            "start_date": str(today_ist() + timedelta(days=1)),
            "work_items": [{"trade": "mason", "text_description": DESC, "description_language": "en", "photo_keys": PHOTOS,
                            "headcount": 1, "days": 3, "daily_wage_inr": 1000},
                           {"trade": "helper", "text_description": DESC, "description_language": "en", "photo_keys": PHOTOS,
                            "headcount": 1, "days": 2, "daily_wage_inr": 800}]}
    jid = client.post("/customer/jobs", headers=anil, json=body).json()["id"]
    asgs = []
    for h, wage in ((mason, 1000), (helper, 800)):
        b = client.post("/worker/bids", headers=h, json={"job_id": jid, "price_inr": wage})
        assert b.status_code == 200, b.text
        asgs.append(client.post(f"/customer/jobs/{jid}/bids/{b.json()['id']}/accept", headers=anil).json()["assignment_id"])
    assert client.get(f"/customer/jobs/{jid}/bill", headers=anil).status_code == 409
    assert client.post(f"/customer/jobs/{jid}/pay", headers=anil, json={"method": "upi"}).status_code == 200
    b = client.get(f"/customer/jobs/{jid}/bill", headers=anil).json()
    # Anil's first team hire was < 7 days ago (seed): contractor trial -> every per-worker + per-day fee is waived
    assert b["scope"] == "team_site" and b["labour_paise"] == 1000 * 3 * 100 + 800 * 2 * 100 and b["platform_fee_paise"] == 0
    assert b["base_fee_paise"] == (3000 + 2 * 500) + (3000 + 1 * 500) and b["offer_paise"] == b["base_fee_paise"]
    labour = [l for l in b["lines"] if l["kind"] == "labour"]
    assert [(l["unit"], l["qty"], l["rate_paise"], l["amount_paise"]) for l in labour] == [("day", 3, 100000, 300000), ("day", 2, 80000, 160000)]
    assert b["total_paise"] == 300000 + 160000 and b["fee_gst_paise"] == 0 and b["labour_gst_paise"] == 0  # mason/helper: no labour GST
    assert [l["kind"] for l in b["lines"]][2:] == ["platform_fee", "offer"] and b["lines"][3]["description"] == "Contractor 7-day trial"
    assert b["customer"]["business"] == "Deshmukh Constructions" and b["customer"]["gstin"] == "27AABCD1234E1Z5"
    # per-worker settlement bill: own number, own totals
    w = client.get(f"/customer/jobs/{jid}/bill?assignment_id={asgs[1]}", headers=anil).json()
    assert w["scope"] == "worker" and w["bill_no"] != b["bill_no"] and w["labour_paise"] == 160000 and w["base_fee_paise"] == 3500
    assert client.get(f"/customer/jobs/{jid}/bill?assignment_id={uuid.uuid4()}", headers=anil).status_code == 404
    # receipts carry what the app needs to ask for the right bill
    rows = [p for p in client.get("/customer/payments", headers=anil).json() if p["job_id"] == jid]
    assert {p["assignment_id"] for p in rows} == set(asgs) and all(p["job_kind"] == "team" for p in rows)
