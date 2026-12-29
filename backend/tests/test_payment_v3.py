"""Payment v3 ("25% advance") for single / homeowner jobs + the worker's monthly visit bonus. Requires the seed.

Upfront online: 25% advance (held for the worker) + visiting fee (Rs 20) + platform fee + 18% GST on both fees (+ Govt GST on
work, 5%, on the FULL price for flagged trades). The 75% balance is paid directly to the worker; "Paisa mila" (or 48 h silence after the
customer said "paid") releases the advance; "Nahi mila" opens a balance dispute that an admin decides."""
import uuid
from datetime import datetime, timedelta, timezone

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import select

from app.config import get_settings
from app.db import SessionLocal
from app.domain import bonus, fees
from app.domain.flows import today_ist
from app.enums import DisputeStatus
from app.main import app
from app.models import Assignment, Dispute, Payment, Payout, User, VisitBonus, WorkerProfile
from app.security import _hits, issue_token

client = TestClient(app)
PHOTOS = ["https://picsum.photos/seed/v3a/800/600", "https://picsum.photos/seed/v3b/800/600"]
DESC = "Bathroom tap leaks and the pipe under the basin drips all day; please fix it properly with new washers."
SITE = (18.5986, 73.7604)  # Pune: "Other cities" row -> Rs 30 fee, Rs 20 visiting fee, visit bonus up to Rs 20
ADMIN = "9000000001"


@pytest.fixture(autouse=True)
def _clear():
    _hits.clear()


def tok(phone: str) -> dict:
    with SessionLocal() as db:
        return {"Authorization": f"Bearer {issue_token(db.scalar(select(User).where(User.phone == phone)))}"}


def phone(prefix="96") -> str:
    return prefix + str(uuid.uuid4().int)[:8]


def signup(role: str, name: str) -> tuple[dict, str]:
    ph = phone("95" if role == "worker" else "96")
    client.post("/auth/otp/request", json={"phone": ph})
    r = client.post("/auth/otp/verify", json={"phone": ph, "code": "123456", "role": role, "language_code": "en"})
    assert r.status_code == 200, r.text
    h = {"Authorization": f"Bearer {r.json()['token']}"}
    client.patch("/me", headers=h, json={"name": name})
    return h, ph


def worker(trade="electrician", upi="ramu@okaxis", name="Ramesh Kumar") -> tuple[dict, str]:
    h, ph = signup("worker", name)
    with SessionLocal() as db:
        u = db.scalar(select(User).where(User.phone == ph))
        u.kyc_level = 1
        wp = u.worker_profile
        wp.upi_id, wp.trades, wp.home_lat, wp.home_lng, wp.city = upi, [trade], SITE[0], SITE[1], "Pune"
        db.commit()
    return h, ph


def err(r):
    return r.json()["error"]["code"]


class Job:
    """A homeowner single job, hired and paid upfront."""

    def __init__(self, price=100, trade="electrician", pay=True, cust=None, w=None):
        self.c = cust or signup("customer", "Priya Sharma")[0]
        self.w = w or worker(trade)[0]
        r = client.post("/customer/jobs", headers=self.c, json={
            "location_lat": SITE[0], "location_lng": SITE[1], "address_text": "B-402 Wakad, Pune", "city": "Pune",
            "start_date": str(today_ist() + timedelta(days=1)),
            "work_items": [{"trade": trade, "text_description": DESC, "description_language": "en", "photo_keys": PHOTOS}]})
        assert r.status_code == 200, r.text
        self.jid = r.json()["id"]
        b = client.post("/worker/bids", headers=self.w, json={"job_id": self.jid, "price_inr": price}).json()
        self.quote = next(x for x in client.get(f"/customer/jobs/{self.jid}", headers=self.c).json()["bids"] if x["id"] == b["id"])
        acc = client.post(f"/customer/jobs/{self.jid}/bids/{b['id']}/accept", headers=self.c)
        assert acc.status_code == 200, acc.text
        self.asg, self.accepted = acc.json()["assignment_id"], acc.json()["payment"]
        if pay:
            assert client.post(f"/customer/jobs/{self.jid}/pay", headers=self.c, json={"method": "upi"}).status_code == 200

    def a(self):
        return client.get(f"/customer/jobs/{self.jid}", headers=self.c).json()["assignment"]

    def start(self):
        code = self.a()["start_code"]["code"]
        assert client.post(f"/worker/assignments/{self.asg}/start", headers=self.w, json={"code": code}).status_code == 200

    def complete(self):
        self.start()
        assert client.post(f"/worker/assignments/{self.asg}/done", headers=self.w, json={"photos": PHOTOS[:1]}).status_code == 200
        assert client.post(f"/customer/jobs/{self.jid}/complete", headers=self.c).status_code == 200

    def paid(self, method="upi", utr=None):
        return client.post(f"/customer/jobs/{self.jid}/balance-paid", headers=self.c, json={"method": method, "utr": utr})

    def answer(self, got: bool):
        return client.post(f"/worker/assignments/{self.asg}/balance-confirm", headers=self.w, json={"paid": got})

    def db(self, fn):
        with SessionLocal() as db:
            a = db.get(Assignment, uuid.UUID(self.asg))
            out = fn(db, a, db.scalar(select(Payment).where(Payment.assignment_id == a.id)))
            db.commit()
            return out

    def bonus(self):
        return self.db(lambda db, a, p: (lambda vb: (vb.status, vb.reason, vb.amount_paise) if vb else None)(bonus.of(db, a)))

    def rate(self, stars=5, **kw):
        body = {"quality": stars, "timeliness": stars, "behaviour": stars, "value_for_money": stars, **kw}
        r = client.post(f"/customer/jobs/{self.jid}/rate", headers=self.c, json=body)
        assert r.status_code == 200, r.text
        return r.json()

    def vb(self):
        return self.db(lambda db, a, p: (lambda v: {"status": v.status, "amount": v.amount_paise, "max": v.max_paise,
                                                    "stars": v.stars, "basis": v.basis} if v else None)(bonus.of(db, a)))


# ------------------------------------------------------------------ pure math
def test_upfront_math_owner_example_and_rules():
    s = get_settings()
    assert s.advance_pct == 25
    # P = Rs 100, city fee Rs 30 (Jalandhar), non-flagged trade: 25 + 20 + 30 + 9 (18% of 50) = Rs 84 now, Rs 75 later
    f = fees.compute_fees(10000, city="Jalandhar", advance_pct=25)
    assert (f.advance_paise, f.visiting_fee_paise, f.base_fee_paise, f.fee_gst_paise) == (2500, 2000, 3000, 900)
    assert f.customer_pays_paise == 8400 and f.balance_paise == 7500 and f.worker_payout_paise == 2500 and f.scheme == "advance"
    assert f.platform_fee_paise == 5000  # BuildCrew's fees, GST excluded
    # flagged trade, P = Rs 100: + Govt GST on work 5% of 100 = Rs 5 -> Rs 89 now
    p = fees.compute_fees(10000, city="Jalandhar", advance_pct=25, labour_gst_bp=fees.labour_gst_bp(["plumber"], False))
    assert p.labour_gst_paise == 500 and p.labour_gst_bp == 500 and p.customer_pays_paise == 8900 and p.balance_paise == 7500
    # Govt GST on work is 5% of the FULL price, not of the advance
    g = fees.compute_fees(150000, city="Jalandhar", advance_pct=25, labour_gst=True)
    assert g.labour_gst_paise == 7500 and g.customer_pays_paise == 37500 + 7500 + 3000 + 2000 + 900
    # offer: only the platform fee, never the visiting fee (GST then only on what is left)
    o = fees.compute_fees(10000, city="Jalandhar", advance_pct=25, offer_paise=5000, offer_code="first_booking")
    assert o.offer_paise == 3000 and o.fee_gst_paise == 360 and o.customer_pays_paise == 2500 + 2000 + 360
    # card: 2% of the upfront amount only (never of the balance paid directly)
    c = fees.compute_fees(10000, city="Jalandhar", advance_pct=25, method="card")
    assert c.card_charge_paise == fees.bp_of(8400, 200) == 168 and c.customer_pays_paise == 8400 + 168
    # multi-day: per-day fee on extra days; advance on the full multi-day price
    m = fees.compute_fees(300000, days=3, city="Jalandhar", advance_pct=25)
    assert m.base_fee_paise == 3000 + 2 * 500 and m.advance_paise == 75000 and m.balance_paise == 225000
    assert m.fee_gst_paise == fees.pct_of(4000 + 2000, 18)
    # rounding: the advance is rounded half up to the rupee, so the balance is whole rupees
    assert fees.advance_of(10200, 25) == 2600 and fees.advance_of(10100, 25) == 2500 and fees.advance_of(99900, 25) == 25000
    # team escrow (full scheme) unchanged: no visiting fee, the full price is held
    t = fees.compute_fees(240000, days=3, city="Delhi")
    assert t.scheme == "full" and t.visiting_fee_paise == 0 and t.customer_pays_paise == 240000 + 6000 + 1080
    assert fees.visit_bonus("Pune") == 2000 and fees.visiting_fee("Pune") == 2000
    assert all(fees.visiting_fee(c) == 2000 and fees.visit_bonus(c) == 2000 for c in ("Delhi", "Jalandhar", "Noida", "Gurgaon"))


def test_quote_shows_pay_now_and_pay_later_and_worker_gstin_waiver():
    # plumber: flagged trade. A new customer: first-booking offer waives the Rs 30 fee (GST only on the visiting fee)
    j = Job(price=1500, trade="plumber", pay=False)
    assert j.quote["split"] == {"now_inr": 375 + 75 + 20 + 3.6, "later_inr": 1125, "advance_inr": 375,
                                "price_inr": 1500, "advance_pct": 25}
    p = j.accepted
    assert p["scheme"] == "advance" and p["advance_inr"] == 375 and p["balance_inr"] == 1125 and p["visiting_fee_inr"] == 20
    assert p["platform_fee_only_inr"] == 0 and p["offer_discount_inr"] == 30 and p["labour_gst_inr"] == 75 and p["labour_gst_pct"] == 5
    # a GST-registered worker: no Govt GST on work
    w, ph = worker("plumber")
    assert client.patch("/worker/profile", headers=w, json={"gstin": "27AAACG2115R1ZN"}).status_code == 200
    g = Job(price=1500, trade="plumber", pay=False, w=w)
    assert g.accepted["labour_gst_inr"] == 0 and g.accepted["amount_inr"] == 375 + 20 + 3.6


# ------------------------------------------------------------------ worker UPI ID
def test_worker_upi_id_validated_and_shown_only_to_the_hiring_customer():
    w, _ = worker(upi=None)
    assert err(client.patch("/worker/profile", headers=w, json={"upi_id": "not-a-vpa"})) == "err.upi_vpa_invalid"
    r = client.patch("/worker/profile", headers=w, json={"upi_id": " Ramesh.K@OKSBI "}).json()
    assert r["upi_id"] == "ramesh.k@oksbi" and "*" in r["upi"]
    assert client.get("/worker/profile", headers=w).json()["upi_id"] == "ramesh.k@oksbi"
    j = Job(w=w)
    assert j.a()["balance"]["worker_upi"] == "ramesh.k@oksbi" and j.a()["balance"]["job_ref"].startswith("BC")
    # never in the worker card of a quote / browse list
    other = Job(pay=False)
    b = client.get(f"/customer/jobs/{other.jid}", headers=other.c).json()
    assert "ramesh.k@oksbi" not in str(b)


# ------------------------------------------------------------------ release paths
def test_paisa_mila_releases_the_advance_and_earns_the_visit_bonus():
    j = Job(price=100)
    assert j.a()["payment"]["amount_inr"] == 25 + 20 + 3.6  # first booking: Rs 30 fee waived
    assert j.bonus() == ("pending", None, 2000) and j.vb()["max"] == 2000 and j.vb()["basis"] is None
    assert err(j.paid()) == "err.balance_not_due"  # only after the work is done
    j.complete()
    bal = j.a()["balance"]
    assert bal["state"] == "due" and bal["amount_inr"] == 75 and bal["due"]
    assert err(j.paid("upi", "12345")) == "err.utr_invalid"
    assert j.paid("upi", "412345678901").json()["state"] == "marked"
    me = next(x for x in client.get("/worker/assignments", headers=j.w).json() if x["id"] == j.asg)
    assert me["balance"]["state"] == "marked" and me["balance"]["customer_name"] == "Priya" and "worker_upi" not in me["balance"]
    assert me["balance"]["visit_bonus"]["max_inr"] == 20 and me["balance"]["visit_bonus"]["rated"] is False
    out = j.answer(True).json()
    assert out["state"] == "confirmed" and out["advance_state"] == "released"
    assert j.db(lambda db, a, p: (p.escrow_state.value, p.advance_outcome)) == ("released", "confirmed")
    assert j.bonus()[0] == "earned"
    e = client.get("/worker/earnings", headers=j.w).json()  # earned, but the amount waits for the rating ("up to Rs 20")
    assert e["visit_bonus"]["this_month_inr"] == 0 and e["visit_bonus"]["awaiting_rating_jobs"] == 1
    assert e["visit_bonus"]["awaiting_rating_up_to_inr"] == 20
    j.rate(4)  # 4 stars -> Rs 16 of Rs 20
    e = client.get("/worker/earnings", headers=j.w).json()
    assert e["direct_received_inr"] == 75 and e["visit_bonus"]["this_month_inr"] == 16 and e["visit_bonus"]["this_month_jobs"] == 1
    assert e["visit_bonus"]["jobs"][0]["stars"] == 4 and e["visit_bonus"]["jobs"][0]["max_inr"] == 20
    row = next(r for r in e["history"] if r["kind"] == "job")
    assert row["advance_inr"] == 25 and row["direct_inr"] == 75 and row["price_inr"] == 100
    b = client.get(f"/customer/jobs/{j.jid}/bill", headers=j.c).json()
    assert b["direct_payment"]["state"] == "confirmed" and b["direct_payment"]["method"] == "upi" and b["total_paise"] == 4860


def test_auto_release_48h_after_customer_says_paid_and_reminder_after_24h():
    j = Job(price=200)
    j.complete()
    j.db(lambda db, a, p: setattr(a, "completed_at", datetime.now(timezone.utc) - timedelta(hours=25)))
    assert j.a()["balance"]["state"] == "due"
    assert j.db(lambda db, a, p: p.balance_reminded_at is not None)  # the 24 h "please pay" reminder went out (once)
    j.paid("cash")
    assert j.a()["balance"]["auto_release_at"]
    j.db(lambda db, a, p: setattr(p, "balance_marked_at", datetime.now(timezone.utc) - timedelta(hours=47)))
    assert j.a()["payment"]["escrow_state"] == "held"
    j.db(lambda db, a, p: setattr(p, "balance_marked_at", datetime.now(timezone.utc) - timedelta(hours=49)))
    client.get("/worker/assignments", headers=j.w)  # the sweep
    assert j.db(lambda db, a, p: (p.escrow_state.value, p.advance_outcome)) == ("released", "auto")
    assert j.a()["balance"]["state"] == "auto" and j.bonus()[0] == "earned"


def test_nahi_mila_opens_a_dispute_admin_releases_or_refunds():
    admin = tok(ADMIN)
    j = Job(price=400)
    j.complete()
    out = j.answer(False).json()  # the worker can complain before the customer even said "paid"
    assert out["state"] == "not_paid" and out["dispute_open"] and out["advance_state"] == "held"
    assert j.answer(False).status_code == 200  # double tap: one dispute
    d = j.db(lambda db, a, p: [x.id for x in db.scalars(select(Dispute).where(Dispute.assignment_id == a.id))])
    assert len(d) == 1
    row = next(x for x in client.get("/admin/disputes?status=open", headers=admin).json() if x["id"] == str(d[0]))
    assert row["dispute_kind"] == "balance_unpaid" and row["balance"]["amount_inr"] == 300 and "not received" in row["reason"]
    k = client.get("/admin/kpis", headers=admin).json()
    assert k["balance_disputes_open"] >= 1 and k["advances_held_inr"] >= 100
    assert client.post(f"/admin/disputes/{d[0]}/resolve", headers=admin, json={"worker_share_pct": 40}).status_code == 422
    r = client.post(f"/admin/disputes/{d[0]}/resolve", headers=admin, json={"worker_share_pct": 100, "note": "UPI proof seen"})
    assert r.status_code == 200 and "released" in r.json()["resolution"]
    assert j.db(lambda db, a, p: (p.escrow_state.value, p.advance_outcome)) == ("released", "admin_release")
    assert j.bonus()[0] == "earned"
    # the other way: refund the advance (+ its Govt GST on work) to the customer; BuildCrew keeps its fees; bonus forfeited
    k2 = Job(price=1000, trade="plumber")
    k2.complete()
    k2.paid("cash")
    k2.answer(False)
    d2 = k2.db(lambda db, a, p: p.balance_dispute_id)
    r = client.post(f"/admin/disputes/{d2}/resolve", headers=admin, json={"worker_share_pct": 0, "note": "worker lied"})
    assert r.status_code == 200
    assert k2.db(lambda db, a, p: (p.escrow_state.value, p.refund_paise, p.worker_payout_paise, p.platform_fee_paise)) == \
        ("split", 25000 + 5000, 0, 2000)  # kept: visiting fee (first booking waived the platform fee); 5% labour GST back
    assert k2.bonus()[:2] == ("forfeited", "dispute")


def test_two_open_balance_disputes_block_new_posts_and_lower_the_score():
    c, _ = signup("customer", "Late Payer")
    jobs = []
    for _ in range(2):
        j = Job(cust=c)
        j.complete()
        j.answer(False)
        jobs.append(j)
    body = {"location_lat": SITE[0], "location_lng": SITE[1], "address_text": "B-402 Wakad, Pune", "city": "Pune",
            "start_date": str(today_ist() + timedelta(days=1)),
            "work_items": [{"trade": "electrician", "text_description": DESC, "description_language": "en", "photo_keys": PHOTOS}]}
    r = client.post("/customer/jobs", headers=c, json=body)
    assert r.status_code == 409 and err(r) == "err.balance_unpaid_block" and "2" in r.json()["error"]["message"]
    seen = client.get(f"/worker/jobs/{jobs[0].jid}", headers=jobs[0].w).json()["customer_summary"]
    assert seen["unpaid_reports"] == 2 and seen["risk"] in ("disputes", "unpaid_cash") and seen["pay"] != "on_time"
    # "Paisa mila" later closes one complaint -> posting works again
    assert jobs[0].answer(True).json()["state"] == "confirmed"
    assert client.post("/customer/jobs", headers=c, json=body).status_code == 200


# ------------------------------------------------------------------ cancellations + visit bonus
def test_cancellation_rules_and_bonus_outcomes():
    # before the worker arrives: everything back, no bonus at all
    a = Job(price=600)
    r = client.post(f"/customer/jobs/{a.jid}/cancel", headers=a.c).json()
    # (each test customer is new: the first-booking offer waived the Rs 30 platform fee, GST only on the visiting fee)
    assert r["refunded_inr"] == 150 + 20 + 3.6 and a.bonus() is None
    # after arrival (start code verified): advance back, fees kept, the worker's visit bonus is EARNED
    b = Job(price=600)
    b.start()
    r = client.post(f"/customer/jobs/{b.jid}/cancel", headers=b.c).json()
    assert r == {"status": "cancelled", "refunded_inr": 150, "kept_inr": 23.6} and b.bonus() == ("earned", None, 2000)
    assert b.vb()["basis"] == "cancel"  # he travelled, nothing to rate: the full Rs 20
    bill = client.get(f"/customer/jobs/{b.jid}/bill", headers=b.c).json()  # the customer still gets a bill for the fees
    assert bill["total_paise"] == 2360 and bill["lines"][0]["amount_paise"] == 0
    # worker cancels: full refund + strike + bonus forfeited
    c = Job(price=600)
    wid = c.db(lambda db, a, p: a.worker_id)
    r = client.post(f"/worker/assignments/{c.asg}/withdraw", headers=c.w).json()
    assert r["refunded_inr"] == 150 + 20 + 3.6 and c.bonus()[:2] == ("forfeited", "worker_cancelled")
    with SessionLocal() as db:
        assert db.get(WorkerProfile, wid).strikes == 1


def test_no_show_and_refix_forfeit_the_bonus_and_admin_can_restore():
    admin = tok(ADMIN)
    n = Job(price=500)
    n.db(lambda db, a, p: setattr(a, "expected_arrival_at", datetime.now(timezone.utc) - timedelta(hours=3)) or setattr(
        a, "journey_started_at", datetime.now(timezone.utc) - timedelta(hours=4)))
    r = client.post(f"/customer/jobs/{n.jid}/no-show", headers=n.c)
    assert r.status_code == 200 and r.json()["refunded_inr"] == 125 + 20 + 3.6
    assert n.bonus()[:2] == ("forfeited", "no_show")
    f = Job(price=500, trade="plumber")
    f.complete()
    f.paid("cash")
    f.answer(True)
    assert f.bonus()[0] == "earned"
    r = client.post(f"/customer/jobs/{f.jid}/refix", headers=f.c, json={"reason": "Leaking again after a day", "photos": PHOTOS[:1]})
    assert r.status_code == 200, r.text
    assert f.bonus()[:2] == ("forfeited", "refix")
    rows = client.get("/admin/visit-bonuses?status=forfeited", headers=admin).json()["rows"]
    mine = next(x for x in rows if x["job_id"] == f.jid)
    assert client.post(f"/admin/visit-bonuses/{mine['id']}/restore", headers=admin).json()["status"] == "earned"
    assert client.post(f"/admin/visit-bonuses/{mine['id']}/restore", headers=admin).status_code == 422


def test_monthly_bonus_run_ist_month_boundary_and_idempotent():
    # 30 Nov 19:00 UTC is already 1 Dec in India
    assert bonus.month_of(datetime(2026, 11, 30, 19, 0, tzinfo=timezone.utc)) == "2026-12"
    assert bonus.month_of(datetime(2026, 11, 30, 18, 0, tzinfo=timezone.utc)) == "2026-11"
    assert bonus.pay_date("2026-12").isoformat() == "2027-01-01"
    w, ph = worker()
    j1, j2 = Job(price=300, w=w), Job(price=300, w=w)
    for j, stars in ((j1, 5), (j2, 3)):
        j.complete()
        j.paid("cash")
        j.answer(True)
        j.rate(stars)  # 5* -> Rs 20, 3* -> Rs 12
    wid = j1.db(lambda db, a, p: a.worker_id)
    with SessionLocal() as db:  # earned "last month" (IST) -> payable now; a fresh one stays for next month
        for vb in db.scalars(select(VisitBonus).where(VisitBonus.worker_id == wid)):
            vb.month = "2000-01"
        db.commit()
    earn0 = client.get("/worker/earnings", headers=w).json()
    assert earn0["visit_bonus"]["earned_unpaid_inr"] == 32 and earn0["visit_bonus"]["this_month_inr"] == 0
    with SessionLocal() as db:
        late_dec = datetime(2000, 1, 31, 18, 29, tzinfo=timezone.utc)  # 23:59 IST on 31 Jan: still January
        assert bonus.month_of(late_dec) == "2000-01" and bonus.run_monthly(db, at=late_dec)["jobs"] == 0
        db.rollback()
    admin = tok(ADMIN)
    s = client.get("/admin/visit-bonuses", headers=admin).json()["summary"]
    assert s["payable_now_inr"] >= 32
    out = client.post("/admin/visit-bonuses/run", headers=admin).json()
    assert out["workers"] >= 1 and out["amount_inr"] >= 32
    again = client.post("/admin/visit-bonuses/run", headers=admin).json()
    assert again["jobs"] == 0  # idempotent
    with SessionLocal() as db:
        rows = db.scalars(select(VisitBonus).where(VisitBonus.worker_id == wid)).all()
        assert {r.status for r in rows} == {"paid"} and len({r.payout_id for r in rows}) == 1
        po = db.get(Payout, rows[0].payout_id)
        assert po.source == "bonus" and po.amount_paise == 3200
    e = client.get("/worker/earnings", headers=w).json()
    assert e["visit_bonus"]["payouts"][0] == {"month": "2000-01", "amount_inr": 32, "jobs": 2, "paid_on": "2000-02-01"}
    assert e["total_earned_inr"] == 75 + 75 + 32  # two advances + the bonus
    k = client.get("/admin/kpis", headers=admin).json()
    assert k["visit_bonus_cost_inr"] >= 32 and k["visit_bonus"]["paid_inr"] >= 32


def test_contractor_team_jobs_keep_the_full_escrow():
    h, _ = signup("customer", "Site Boss")
    with SessionLocal() as db:
        from app.enums import CustomerType
        u = db.scalar(select(User).where(User.name == "Site Boss").order_by(User.created_at.desc()))
        u.customer_profile.type = CustomerType.contractor
        db.commit()
    r = client.post("/customer/jobs", headers=h, json={
        "location_lat": SITE[0], "location_lng": SITE[1], "address_text": "Site 4", "city": "Pune", "kind": "team",
        "start_date": str(today_ist()), "work_items": [{"trade": "helper", "text_description": DESC, "description_language": "en",
                                                       "photo_keys": PHOTOS, "headcount": 2, "days": 3, "daily_wage_inr": 900}]})
    assert r.status_code == 200, r.text
    w, _ = worker("helper")
    b = client.post("/worker/bids", headers=w, json={"job_id": r.json()["id"], "price_inr": 900}).json()
    acc = client.post(f"/customer/jobs/{r.json()['id']}/bids/{b['id']}/accept", headers=h).json()
    p = acc["payment"]
    assert p["scheme"] == "full" and p["visiting_fee_inr"] == 0 and p["advance_inr"] == 0 and p["worker_payout_inr"] == 2700
    with SessionLocal() as db:
        assert db.scalar(select(VisitBonus).where(VisitBonus.assignment_id == uuid.UUID(acc["assignment_id"]))) is None
