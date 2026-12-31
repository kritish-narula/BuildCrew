"""v1.2.3: shorter per-trade re-fix guarantee (admin-editable, frozen on each hire) and SCHEDULED re-fix visits
(domain/refix.py): request -> worker proposes a time -> customer confirms -> journey only near the slot -> normal visit.
Decline / no answer in 24 h / too many proposals / no-show go to support (admin reassigns or closes). Requires the seed."""
import uuid
from datetime import datetime, timedelta, timezone

import pytest
from sqlalchemy import select

from app.db import SessionLocal
from app.domain import refix, trust
from app.domain.flows import today_ist
from app.enums import DisputeStatus, JobStatus
from app.models import Assignment, Dispute, Notification, User, WorkerProfile
from app.security import _hits
from test_trust import ADMIN, IMRAN, MURUGAN, NEHA, PRIYA, SHAMSHAD, SITE, Hire, client, err, photo, tok

D = timedelta


@pytest.fixture(autouse=True)
def _clean():
    _hits.clear()
    with SessionLocal() as db:
        for wp in db.query(WorkerProfile).all():
            wp.strikes, wp.is_suspended = 0, False
        db.commit()
    yield
    with SessionLocal() as db:  # never leave a re-fix escalation open for other suites
        for d in db.query(Dispute).filter(Dispute.kind == "refix", Dispute.status != DisputeStatus.resolved).all():
            d.status = DisputeStatus.resolved
        db.commit()


def day(n: int) -> str:
    return str(today_ist() + D(days=n))


class Refix:
    """A finished, paid plumber hire and its re-fix request."""

    def __init__(self, worker=MURUGAN):
        self.h = Hire(worker=worker)
        self.h.finish()
        r = client.post(f"/customer/jobs/{self.h.jid}/refix", headers=self.h.c,
                        json={"reason": "The tap is leaking again", "photos": [photo(self.h.c, "leak.jpg")]})
        assert r.status_code == 200, r.text
        self.jid, self.asg = r.json()["job_id"], r.json()["assignment_id"]
        assert r.json()["refix_state"] == "requested"
        self.c, self.w = self.h.c, self.h.w

    def cust(self):
        return client.get(f"/customer/jobs/{self.jid}", headers=self.c).json()["assignment"]

    def mine(self, w=None):
        return next(a for a in client.get("/worker/assignments", headers=w or self.w).json() if a["id"] == self.asg)

    def propose(self, d=1, slot="morning", time=None, w=None):
        body = {"day": day(d), "slot": slot, **({"time": time} if time else {})}
        return client.post(f"/worker/assignments/{self.asg}/refix/propose", headers=w or self.w, json=body)

    def confirm(self):
        return client.post(f"/customer/jobs/{self.jid}/refix/confirm", headers=self.c)

    def another(self, **body):
        return client.post(f"/customer/jobs/{self.jid}/refix/another-time", headers=self.c, json=body)

    def asg_row(self, fn=None):
        with SessionLocal() as db:
            a = db.get(Assignment, uuid.UUID(self.asg))
            if fn:
                fn(db, a)
                db.commit()
            return a

    def shift_slot(self, start: datetime):
        def f(db, a):
            length = (a.refix_slot_end - a.refix_slot_start) if a.refix_slot_end and a.refix_slot_start else D(hours=3)
            a.refix_slot_start, a.refix_slot_end = start, start + length
        self.asg_row(f)

    def sweep(self, at: datetime) -> int:
        with SessionLocal() as db:
            n = refix.sweep(db, at)
            db.commit()
            return n


def notifs(user_phone: str, kind: str, job_id: str) -> list[Notification]:
    with SessionLocal() as db:
        uid = db.scalar(select(User.id).where(User.phone == user_phone))
        return list(db.scalars(select(Notification).where(Notification.user_id == uid, Notification.kind == kind,
                                                          Notification.job_id == uuid.UUID(job_id))))


def open_escalation(asg: str) -> Dispute | None:
    with SessionLocal() as db:
        return db.scalar(select(Dispute).where(Dispute.assignment_id == uuid.UUID(asg), Dispute.kind == "refix",
                                               Dispute.status != DisputeStatus.resolved))


# ================================================================== 1. guarantee days
def test_new_default_guarantee_per_trade_and_multi_trade_takes_the_max():
    assert trust.WARRANTY_DEFAULTS == {"plumber": 7, "electrician": 7, "mason": 7, "carpenter": 3, "painter": 3, "helper": 0}
    assert trust.warranty_days(["painter", "plumber"]) == 7 and trust.warranty_days(["carpenter"]) == 3 and trust.warranty_days(["helper"]) == 0
    rows = {t["trade"]: t for t in client.get("/admin/trades", headers=tok(ADMIN)).json()}
    assert {k: v["warranty_days"] for k, v in rows.items()} == trust.WARRANTY_DEFAULTS
    cfg = client.get("/meta/city-config", headers=tok(PRIYA)).json()
    assert cfg["trade_warranty_days"]["plumber"] == 7 and cfg["warranty_max_days"] == 7


def test_admin_edits_guarantee_days_new_hires_get_it_old_hires_keep_theirs():
    old = Hire(worker=SHAMSHAD)  # hired at 7 days
    a = tok(ADMIN)
    assert client.put("/admin/trades/plumber", headers=a, json={"warranty_days": 91}).status_code == 422
    r = client.put("/admin/trades/plumber", headers=a, json={"warranty_days": 10})
    assert r.status_code == 200 and r.json()["warranty_days"] == 10 and r.json()["warranty_default_days"] == 7
    try:
        new = Hire(worker=IMRAN, pay=False)
        bid = next(b for b in new.job()["bids"] if b["id"] == new.bid)
        assert bid["warranty_days"] == 10  # the quote card shows the current guarantee
        client.post(f"/customer/jobs/{new.jid}/pay", headers=new.c, json={"method": "upi"})
        new.finish()
        old.finish()
        assert new.a()["warranty"]["days"] == 10
        assert old.a()["warranty"]["days"] == 7  # frozen at hire: an admin change never moves a guarantee already sold
        with SessionLocal() as db:
            assert db.get(Assignment, uuid.UUID(old.asg)).warranty_days == 7
    finally:
        assert client.put("/admin/trades/plumber", headers=a, json={"warranty_days": 7}).status_code == 200


def test_hires_from_before_the_change_keep_the_30_day_guarantee():
    """0017 freezes every existing hire with the OLD per-trade days; a frozen 30 beats today's 7."""
    h = Hire(worker=MURUGAN)
    h.finish()
    h.sql(lambda db, a: setattr(a, "warranty_days", 30))
    w = h.a()["warranty"]
    assert w["days"] == 30 and w["active"]
    with SessionLocal() as db:  # 20 days later: still inside the old guarantee
        a = db.get(Assignment, uuid.UUID(h.asg))
        a.completed_at = datetime.now(timezone.utc) - D(days=20)
        db.commit()
    assert h.a()["warranty"]["can_request"] is True
    # an unfrozen row (NULL) falls back to the live value
    h.sql(lambda db, a: setattr(a, "warranty_days", None))
    assert h.a()["warranty"]["days"] == 7 and h.a()["warranty"]["active"] is False


# ================================================================== 2. the happy path
def test_request_propose_confirm_then_journey_only_near_the_slot_and_the_normal_visit():
    rf = Refix()
    # nothing moves on the request alone: no tracking, no start, the worker is asked to choose a time
    cv = rf.cust()
    assert cv["refix"]["state"] == "requested" and cv["refix"]["phase"] == "waiting_worker" and cv["tracking"] is None
    assert cv["refix"]["respond_by"] and cv["refix"]["window_until"] == day(3) and cv["refix"]["can_cancel"] is True
    assert cv["can_report_no_show"] is False and cv["no_show_after"] is None
    wv = rf.mine()
    assert wv["refix"]["state"] == "requested" and wv["refix"]["reason"] == "The tap is leaking again" and wv["refix"]["can_cancel"] is False
    assert notifs(MURUGAN, "refix_requested", rf.jid)
    assert err(client.post(f"/worker/assignments/{rf.asg}/journey", headers=rf.w, json={})) == "err.refix_not_scheduled"
    assert err(client.post(f"/worker/assignments/{rf.asg}/start", headers=rf.w, json={"code": "0000"})) == "err.refix_not_scheduled"
    assert err(client.post("/worker/attendance", headers=rf.w, json={"assignment_id": rf.asg, "kind": "in", "lat": SITE[0], "lng": SITE[1]})) == "err.refix_not_scheduled"
    # the window: today .. request + 3 days, never in the past
    assert err(rf.propose(4)) == "err.refix_outside_window"
    assert err(rf.propose(-1)) == "err.refix_time_past"
    assert err(rf.propose(1, "exact", "05:00")) == "err.validation"
    assert err(rf.propose(1, "exact")) == "err.validation"
    assert err(rf.confirm()) == "err.refix_bad_state"  # nothing proposed yet
    # only the assigned worker may answer
    other = tok(SHAMSHAD)
    assert client.post(f"/worker/assignments/{rf.asg}/refix/propose", headers=other, json={"day": day(1), "slot": "morning"}).status_code == 404
    r = rf.propose(1, "morning")
    assert r.status_code == 200, r.text
    cv = rf.cust()
    assert cv["refix"]["state"] == "proposed" and cv["refix"]["phase"] == "waiting_customer" and cv["refix"]["slot"] == "morning"
    start = datetime.fromisoformat(cv["refix"]["slot_start"])
    assert start.astimezone(refix.IST).hour == 8 and str(start.astimezone(refix.IST).date()) == day(1)
    assert notifs(PRIYA, "refix_time_proposed", rf.jid)
    assert err(rf.propose(2)) == "err.refix_bad_state"  # one proposal at a time
    # only the owner may confirm
    assert client.post(f"/customer/jobs/{rf.jid}/refix/confirm", headers=tok(NEHA)).status_code == 404
    assert rf.confirm().status_code == 200
    cv = rf.cust()
    assert cv["refix"]["state"] == "scheduled" and cv["refix"]["phase"] == "scheduled" and cv["refix"]["start_from"]
    assert notifs(MURUGAN, "refix_confirmed", rf.jid)
    job = client.get(f"/customer/jobs/{rf.jid}", headers=rf.c).json()
    assert job["time_slot"] == "morning" and job["start_date"] == day(1)  # the card shows the agreed time
    # tomorrow 8 AM: the journey opens at 6 AM, not now
    r = client.post(f"/worker/assignments/{rf.asg}/journey", headers=rf.w, json={})
    assert r.status_code == 409 and err(r) == "err.refix_too_early"
    assert rf.mine()["refix"]["can_start"] is False
    # 1 h 30 before the slot: allowed
    rf.shift_slot(datetime.now(timezone.utc) + D(minutes=90))
    assert rf.mine()["refix"]["can_start"] is True
    assert client.post(f"/worker/assignments/{rf.asg}/journey", headers=rf.w, json={"lat": SITE[0] + 0.01, "lng": SITE[1]}).status_code == 200
    cv = rf.cust()
    assert cv["tracking"] is not None and cv["refix"]["phase"] == "on_the_way" and cv["refix"]["can_cancel"] is False
    assert err(client.post(f"/customer/jobs/{rf.jid}/cancel", headers=rf.c)) == "err.refix_cancel_late"
    # the rest is the normal free visit: start code, proof, confirm (no payment, no rating)
    code = cv["start_code"]["code"]
    assert client.post(f"/worker/assignments/{rf.asg}/start", headers=rf.w, json={"code": code}).status_code == 200
    assert client.post(f"/worker/assignments/{rf.asg}/done", headers=rf.w, json={"photos": [photo(rf.w)]}).status_code == 200
    assert client.post(f"/customer/jobs/{rf.jid}/complete", headers=rf.c).status_code == 200
    cv = rf.cust()
    assert cv["refix"]["phase"] == "done" and cv["payment"] is None and cv["price_inr"] == 0


def test_a_running_slot_today_starts_at_the_next_half_hour_and_past_slots_are_refused():
    at = datetime(2027, 1, 5, 14, 10, tzinfo=refix.IST)
    d = at.date()
    s, e = refix.parse_slot(d, "afternoon", None, at)
    assert s.astimezone(refix.IST).strftime("%H:%M") == "14:30" and e.astimezone(refix.IST).strftime("%H:%M") == "15:00"
    with pytest.raises(Exception) as ex:
        refix.parse_slot(d, "morning", None, at)
    assert ex.value.key == "err.refix_time_past"
    s, e = refix.parse_slot(d, "exact", "17:30", at)
    assert (e - s) == D(hours=1)
    with pytest.raises(Exception):
        refix.parse_slot(d, "exact", "13:00", at)
    with pytest.raises(Exception):
        refix.parse_slot(d, "exact", "21:30", at)


# ================================================================== 3. counter-proposals, reschedule, cancel
def test_ask_for_another_time_up_to_three_proposals_then_support():
    rf = Refix(worker=SHAMSHAD)
    assert rf.propose(1).status_code == 200
    r = rf.another(day=day(2), slot="evening")
    assert r.status_code == 200 and r.json()["refix_state"] == "requested"
    wv = rf.mine()
    assert wv["refix"]["pref"] == {"date": day(2), "slot": "evening"} and wv["refix"]["rounds"] == 1
    assert notifs(SHAMSHAD, "refix_another_time", rf.jid)
    assert err(rf.another(day=day(9))) == "err.refix_bad_state"  # nothing proposed right now
    assert rf.propose(2, "evening").status_code == 200
    assert rf.another().json()["refix_state"] == "requested"
    assert rf.propose(3, "afternoon").status_code == 200
    assert rf.cust()["refix"]["rounds"] == 3
    r = rf.another()
    assert r.json()["refix_state"] == "escalated"
    d = open_escalation(rf.asg)
    assert d and "too_many_rounds" in d.reason
    assert rf.cust()["refix"]["phase"] == "support" and notifs(PRIYA, "refix_escalated", rf.jid)
    assert err(rf.propose(3)) == "err.refix_bad_state"


def test_worker_may_reschedule_once_before_the_slot_and_customer_confirms_again():
    rf = Refix(worker=IMRAN)
    rf.propose(1)
    rf.confirm()
    assert rf.mine()["refix"]["can_reschedule"] is True
    r = client.post(f"/worker/assignments/{rf.asg}/refix/reschedule", headers=rf.w, json={"day": day(2), "slot": "afternoon"})
    assert r.status_code == 200 and r.json()["refix_state"] == "proposed"
    assert rf.cust()["refix"]["reschedules_left"] == 0
    rf.confirm()
    wv = rf.mine()["refix"]
    assert wv["state"] == "scheduled" and wv["slot"] == "afternoon" and wv["can_reschedule"] is False
    r = client.post(f"/worker/assignments/{rf.asg}/refix/reschedule", headers=rf.w, json={"day": day(3), "slot": "morning"})
    assert err(r) == "err.refix_reschedule_used"


def test_customer_cancels_before_the_worker_sets_off_and_the_slot_is_free_again():
    rf = Refix(worker=MURUGAN)
    rf.propose(1)
    rf.confirm()
    r = client.post(f"/customer/jobs/{rf.jid}/cancel", headers=rf.c)
    assert r.status_code == 200 and r.json()["status"] == "cancelled"
    assert notifs(MURUGAN, "refix_cancelled", rf.jid)
    with SessionLocal() as db:
        assert db.get(Assignment, uuid.UUID(rf.asg)).refix_state == "cancelled"
    w = rf.h.a()["warranty"]
    assert w["refixes_used"] == 0 and w["can_request"] is True and w["open_job_id"] is None
    assert not any(a["id"] == rf.asg for a in client.get("/worker/assignments", headers=rf.w).json())


def test_change_worker_is_not_offered_on_a_refix():
    rf = Refix(worker=SHAMSHAD)
    assert err(client.post(f"/customer/jobs/{rf.jid}/reopen", headers=rf.c)) == "err.refix_bad_state"


# ================================================================== 4. support escalations
def test_cant_do_it_goes_to_support_counts_on_record_and_admin_reassigns():
    rf = Refix(worker=MURUGAN)
    before = client.get("/worker/profile", headers=rf.w).json()
    assert client.post(f"/worker/assignments/{rf.asg}/refix/decline", headers=rf.w, json={"reason": "sleepy"}).status_code == 422
    r = client.post(f"/worker/assignments/{rf.asg}/refix/decline", headers=rf.w, json={"reason": "unwell", "note": "fever"})
    assert r.status_code == 200 and r.json()["refix_state"] == "worker_declined"
    with SessionLocal() as db:
        wp = db.scalar(select(WorkerProfile).join(User).where(User.phone == MURUGAN))
        assert wp.refix_declines >= 1
    cv = rf.cust()
    assert cv["refix"]["phase"] == "support" and cv["refix"]["decline_reason"] == "unwell"
    assert notifs(PRIYA, "refix_escalated", rf.jid)
    a = tok(ADMIN)
    row = next(x for x in client.get("/admin/disputes?status=open", headers=a).json() if x["job_id"] == rf.jid)
    assert row["dispute_kind"] == "refix" and row["refix"]["escalation"] == "declined" and row["refix"]["problem"] == "The tap is leaking again"
    ev = client.get(f"/admin/disputes/{row['id']}", headers=a).json()
    assert ev["refix"]["decline_reason"] == "unwell"
    cands = client.get(f"/admin/disputes/{row['id']}/refix-candidates", headers=a).json()
    assert cands and all(c["name"] != "Murugan S" for c in cands)
    imran = next(c for c in cands if c["name"] == "Imran Shaikh")
    # a worker of another trade cannot take it
    mason = client.get("/admin/workers?trade=mason", headers=a).json()[0]
    assert client.post(f"/admin/disputes/{row['id']}/refix-reassign", headers=a, json={"worker_id": mason["id"]}).status_code == 403
    r = client.post(f"/admin/disputes/{row['id']}/refix-reassign", headers=a, json={"worker_id": imran["id"], "note": "nearby"})
    assert r.status_code == 200 and r.json()["status"] == "resolved" and r.json()["job_id"] == rf.jid
    new_asg = r.json()["assignment_id"]
    cv = rf.cust()
    assert cv["id"] == new_asg and cv["worker"]["name"] == "Imran Shaikh" and cv["refix"]["state"] == "requested"
    assert notifs(PRIYA, "refix_reassigned", rf.jid) and notifs(IMRAN, "refix_requested", rf.jid)
    # the new worker chooses a time; the old one no longer sees it
    assert not any(x["id"] == rf.asg for x in client.get("/worker/assignments", headers=rf.w).json())
    assert client.post(f"/worker/assignments/{new_asg}/refix/propose", headers=tok(IMRAN), json={"day": day(1), "slot": "evening"}).status_code == 200
    assert rf.h.a()["warranty"]["refixes_used"] == 1  # still one re-fix against the limit
    assert client.get("/worker/profile", headers=rf.w).json()["warranty_record"]["refixes"] == before["warranty_record"]["refixes"]


def test_no_answer_reminds_at_12_hours_and_escalates_at_24_hours():
    rf = Refix(worker=SHAMSHAD)
    req = datetime.fromisoformat(rf.cust()["refix"]["requested_at"])
    assert rf.sweep(req + D(hours=11)) == 0
    assert rf.sweep(req + D(hours=12, minutes=1)) >= 1
    assert notifs(SHAMSHAD, "refix_reminder", rf.jid)
    assert rf.sweep(req + D(hours=13)) == 0  # one reminder only
    assert open_escalation(rf.asg) is None
    assert rf.sweep(req + D(hours=24, minutes=1)) >= 1
    d = open_escalation(rf.asg)
    assert d and "no_response" in d.reason
    cv = rf.cust()
    assert cv["refix"]["state"] == "escalated" and cv["refix"]["phase"] == "support"
    assert notifs(PRIYA, "refix_escalated", rf.jid)
    # support closes it with a refund note
    a = tok(ADMIN)
    assert client.post(f"/admin/disputes/{d.id}/refix-close", headers=a, json={"note": "x"}).status_code == 422
    r = client.post(f"/admin/disputes/{d.id}/refix-close", headers=a, json={"note": "Fixed by phone guidance", "refund_note": "Rs 100 goodwill"})
    assert r.status_code == 200 and "Rs 100 goodwill" in r.json()["resolution"]
    job = client.get(f"/customer/jobs/{rf.jid}", headers=rf.c).json()
    assert job["status"] == "cancelled"


def test_a_proposal_the_customer_never_confirms_lapses_back_to_the_worker():
    rf = Refix(worker=IMRAN)
    rf.propose(1)
    start = datetime.fromisoformat(rf.cust()["refix"]["slot_start"])
    assert rf.sweep(start - D(minutes=1)) == 0
    assert rf.sweep(start + D(minutes=1)) >= 1
    wv = rf.mine()["refix"]
    assert wv["state"] == "requested" and wv["slot_start"] is None and wv["respond_by"]


def test_scheduled_but_never_came_report_not_arrived_strike_and_support():
    rf = Refix(worker=MURUGAN)
    rf.propose(1)
    rf.confirm()
    assert rf.cust()["can_report_no_show"] is False
    assert err(client.post(f"/customer/jobs/{rf.jid}/no-show", headers=rf.c)) == "err.no_show_too_early"
    # "re-fix today" reminder ~3 h before the slot, for both
    rf.shift_slot(datetime.now(timezone.utc) + D(hours=2))
    client.get(f"/customer/jobs/{rf.jid}", headers=rf.c)
    assert notifs(MURUGAN, "refix_today", rf.jid) and notifs(PRIYA, "refix_today", rf.jid)
    # the slot ended 61 min ago and he never set off
    rf.asg_row(lambda db, a: (setattr(a, "refix_slot_start", datetime.now(timezone.utc) - D(hours=4)),
                              setattr(a, "refix_slot_end", datetime.now(timezone.utc) - D(minutes=61))))
    cv = rf.cust()
    assert cv["can_report_no_show"] is True
    r = client.post(f"/customer/jobs/{rf.jid}/no-show", headers=rf.c)
    assert r.status_code == 200 and r.json()["refix_state"] == "escalated"
    with SessionLocal() as db:
        assert db.scalar(select(WorkerProfile).join(User).where(User.phone == MURUGAN)).strikes == 1
    d = open_escalation(rf.asg)
    assert d and "no_show" in d.reason


# ================================================================== 5. limits
def test_limits_one_open_owner_only_and_warranty_counted_at_request_time():
    h = Hire(worker=SHAMSHAD)
    h.finish()
    body = {"reason": "Leaking again under the sink", "photos": [photo(h.c)]}
    assert client.post(f"/customer/jobs/{h.jid}/refix", headers=tok(NEHA), json=body).status_code == 404
    # the guarantee ends in 1 hour: the request is in time, the visit may be after the end (inside the 3-day window)
    h.sql(lambda db, a: setattr(a, "completed_at", datetime.now(timezone.utc) - D(days=7) + D(hours=1)))
    r = client.post(f"/customer/jobs/{h.jid}/refix", headers=h.c, json=body)
    assert r.status_code == 200, r.text
    asg, rjid = r.json()["assignment_id"], r.json()["job_id"]
    assert err(client.post(f"/customer/jobs/{h.jid}/refix", headers=h.c, json=body)) == "err.refix_open"  # even while only requested
    assert client.post(f"/worker/assignments/{asg}/refix/propose", headers=h.w, json={"day": day(3), "slot": "morning"}).status_code == 200
    assert client.post(f"/customer/jobs/{rjid}/refix/confirm", headers=h.c).status_code == 200
    # a second request after the guarantee ended is refused
    with SessionLocal() as db:
        a = db.get(Assignment, uuid.UUID(asg))
        a.refix_state = "cancelled"
        a.released_at = datetime.now(timezone.utc)
        a.job.status = JobStatus.cancelled
        db.commit()
    h.sql(lambda db, a: setattr(a, "completed_at", datetime.now(timezone.utc) - D(days=8)))
    assert err(client.post(f"/customer/jobs/{h.jid}/refix", headers=h.c, json=body)) == "err.warranty_expired"


def test_worker_backing_out_of_a_refix_is_a_decline_not_a_cancel():
    rf = Refix(worker=IMRAN)
    r = client.post(f"/worker/assignments/{rf.asg}/withdraw", headers=rf.w)
    assert r.status_code == 200 and r.json()["refix_state"] == "worker_declined"
    assert open_escalation(rf.asg) is not None
    assert client.get(f"/customer/jobs/{rf.jid}", headers=rf.c).json()["status"] == "assigned"
