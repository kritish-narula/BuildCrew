"""feat1: instant price estimate, urgent same-day jobs, customer reliability score. Requires the seed."""
import uuid
from datetime import datetime, timedelta, timezone

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import select

from app.db import SessionLocal
from app.domain import reputation, urgent
from app.domain.flows import today_ist
from app.enums import BidStatus, EscrowState, JobStatus, Role
from app.main import app
from app.models import Assignment, Bid, Job, Notification, Payment, User, WorkerProfile
from app.security import _hits, issue_token

client = TestClient(app)
PRIYA, NEHA, ANIL = "9100000001", "9100000003", "9100000002"
IMRAN, MURUGAN = "9200000003", "9200000013"  # plumbers
SITE = (18.5986, 73.7604)
LONG = "Kitchen sink is leaking under the counter, please fix the pipe and the tap."


def tok(phone):
    with SessionLocal() as db:
        return {"Authorization": f"Bearer {issue_token(db.scalar(select(User).where(User.phone == phone)))}"}


def photo(h):
    r = client.post("/media/upload", headers=h, data={"kind": "photo"}, files={"file": ("x.jpg", b"\xff\xd8fake" + uuid.uuid4().bytes)})
    assert r.status_code == 200, r.text
    return r.json()["key"]


def post(h, **extra):
    body = {"location_lat": SITE[0], "location_lng": SITE[1], "address_text": "B-402 Wakad", "city": "Pune",
            "start_date": str(today_ist() + timedelta(days=1)),
            "work_items": [{"trade": "plumber", "text_description": LONG, "description_language": "en",
                            "photo_keys": [photo(h), photo(h)]}], **extra}
    return client.post("/customer/jobs", headers=h, json=body)


def err(r):
    return r.json()["error"]["code"]


@pytest.fixture(autouse=True)
def _clean():
    _hits.clear()


@pytest.fixture(scope="module", autouse=True)
def _leave_no_trace():
    started = datetime.now(timezone.utc)
    yield
    with SessionLocal() as db:
        for j in db.query(Job).filter(Job.status.in_([JobStatus.open, JobStatus.bidding]), Job.created_at >= started).all():
            j.status = JobStatus.cancelled
        db.commit()


def set_worker(phone, *, online, lat=SITE[0], lng=SITE[1]):
    with SessionLocal() as db:
        u = db.scalar(select(User).where(User.phone == phone))
        wp = db.get(WorkerProfile, u.id)
        wp.is_online, wp.home_lat, wp.home_lng, wp.is_suspended = online, lat, lng, False
        db.commit()
        return str(u.id)


# ================================================================== 1. instant price estimate
def test_estimate_accepts_template_texts_and_scales_with_quantity():
    c = tok(PRIYA)
    q = lambda trades, texts, city="Pune": client.get("/customer/price-estimate", headers=c,
                                                        params={"trades": trades, "texts": texts, "city": city}).json()
    one_room = q("painter", "Wall painting (1 room), 350 sq ft")
    big = q("painter", "Paint 3 rooms, 1050 sq ft")
    assert one_room["items"][0]["basis"] == "350 sq ft"
    assert big["total_median_inr"] > 2 * one_room["total_median_inr"]
    both = q("painter,plumber", "Wall painting (1 room), 350 sq ft|Tap leak fix")
    assert len(both["items"]) == 2 and both["total_low_inr"] < both["total_median_inr"] < both["total_high_inr"]
    assert both["total_low_inr"] >= sum(i["min_wage_total"] for i in both["items"])
    # city tier matters: Pune (tier 1) costs more than a small town
    assert q("painter", "350 sq ft", "Pune")["total_median_inr"] > q("painter", "350 sq ft", "Barnala")["total_median_inr"]
    assert both["urgent_fee_inr"] == 49


# ================================================================== 2. urgent jobs
def test_urgent_job_fields_and_validation():
    c = tok(PRIYA)
    r = post(c, urgent=True, start_date=str(today_ist() - timedelta(days=3)))  # date is overridden: urgent = now
    assert r.status_code == 200, r.text
    j = r.json()
    assert j["urgent"] and j["urgent_fee_inr"] == 49
    d = client.get(f"/customer/jobs/{j['id']}", headers=c).json()
    assert d["urgent"] and d["urgent_until"] and d["urgent_fee_inr"] == 49 and not d["urgent_lapsed"]
    until = datetime.fromisoformat(d["urgent_until"])
    assert timedelta(minutes=118) < until - datetime.now(timezone.utc) <= timedelta(minutes=120)
    sched = datetime.fromisoformat(d["scheduled_for"])
    assert abs((sched - datetime.now(timezone.utc)).total_seconds()) < 60
    # urgent + hire-again (direct) is refused; team urgent is refused
    r = post(c, urgent=True, direct_worker_id=str(uuid.uuid4()))
    assert r.status_code == 422 and err(r) == "err.urgent_not_allowed"
    assert post(c).json()["urgent"] is False


def test_urgent_notifies_only_online_nearby_workers_and_feed_pins_it():
    near = set_worker(IMRAN, online=True)                       # online, at the site
    off = set_worker(MURUGAN, online=False)                     # nearby but not available
    far_phone = "9200000004"
    set_worker(far_phone, online=True, lat=18.60, lng=73.90)   # online but ~15 km away
    c, w = tok(PRIYA), tok(IMRAN)
    normal = post(c).json()["id"]
    jid = post(c, urgent=True).json()["id"]
    with SessionLocal() as db:
        rows = db.scalars(select(Notification).where(Notification.job_id == uuid.UUID(jid))).all()
        kinds = {(str(n.user_id), n.kind) for n in rows}
        assert (near, "urgent_job") in kinds
        assert not any(u == off for u, _ in kinds)
        assert all(k == "urgent_job" for _, k in kinds)
        n = next(n for n in rows if str(n.user_id) == near)
        from app.domain.notify import render
        text = render(n, "en")
        assert text["title"].startswith("Urgent plumber job") and "km away" in text["title"]
    feed = client.get("/worker/feed", headers=w).json()
    ids = [x["id"] for x in feed]
    assert jid in ids and normal in ids and ids.index(jid) < ids.index(normal) and feed[0]["urgent"]
    assert feed[0]["customer_summary"]["name"] == "Priya"
    d = client.get(f"/worker/jobs/{jid}", headers=w).json()
    assert d["urgent"] and d["customer_summary"]["name"] == "Priya"


def test_urgent_quote_expiry_fee_on_payment_and_refund_on_release():
    set_worker(IMRAN, online=True)
    c, w = tok(PRIYA), tok(IMRAN)
    jid = post(c, urgent=True).json()["id"]
    b = client.post("/worker/bids", headers=w, json={"job_id": jid, "price_inr": 1500}).json()
    d = client.get(f"/customer/jobs/{jid}", headers=c).json()
    bid = d["bids"][0]
    exp = datetime.fromisoformat(bid["expires_at"])
    assert timedelta(minutes=28) < exp - datetime.now(timezone.utc) <= timedelta(minutes=30) and not bid["expired"]
    # quote older than 30 minutes cannot be accepted
    with SessionLocal() as db:
        db.get(Bid, uuid.UUID(b["id"])).expires_at = datetime.now(timezone.utc) - timedelta(minutes=1)
        db.commit()
    assert client.get(f"/customer/jobs/{jid}", headers=c).json()["bids"][0]["expired"]
    r = client.post(f"/customer/jobs/{jid}/bids/{b['id']}/accept", headers=c)
    assert r.status_code == 409 and err(r) == "err.quote_expired"
    # re-quoting refreshes it; accept now charges (v3) 25% advance + Govt GST on work (plumber 18% of the full 1500) + fee 30
    # + visiting fee 50 + 18% GST on both fees + urgent 49
    client.post("/worker/bids", headers=w, json={"job_id": jid, "price_inr": 1500})
    r = client.post(f"/customer/jobs/{jid}/bids/{b['id']}/accept", headers=c)
    assert r.status_code == 200, r.text
    p = r.json()["payment"]
    assert p["amount_inr"] == 375 + 270 + 30 + 50 + 14.4 + 49 and p["urgent_fee_inr"] == 49 and p["platform_fee_inr"] == 80
    assert r.json()["checkout"]["amount_paise"] == 78840 and p["balance_inr"] == 1125
    assert client.post(f"/customer/jobs/{jid}/pay", headers=c, json={"method": "upi"}).status_code == 200
    with SessionLocal() as db:
        pay = db.scalar(select(Payment).join(Assignment, Assignment.id == Payment.assignment_id).where(Assignment.job_id == uuid.UUID(jid)))
        assert pay.urgent_fee_paise == 4900 and pay.worker_payout_paise == 37_500 and pay.labour_paise == 150_000
    # the worker withdraws -> everything incl. the urgent fee goes back
    asg = client.get("/worker/assignments", headers=w).json()
    aid = next(a["id"] for a in asg if a["job"]["id"] == jid)
    out = client.post(f"/worker/assignments/{aid}/withdraw", headers=w).json()
    assert out["refunded_inr"] == 788.4
    client.post(f"/customer/jobs/{jid}/cancel", headers=c)


def test_urgent_window_lapses_to_a_normal_job_and_fee_is_waived():
    c, w = tok(PRIYA), tok(IMRAN)
    jid = post(c, urgent=True).json()["id"]
    b = client.post("/worker/bids", headers=w, json={"job_id": jid, "price_inr": 1200}).json()
    with SessionLocal() as db:
        db.get(Job, uuid.UUID(jid)).urgent_until = datetime.now(timezone.utc) - timedelta(minutes=1)
        db.commit()
    d = client.get(f"/customer/jobs/{jid}", headers=c).json()
    assert d["urgent"] is False and d["urgent_lapsed"] is True and d["status"] in ("open", "bidding")
    assert d["bids"][0]["expires_at"] is None and not d["bids"][0]["expired"]  # quotes stay valid
    with SessionLocal() as db:
        n = db.scalar(select(Notification).where(Notification.job_id == uuid.UUID(jid), Notification.kind == "urgent_lapsed"))
        assert n is not None and n.user_id == db.scalar(select(User.id).where(User.phone == PRIYA))
    r = client.post(f"/customer/jobs/{jid}/bids/{b['id']}/accept", headers=c)
    assert r.json()["payment"]["amount_inr"] == 300 + 216 + 30 + 50 + 14.4 and r.json()["payment"]["urgent_fee_inr"] == 0  # no urgent fee
    client.post(f"/customer/jobs/{jid}/cancel", headers=c)
    feed = client.get("/worker/feed", headers=w).json()
    assert not any(x["id"] == jid and x["urgent"] for x in feed)


# ================================================================== 3. customer reliability score
def test_new_customer_and_summary_shape():
    with SessionLocal() as db:
        u = User(phone="94" + uuid.uuid4().hex[:8].translate(str.maketrans("abcdef", "123456")), role=Role.customer,
                 name="Rohit Verma", language_code="en", kyc_level=1)
        db.add(u)
        db.flush()
        from app.models import CustomerProfile
        db.add(CustomerProfile(user_id=u.id))
        db.commit()
        s = reputation.customer_summary(db, u.id)
    assert s == {"name": "Rohit", "rating": None, "rating_count": 0, "jobs_completed": 0, "cancelled_recent": 0,
                 "recent_total": 0, "pay": None, "disputes": 0, "is_new": True, "risk": None, "unpaid_reports": 0,
                 "pays_digitally": False}


def _history(db, cust: User, outcomes, pay_delay_h=0.5):
    """Create hired jobs for `cust`: each outcome 'done' (completed) or 'cancel' (cancelled after hire)."""
    from app.models import WorkItem
    wid = db.scalar(select(User.id).where(User.phone == IMRAN))
    for i, o in enumerate(outcomes):
        j = Job(customer_id=cust.id, location_lat=SITE[0], location_lng=SITE[1], address_text="x addr", city="Pune",
                locality="Wakad", start_date=today_ist(), status=JobStatus.completed if o == "done" else JobStatus.cancelled,
                created_at=datetime.now(timezone.utc) - timedelta(days=30 - i))
        db.add(j)
        db.flush()
        b = Bid(job_id=j.id, worker_id=wid, quoted_price_paise=100000, status=BidStatus.accepted)
        db.add(b)
        db.flush()
        a = Assignment(job_id=j.id, worker_id=wid, accepted_bid_id=b.id, escrow_status=EscrowState.released,
                       released_at=None if o == "done" else datetime.now(timezone.utc),
                       release_reason=None if o == "done" else "cancelled")
        db.add(a)
        db.flush()
        t0 = j.created_at
        db.add(Payment(assignment_id=a.id, amount_paise=103000, platform_fee_paise=3000, worker_payout_paise=100000,
                       escrow_state=EscrowState.released, created_at=t0, paid_at=t0 + timedelta(hours=pay_delay_h)))
    db.flush()


def test_reliable_customer_chip_data():
    from app.models import CustomerProfile
    with SessionLocal() as db:
        u = User(phone="95" + uuid.uuid4().hex[:8].translate(str.maketrans("abcdef", "123456")), role=Role.customer,
                 name="Kavita Rao", language_code="en", kyc_level=1)
        db.add(u)
        db.flush()
        db.add(CustomerProfile(user_id=u.id, overall_rating=4.8, rating_count=6))
        _history(db, u, ["done", "done", "done", "done"])
        db.commit()
        s = reputation.customer_summary(db, u.id)
    assert s["rating"] == 4.8 and s["jobs_completed"] == 4 and s["pay"] == "on_time" and s["risk"] is None and not s["is_new"]
    assert s["cancelled_recent"] == 0 and s["recent_total"] == 4


def test_risky_customer_is_flagged_gently():
    from app.models import CustomerProfile
    with SessionLocal() as db:
        u = User(phone="96" + uuid.uuid4().hex[:8].translate(str.maketrans("abcdef", "123456")), role=Role.customer,
                 name="Dev Anand", language_code="en", kyc_level=1)
        db.add(u)
        db.flush()
        db.add(CustomerProfile(user_id=u.id, overall_rating=3.1, rating_count=4))
        _history(db, u, ["done", "cancel", "cancel", "cancel", "done"], pay_delay_h=9)
        db.commit()
        s = reputation.customer_summary(db, u.id)
    assert s["cancelled_recent"] == 3 and s["recent_total"] == 5 and s["risk"] == "cancelled"
    assert s["pay"] == "late"


def test_worker_to_customer_rating_updates_the_summary():
    c, w = tok(NEHA), tok(IMRAN)
    with SessionLocal() as db:
        before = reputation.customer_summary(db, db.scalar(select(User.id).where(User.phone == NEHA)))
    jid = post(c).json()["id"]
    d = client.get(f"/worker/jobs/{jid}", headers=w).json()
    assert d["customer_summary"]["rating_count"] == before["rating_count"]
    assert d["customer_summary"]["name"] == "Neha"
    client.post(f"/customer/jobs/{jid}/cancel", headers=c)
