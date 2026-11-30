"""Admin v2: dispute evidence, team jobs, worker ops, payouts/webhooks, support, extended KPIs.

Every test runs inside ONE outer transaction that is rolled back at module end (the app's get_db is overridden with
a session joined to it), so nothing here leaks into the seed the other test modules rely on."""
import uuid
from datetime import date, datetime, timedelta, timezone

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.db import SessionLocal, engine, get_db
from app.domain import flows, trust
from app.enums import BidStatus, DisputeStatus, EscrowState, JobStatus, Role, SupportChannel, TicketStatus, Trade
from app.main import app
from app.models import (
    Assignment, AssignmentEvent, Attendance, Bid, ChatMessage, Dispute, Job, Payment, Payout, Rating, SupportTicket,
    User, WebhookEvent, WorkerProfile, WorkItem, WorkItemPhoto,
)
from app.enums import RatingDirection
from app.security import _hits, issue_token

client = TestClient(app)
ADMIN, PRIYA, RAMESH = "9000000001", "9100000001", "9200000001"
NOW = datetime.now(timezone.utc)


@pytest.fixture(scope="module")
def db():
    conn = engine.connect()
    outer = conn.begin()
    s = Session(bind=conn, join_transaction_mode="create_savepoint", autoflush=False, expire_on_commit=False)

    def override():
        yield Session(bind=conn, join_transaction_mode="create_savepoint", autoflush=False, expire_on_commit=False)

    app.dependency_overrides[get_db] = override
    yield s
    app.dependency_overrides.pop(get_db, None)
    s.close()
    outer.rollback()
    conn.close()


@pytest.fixture(autouse=True)
def _clear():
    _hits.clear()


def tok(phone: str) -> dict:
    with SessionLocal() as s:
        return {"Authorization": f"Bearer {issue_token(s.scalar(select(User).where(User.phone == phone)))}"}


def mk_user(db, role, name, kyc=1, **wp):
    u = User(phone="9" + uuid.uuid4().hex[:9].translate(str.maketrans("abcdef", "123456")), role=role, name=name, kyc_level=kyc, language_code="en")
    db.add(u)
    db.flush()
    if role == Role.worker:
        db.add(WorkerProfile(user_id=u.id, trades=["plumber"], city="Pune", upi_id="test@okaxis", **wp))
    db.flush()
    return u


def mk_job(db, cust, *, kind="single", trades=(Trade.plumber,), headcount=1, status=JobStatus.assigned):
    j = Job(customer_id=cust.id, location_lat=18.5, location_lng=73.8, address_text="Plot 1, Baner", city="Pune", locality="Baner",
            start_date=date.today(), status=status, kind=kind, created_at=NOW - timedelta(days=3),
            scheduled_for=NOW + timedelta(hours=5), time_slot="morning")
    db.add(j)
    db.flush()
    items = []
    for i, tr in enumerate(trades):
        wi = WorkItem(job_id=j.id, sort_order=i, trade=tr, text_description="Fix the leaking pipe in the bathroom", description_language="en",
                      headcount=headcount, days=2, daily_wage_paise=90000 if kind == "team" else None)
        db.add(wi)
        db.flush()
        db.add(WorkItemPhoto(work_item_id=wi.id, photo_url=f"https://example.test/before{i}.jpg", sort_order=0))
        items.append(wi)
    db.flush()
    return j, items


def hire(db, j, worker, price=150000, item=None, state=EscrowState.held, **kw):
    b = Bid(job_id=j.id, worker_id=worker.id, quoted_price_paise=price, status=BidStatus.accepted, work_item_id=item.id if item else None,
            created_at=j.created_at + timedelta(minutes=45))
    db.add(b)
    db.flush()
    a = Assignment(job_id=j.id, worker_id=worker.id, accepted_bid_id=b.id, escrow_status=state, work_item_id=item.id if item else None,
                   days_planned=2 if item else 1, started_at=NOW - timedelta(hours=30), **kw)
    db.add(a)
    db.flush()
    amount = price * (2 if item else 1)
    db.add(Payment(assignment_id=a.id, amount_paise=amount + 3000, platform_fee_paise=3000, worker_payout_paise=amount, escrow_state=state,
                   razorpay_ref=f"order_t_{a.id.hex[:8]}", razorpay_payment_id=f"pay_t_{a.id.hex[:8]}", paid_at=NOW - timedelta(hours=40), method="upi"))
    db.flush()
    return a


def test_all_new_endpoints_are_admin_only(db):
    cust = tok(PRIYA)
    for path in ("/admin/kpis", "/admin/payouts", "/admin/webhooks", "/admin/support", "/admin/disputes", f"/admin/workers/{uuid.uuid4()}"):
        assert client.get(path, headers=cust).status_code == 403, path
        assert client.get(path).status_code in (401, 403), path
    assert client.post(f"/admin/payouts/{uuid.uuid4()}/retry", headers=cust).status_code == 403
    assert client.post(f"/admin/workers/{uuid.uuid4()}/suspend", headers=cust, json={"suspend": True, "reason": "x"}).status_code == 403
    assert client.post(f"/admin/support/{uuid.uuid4()}/status", headers=cust, json={"status": "closed"}).status_code == 403


def test_kpis_extended(db):
    cust = mk_user(db, Role.customer, "KPI Cust")
    w = mk_user(db, Role.worker, "KPI Worker")
    j, _ = mk_job(db, cust)
    hire(db, j, w)
    db.add(Payout(worker_id=w.id, amount_paise=50000, upi_masked="te****@okaxis", status="failed", source="auto"))
    db.commit()
    k = client.get("/admin/kpis", headers=tok(ADMIN)).json()
    for key in ("active_jobs", "gmv_inr", "open_disputes", "police_pending"):  # v1 keys keep working
        assert key in k
    for key in ("jobs_today", "open_jobs", "urgent_jobs", "avg_first_quote_min", "hire_rate_pct", "gmv_today_inr", "gmv_7d_inr",
                "payouts_pending_count", "payouts_pending_inr", "payouts_failed_count", "top_localities"):
        assert key in k, key
    assert k["gmv_7d_inr"] >= k["gmv_today_inr"] >= 0 and k["gmv_7d_inr"] > 0
    assert k["payouts_failed_count"] >= 1 and k["payouts_pending_inr"] >= 500
    assert 0 <= k["hire_rate_pct"] <= 100 and k["avg_first_quote_min"] is not None
    assert k["top_localities"] and {"locality", "city", "jobs"} <= set(k["top_localities"][0])


def test_dispute_evidence_filters_and_resolution(db):
    admin = tok(ADMIN)
    cust = mk_user(db, Role.customer, "Dispute Cust")
    w = mk_user(db, Role.worker, "Dispute Worker")
    j, _ = mk_job(db, cust, status=JobStatus.in_progress)
    a = hire(db, j, w, price=400000, proof_photos=["https://example.test/after1.jpg"], worker_done_note="Pipe replaced, tested")
    flows.add_event(db, a, "worker_done", "worker", note="Pipe replaced", photos=["https://example.test/after1.jpg"])
    flows.add_event(db, a, "rework_requested", "customer", reasons=["not_clean", "incomplete"], note="Still wet", photos=["https://example.test/wet.jpg"])
    db.add_all([ChatMessage(job_id=j.id, sender_id=cust.id, recipient_id=w.id, body="Still leaking", created_at=NOW - timedelta(hours=5)),
                ChatMessage(job_id=j.id, sender_id=w.id, recipient_id=cust.id, body="Coming tomorrow", created_at=NOW - timedelta(hours=4))])
    db.add(Rating(assignment_id=a.id, direction=RatingDirection.customer_to_worker, rater_id=cust.id, ratee_id=w.id, quality=2, timeliness=3,
                  behaviour=3, value_for_money=2, overall=2.5, comment="leaks"))
    db.add(Rating(assignment_id=a.id, direction=RatingDirection.worker_to_customer, rater_id=w.id, ratee_id=cust.id, clarity=4, timely_payment=5,
                  overall=4.5))
    db.flush()
    d = flows.raise_dispute(db, cust, a, "Leak is back and the worker is not answering")
    d.created_at = NOW - timedelta(hours=60)
    db.commit()

    # list: filters
    allr = client.get("/admin/disputes", headers=admin).json()
    row = next(x for x in allr if x["id"] == str(d.id))
    assert row["age_hours"] >= 59 and row["amount_inr"] == 4030
    assert str(d.id) in [x["id"] for x in client.get("/admin/disputes?status=open", headers=admin).json()]
    assert str(d.id) not in [x["id"] for x in client.get("/admin/disputes?status=resolved", headers=admin).json()]
    assert str(d.id) in [x["id"] for x in client.get("/admin/disputes?older_than_hours=48", headers=admin).json()]
    assert str(d.id) not in [x["id"] for x in client.get("/admin/disputes?older_than_hours=100", headers=admin).json()]
    assert str(d.id) in [x["id"] for x in client.get("/admin/disputes?min_amount=4000&max_amount=4100", headers=admin).json()]
    assert str(d.id) not in [x["id"] for x in client.get("/admin/disputes?min_amount=5000", headers=admin).json()]

    # detail: full evidence
    ev = client.get(f"/admin/disputes/{d.id}", headers=admin).json()
    e = ev["evidence"]
    assert e["before_photos"] == ["https://example.test/before0.jpg"] and e["proof_photos"] == ["https://example.test/after1.jpg"]
    assert e["worker_note"] == "Pipe replaced, tested"
    assert len(e["sendbacks"]) == 1 and e["sendbacks"][0]["reasons"] == ["not_clean", "incomplete"] and e["sendbacks"][0]["photos"] == ["https://example.test/wet.jpg"]
    kinds = [t["kind"] for t in e["timeline"]]
    assert kinds[:2] == ["worker_done", "rework_requested"] and "disputed" in kinds
    assert [m["from"] for m in ev["chat"]] == ["customer", "worker"]
    assert set(e["ratings"]) == {"customer_to_worker", "worker_to_customer"}
    assert ev["payment"]["escrow_state"] == "held" and ev["payment"]["razorpay_payment_id"].startswith("pay_t_")
    assert ev["customer"]["phone"] and ev["worker"]["phone"] and ev["age_hours"] >= 59

    # resolve with a split: 30 % to the worker, refund the rest, strike
    r = client.post(f"/admin/disputes/{d.id}/resolve", headers=admin, json={"worker_share_pct": 30, "penalise": True, "note": "partial"})
    assert r.status_code == 200 and r.json()["status"] == "resolved"
    after = client.get(f"/admin/disputes/{d.id}", headers=admin).json()
    assert after["status"] == "resolved" and after["payment"]["escrow_state"] == "split" and after["payment"]["refund_inr"] > 0
    assert after["resolved_at"] and after["worker"]["strikes"] == 1
    assert str(d.id) in [x["id"] for x in client.get("/admin/disputes?status=resolved", headers=admin).json()]
    assert client.post(f"/admin/disputes/{d.id}/resolve", headers=admin, json={"worker_share_pct": 0, "note": ""}).status_code == 409


def test_team_job_detail_roster_attendance_and_settlement(db):
    admin = tok(ADMIN)
    cust = mk_user(db, Role.customer, "Contractor")
    w1, w2 = mk_user(db, Role.worker, "Mason One"), mk_user(db, Role.worker, "Mason Two")
    j, (mason,) = mk_job(db, cust, kind="team", trades=(Trade.mason,), headcount=3, status=JobStatus.in_progress)
    a1, a2 = hire(db, j, w1, 90000, mason), hire(db, j, w2, 90000, mason, state=EscrowState.released)
    for dd in (1, 0):
        db.add(Attendance(assignment_id=a1.id, checkin_at=NOW - timedelta(days=dd, hours=1), checkin_lat=18.5, checkin_lng=73.8,
                          checkout_at=NOW - timedelta(days=dd), geofence_ok=bool(dd), code_status="verified"))
    db.commit()
    det = client.get(f"/admin/jobs/{j.id}", headers=admin).json()
    assert det["kind"] == "team" and det["scheduled_for"] and det["time_slot"] == "morning" and det["urgent"] is False
    t = det["team_roster"]
    assert t["summary"]["headcount"] == 3 and t["summary"]["filled"] == 2 and len(t["workers"]) == 2
    row = next(x for x in t["workers"] if x["worker"]["name"] == "Mason One")
    assert len(row["attendance"]) == 2 and row["days_worked"] == 2 and row["attendance"][1]["geofence_ok"] is False
    settled = next(x for x in t["workers"] if x["worker"]["name"] == "Mason Two")
    assert settled["settled"] and settled["settlement_inr"] == 1800
    assert det["work_items"][0]["headcount"] == 3 and det["work_items"][0]["daily_wage_inr"] == 900
    assert det["assignment"] is None and len(det["hires"]) == 2
    lst = next(x for x in client.get("/admin/jobs?kind=team", headers=admin).json() if x["id"] == str(j.id))
    assert lst["team"]["filled"] == 2 and lst["urgent"] is False
    assert all(x["kind"] == "team" for x in client.get("/admin/jobs?kind=team", headers=admin).json())


def test_withdrawals_refix_links_and_direct_requests(db):
    admin = tok(ADMIN)
    cust = mk_user(db, Role.customer, "Cust R")
    w = mk_user(db, Role.worker, "Worker R", completed_jobs=5)
    w2 = mk_user(db, Role.worker, "Worker R2")
    j, _ = mk_job(db, cust, status=JobStatus.completed)
    # a hire that was released (worker withdrew) + the successful one, then a free re-fix
    old = hire(db, j, w2, 100000, released_at=NOW - timedelta(days=2), release_reason="worker_withdrew")
    a = hire(db, j, w, 120000, state=EscrowState.released, completed_at=NOW - timedelta(days=1))
    db.scalar(select(Payment).where(Payment.assignment_id == a.id)).released_at = NOW - timedelta(days=1)
    db.flush()
    refix = trust.request_refix(db, cust, a, "Pipe joint dripping again", ["k/photo.jpg"])
    j.direct_worker_id, j.direct_until = w.id, NOW + timedelta(hours=1)
    db.commit()
    det = client.get(f"/admin/jobs/{j.id}", headers=admin).json()
    assert {h["release_reason"] for h in det["hires"]} >= {"worker_withdrew"}
    assert det["refix_jobs"] == [{"job_id": str(refix.job_id), "reason": "Pipe joint dripping again", "worker": "Worker R"}]
    assert det["direct_request"]["state"] == "pending" and det["direct_request"]["worker"]["name"] == "Worker R"
    child = client.get(f"/admin/jobs/{refix.job_id}", headers=admin).json()
    assert child["refix_parent_job_id"] == str(j.id) and child["refix_reason"] == "Pipe joint dripping again"
    lst = {x["id"]: x for x in client.get("/admin/jobs", headers=admin).json()}
    assert lst[str(refix.job_id)]["refix_of_job_id"] == str(j.id) and lst[str(j.id)]["hires_ended"] == 1 and lst[str(j.id)]["direct"] == "pending"


def test_worker_detail_and_suspend_with_reason(db):
    admin = tok(ADMIN)
    w = mk_user(db, Role.worker, "Ops Worker", completed_jobs=12, refix_count=2, strikes=1)
    db.commit()
    det = client.get(f"/admin/workers/{w.id}", headers=admin).json()
    assert det["level_card"]["code"] and det["streak"]["weeks"] >= 0 and det["warranty"]["refixes"] == 2 and det["strikes"] == 1
    assert "availability" in det and det["suspension_history"] == []
    lst = next(x for x in client.get("/admin/workers", headers=admin).json() if x["id"] == str(w.id))
    assert lst["level"] and "streak_weeks" in lst and lst["refix_rate"] == round(2 / 12, 4)
    r = client.post(f"/admin/workers/{w.id}/suspend", headers=admin, json={"suspend": True, "reason": "Abusive to customer"})
    assert r.json() == {"suspended": True, "strikes": 1, "reason": "Abusive to customer"}
    det = client.get(f"/admin/workers/{w.id}", headers=admin).json()
    assert det["suspended"] and det["suspension_history"][0]["reason"] == "Abusive to customer"
    assert client.get("/admin/workers?suspended=true", headers=admin).json()
    client.post(f"/admin/workers/{w.id}/suspend", headers=admin, json={"suspend": False, "reason": "Appeal accepted"})
    det = client.get(f"/admin/workers/{w.id}", headers=admin).json()
    assert not det["suspended"] and det["strikes"] == 0 and {h["action"] for h in det["suspension_history"]} == {"worker.reinstated", "worker.suspended"}
    assert client.get(f"/admin/workers/{uuid.uuid4()}", headers=admin).status_code == 404


def test_payouts_summary_failed_retry_and_webhooks(db):
    admin = tok(ADMIN)
    w = mk_user(db, Role.worker, "Payout Worker")
    p = Payout(worker_id=w.id, amount_paise=250000, upi_masked="te****@okaxis", status="failed", source="auto", provider_ref="pout_old")
    paid = Payout(worker_id=w.id, amount_paise=100000, upi_masked="te****@okaxis", status="paid", source="auto", paid_at=NOW)
    db.add_all([p, paid, WebhookEvent(id=f"evt_{uuid.uuid4().hex[:10]}", event="payment.captured"),
                WebhookEvent(id=f"evt_{uuid.uuid4().hex[:10]}", event="refund.processed")])
    db.commit()
    out = client.get("/admin/payouts", headers=admin).json()
    assert out["summary"]["failed"]["count"] >= 1 and out["summary"]["paid"]["amount_inr"] >= 1000
    row = next(x for x in out["history"] if x["id"] == str(p.id))
    assert row["status"] == "failed" and row["source"] == "auto" and row["worker_id"] == str(w.id)
    assert all(x["status"] == "failed" for x in client.get("/admin/payouts?status=failed", headers=admin).json()["history"])
    assert client.post(f"/admin/payouts/{paid.id}/retry", headers=admin).status_code == 409  # only failed ones
    r = client.post(f"/admin/payouts/{p.id}/retry", headers=admin)
    assert r.status_code == 200 and r.json()["status"] == "processing" and r.json()["ref"] != "pout_old"
    assert client.post(f"/admin/payouts/{p.id}/retry", headers=admin).status_code == 409  # no longer failed
    assert client.post(f"/admin/payouts/{uuid.uuid4()}/retry", headers=admin).status_code == 404
    wh = client.get("/admin/webhooks", headers=admin).json()
    assert wh["total"] >= 2 and {"payment.captured", "refund.processed"} <= {e["event"] for e in wh["events"]}
    assert {x["event"] for x in wh["by_event"]} >= {"payment.captured"} and wh["events"][0]["id"].startswith("evt_")


def test_payments_ledger_has_provider_refs_and_optional_fields(db):
    admin = tok(ADMIN)
    cust, w = mk_user(db, Role.customer, "Ledger Cust"), mk_user(db, Role.worker, "Ledger Worker")
    j, _ = mk_job(db, cust, status=JobStatus.cancelled)
    a = hire(db, j, w, 80000, state=EscrowState.refunded)
    pm = db.scalar(select(Payment).where(Payment.assignment_id == a.id))
    pm.refund_ref, pm.refund_paise = "rfnd_t1", pm.amount_paise
    db.commit()
    rows = client.get("/admin/payments", headers=admin).json()
    r = next(x for x in rows if x["id"] == str(pm.id))
    assert r["refund_ref"] == "rfnd_t1" and r["razorpay_payment_id"].startswith("pay_t_") and r["method"] == "upi"
    assert "urgent_fee_inr" in r and "referral_discount_inr" in r  # None until those columns exist
    assert all(x["escrow_state"] == "refunded" for x in client.get("/admin/payments?state=refunded", headers=admin).json())


def test_support_tickets_and_notification_summary(db):
    admin = tok(ADMIN)
    u = mk_user(db, Role.worker, "Ticket Worker")
    t = SupportTicket(user_id=u.id, channel=SupportChannel.whatsapp, subject="Money not received", transcript="hello")
    db.add(t)
    db.commit()
    from app.domain.notify import notify
    notify(db, u.id, "payout_paid", amount=100, upi="te****")
    notify(db, u.id, "payout_paid", amount=200, upi="te****")
    db.commit()
    s = client.get("/admin/support", headers=admin).json()
    tk = next(x for x in s["tickets"] if x["id"] == str(t.id))
    assert tk["subject"] == "Money not received" and tk["channel"] == "whatsapp" and tk["status"] == "open" and tk["phone"] == u.phone
    kinds = {k["kind"]: k["count"] for k in s["notifications"]["by_kind"]}
    assert kinds["payout_paid"] >= 2 and s["notifications"]["total"] >= 2 and s["notifications"]["recent"]
    assert client.post(f"/admin/support/{t.id}/status", headers=admin, json={"status": "closed"}).json() == {"status": "closed"}
    assert client.post(f"/admin/support/{t.id}/status", headers=admin, json={"status": "nope"}).status_code == 422
    assert client.post(f"/admin/support/{uuid.uuid4()}/status", headers=admin, json={"status": "closed"}).status_code == 404
