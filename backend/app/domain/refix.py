"""Scheduled warranty re-fix visits.

A re-fix is never instant: the worker may be busy, unwell or far away. The flow (mirrored in
`mobile/lib/core/demo_api.dart`, tests in tests/test_refix.py):

  requested ──worker "Choose a time"──▶ proposed ──customer "Confirm"──▶ scheduled ──(2 h before the slot)──▶ normal
      │   ▲                                 │                               │            journey / start code / done
      │   └──customer "Ask for another time"┘ (max 3 proposals)             └─worker "Reschedule" (once) ─▶ proposed
      ├──worker "Can't do it" ──▶ worker_declined  ─┐
      ├──no answer in 24 h (reminder at 12 h) ──────┼─▶ support escalation (a Dispute of kind "refix"): admin reassigns
      ├──4th "another time" / window over ──────────┤   to another worker of the trade, or closes it with a note
      └──not started by the slot end + 60 min: customer "Report not arrived" (worker strike) ─┘
  any open state ──customer "Cancel" (before the worker sets off)──▶ cancelled

Rules: a visit may be scheduled from now until `refix_schedule_days` (3) IST dates after the request, never in the past
(a slot is open until it ends; an exact time 06:00-21:00 at least "now"). The warranty is checked at REQUEST time only:
the visit itself may fall after the guarantee end, inside that window.
"""
from __future__ import annotations

import uuid
from datetime import date, datetime, time, timedelta, timezone

from sqlalchemy import select
from sqlalchemy.orm import Session

from .. import services
from ..audit import audit
from ..config import get_settings
from ..enums import BidStatus, DisputeStatus, EscrowState, JobStatus, Role
from ..errors import AppError
from ..models import Assignment, Bid, Dispute, User, WorkerProfile
from .notify import notify
from .state import transition

IST = timezone(timedelta(hours=5, minutes=30))
SLOT_HOURS = {"morning": (8, 11), "afternoon": (12, 15), "evening": (16, 19)}  # local (IST) start, end - same as job posting
EXACT_FIRST_HOUR, EXACT_LAST_HOUR, EXACT_LENGTH = 6, 21, timedelta(hours=1)
DECLINE_REASONS = ("busy", "unwell", "too_far", "other")
OPEN_STATES = ("requested", "proposed", "scheduled", "worker_declined", "escalated")
WAITING_STATES = ("requested", "proposed", "scheduled")  # the ones the sweep moves along
DAY_REMINDER_BEFORE = timedelta(hours=3)


def now() -> datetime:
    return datetime.now(timezone.utc)


def today_ist(at: datetime | None = None) -> date:
    return (at or now()).astimezone(IST).date()


def _settings():
    return get_settings()


# ------------------------------------------------------------------ helpers
def _is_refix(a: Assignment) -> bool:
    return a.kind == "refix"


def _name(db: Session, uid) -> str:
    u = db.get(User, uid)
    return (u.name or "BuildCrew") if u else "BuildCrew"


def _first(db: Session, uid) -> str:
    return _name(db, uid).split(" ")[0]


def _event(db: Session, a: Assignment, kind: str, role: str, note: str | None = None, reasons=None) -> None:
    from . import flows
    flows.add_event(db, a, kind, role, note=note, reasons=reasons)


def _publish(a: Assignment, what: str) -> None:
    services.realtime().publish(f"job:{a.job_id}", "refix", {"job_id": str(a.job_id), "state": a.refix_state, "what": what})


def slot_text(a: Assignment) -> str:
    """Notification text for the proposed / scheduled time, e.g. "Fri 2 Jan, morning 8-11" / "Fri 2 Jan, 2:30 PM"."""
    if not a.refix_slot_start:
        return ""
    s = a.refix_slot_start.astimezone(IST)
    day = s.strftime("%a %-d %b")
    if a.refix_slot in SLOT_HOURS:
        h0, h1 = SLOT_HOURS[a.refix_slot]
        return f"{day}, {a.refix_slot} {h0 if h0 <= 12 else h0 - 12}-{h1 if h1 <= 12 else h1 - 12}"
    return f"{day}, {s.strftime('%-I:%M %p')}"


def init_request(db: Session, r: Assignment, at: datetime | None = None) -> None:
    """A new re-fix visit waits for the worker to choose a time."""
    at = at or now()
    s = _settings()
    r.refix_state = "requested"
    r.refix_requested_at = at
    r.refix_respond_by = at + timedelta(hours=s.refix_response_hours)
    r.refix_reminded_at = None
    r.refix_window_until = today_ist(at) + timedelta(days=s.refix_schedule_days)
    r.refix_slot = r.refix_slot_start = r.refix_slot_end = None
    r.refix_rounds = r.refix_reschedules = 0
    r.refix_pref = r.refix_decline_reason = r.refix_escalation = None
    r.refix_day_reminded = False


def _require_refix(a: Assignment) -> None:
    if not _is_refix(a):
        raise AppError("err.validation", 422)
    if a.released_at is not None:
        raise AppError("err.hire_cancelled", 409)


def _require_worker(a: Assignment, worker: User) -> None:
    if a.worker_id != worker.id:
        raise AppError("err.forbidden", 403)


def _require_owner(a: Assignment, customer: User) -> None:
    if a.job.customer_id != customer.id:
        raise AppError("err.not_your_job", 403)


def _require_state(a: Assignment, *states: str) -> None:
    if a.refix_state not in states:
        raise AppError("err.refix_bad_state", 409)


def parse_slot(day: date, slot: str, hhmm: str | None, at: datetime) -> tuple[datetime, datetime]:
    """(start, end) in UTC. A slot is open until it ends (picked "Afternoon 12-3" at 2:10 PM starts 2:30 PM);
    an exact time (06:00-21:00, on the half hour) must not be in the past and lasts an hour."""
    if slot in SLOT_HOURS:
        h0, h1 = SLOT_HOURS[slot]
        start = datetime.combine(day, time(h0), tzinfo=IST)
        end = datetime.combine(day, time(h1), tzinfo=IST)
        if end <= at:
            raise AppError("err.refix_time_past", 422)
        if start < at:  # a running slot today: from the next half hour
            local = at.astimezone(IST)
            nxt = local.replace(minute=0, second=0, microsecond=0) + timedelta(minutes=30 if local.minute < 30 else 60)
            start = nxt if nxt < end else at
        return start.astimezone(timezone.utc), end.astimezone(timezone.utc)
    if slot != "exact" or not hhmm:
        raise AppError("err.validation", 422)
    try:
        hh, mm = (int(x) for x in hhmm.split(":"))
        t = time(hh, mm)
    except (ValueError, TypeError):
        raise AppError("err.validation", 422)
    if not (EXACT_FIRST_HOUR <= hh <= EXACT_LAST_HOUR) or (hh == EXACT_LAST_HOUR and mm > 0) or mm % 30:
        raise AppError("err.validation", 422)
    start = datetime.combine(day, t, tzinfo=IST)
    if start < at - timedelta(minutes=2):
        raise AppError("err.refix_time_past", 422)
    return start.astimezone(timezone.utc), (start + EXACT_LENGTH).astimezone(timezone.utc)


def _check_window(a: Assignment, day: date, at: datetime) -> None:
    if day < today_ist(at):
        raise AppError("err.refix_time_past", 422)
    if a.refix_window_until and day > a.refix_window_until:
        raise AppError("err.refix_outside_window", 422, date=a.refix_window_until.isoformat())


def _set_slot(db: Session, a: Assignment, day: date, slot: str, hhmm: str | None, at: datetime) -> None:
    _check_window(a, day, at)
    start, end = parse_slot(day, slot, hhmm, at)
    a.refix_slot, a.refix_slot_start, a.refix_slot_end = slot, start, end


def _sync_job_schedule(a: Assignment) -> None:
    """The re-fix job card shows the agreed time like any scheduled job."""
    job = a.job
    if a.refix_state == "scheduled" and a.refix_slot_start:
        job.start_date = a.refix_slot_start.astimezone(IST).date()
        job.scheduled_for = a.refix_slot_start
        job.time_slot = a.refix_slot


# ------------------------------------------------------------------ escalation (support)
def escalate(db: Session, a: Assignment, why: str, *, raised_by=None, note: str | None = None, at: datetime | None = None) -> Dispute:
    """Hand the re-fix to support: a Dispute of kind "refix" (shown in admin Disputes with reassign / close actions).
    The job is NOT frozen as disputed: it stays assigned so admin can reassign it. Idempotent per open escalation."""
    at = at or now()
    a.refix_escalation = why
    if a.refix_state != "worker_declined":
        a.refix_state = "escalated"
    a.refix_respond_by = None
    d = db.scalar(select(Dispute).where(Dispute.assignment_id == a.id, Dispute.kind == "refix",
                                        Dispute.status != DisputeStatus.resolved))
    if d is None:
        reason = f"Re-fix escalation ({why})" + (f": {note}" if note else "") + (f" - problem: {a.refix_reason}" if a.refix_reason else "")
        d = Dispute(assignment_id=a.id, raised_by=raised_by or a.job.customer_id, reason=reason[:2000], kind="refix",
                    evidence_refs=[p.photo_url for wi in a.job.work_items for p in wi.photos])
        db.add(d)
        db.flush()
    _event(db, a, "refix_escalated", "system", reasons=[why], note=note)
    audit(db, actor_id=raised_by, action="refix.escalated", entity="assignment", entity_id=a.id, why=why)
    notify(db, a.job.customer_id, "refix_escalated", job_id=a.job_id, assignment_id=a.id, name=_first(db, a.worker_id))
    _publish(a, "escalated")
    return d


# ------------------------------------------------------------------ worker actions
def propose(db: Session, worker: User, a: Assignment, day: date, slot: str, hhmm: str | None = None) -> None:
    """"Choose a time": the worker proposes a day + slot (or an exact time) inside the window."""
    _require_refix(a)
    _require_worker(a, worker)
    _require_state(a, "requested")
    at = now()
    if a.refix_rounds >= _settings().refix_max_rounds:
        raise AppError("err.refix_bad_state", 409)
    _set_slot(db, a, day, slot, hhmm, at)
    a.refix_rounds += 1
    a.refix_state = "proposed"
    a.refix_respond_by = None
    _event(db, a, "refix_proposed", "worker", note=slot_text(a))
    audit(db, actor_id=worker.id, action="refix.proposed", entity="assignment", entity_id=a.id, slot=a.refix_slot,
          start=a.refix_slot_start.isoformat())
    notify(db, a.job.customer_id, "refix_time_proposed", job_id=a.job_id, assignment_id=a.id, other_user_id=worker.id,
           name=_first(db, worker.id), when=slot_text(a))
    _publish(a, "proposed")


def reschedule(db: Session, worker: User, a: Assignment, day: date, slot: str, hhmm: str | None = None) -> None:
    """Once, before the agreed slot starts and before setting off: propose a new time (the customer confirms again)."""
    _require_refix(a)
    _require_worker(a, worker)
    _require_state(a, "scheduled")
    at = now()
    if a.journey_started_at or a.started_at:
        raise AppError("err.job_started", 409)
    if a.refix_reschedules >= _settings().refix_max_reschedules:
        raise AppError("err.refix_reschedule_used", 409)
    if a.refix_slot_start and at >= a.refix_slot_start:
        raise AppError("err.refix_reschedule_late", 409)
    _set_slot(db, a, day, slot, hhmm, at)
    a.refix_reschedules += 1
    a.refix_state = "proposed"
    a.refix_day_reminded = False
    _event(db, a, "refix_rescheduled", "worker", note=slot_text(a))
    audit(db, actor_id=worker.id, action="refix.rescheduled", entity="assignment", entity_id=a.id, start=a.refix_slot_start.isoformat())
    notify(db, a.job.customer_id, "refix_time_proposed", job_id=a.job_id, assignment_id=a.id, other_user_id=worker.id,
           name=_first(db, worker.id), when=slot_text(a))
    _publish(a, "rescheduled")


def decline(db: Session, worker: User, a: Assignment, reason: str, note: str | None = None) -> Dispute:
    """"Can't do it": busy / unwell / too far / other (also after a time was agreed, as long as he has not set off).
    Counts on his record; support takes over."""
    _require_refix(a)
    _require_worker(a, worker)
    _require_state(a, "requested", "proposed", "scheduled")
    if a.journey_started_at or a.started_at:
        raise AppError("err.job_started", 409)
    if reason not in DECLINE_REASONS:
        raise AppError("err.validation", 422)
    note = (note or "").strip()[:300] or None
    a.refix_state = "worker_declined"
    a.refix_decline_reason = reason
    a.refix_slot = a.refix_slot_start = a.refix_slot_end = None
    wp = db.get(WorkerProfile, a.worker_id)
    wp.refix_declines = (wp.refix_declines or 0) + 1
    _event(db, a, "refix_declined", "worker", reasons=[reason], note=note)
    audit(db, actor_id=worker.id, action="refix.declined", entity="assignment", entity_id=a.id, reason=reason)
    return escalate(db, a, "declined", raised_by=worker.id, note=f"{reason}" + (f" - {note}" if note else ""))


# ------------------------------------------------------------------ customer actions
def confirm(db: Session, customer: User, a: Assignment) -> None:
    _require_refix(a)
    _require_owner(a, customer)
    _require_state(a, "proposed")
    at = now()
    if a.refix_slot_end and a.refix_slot_end <= at:
        raise AppError("err.refix_time_past", 422)
    a.refix_state = "scheduled"
    a.refix_day_reminded = False
    a.refix_pref = None
    _sync_job_schedule(a)
    _event(db, a, "refix_scheduled", "customer", note=slot_text(a))
    audit(db, actor_id=customer.id, action="refix.confirmed", entity="assignment", entity_id=a.id, start=a.refix_slot_start.isoformat())
    notify(db, a.worker_id, "refix_confirmed", job_id=a.job_id, assignment_id=a.id, other_user_id=customer.id,
           name=_first(db, customer.id), when=slot_text(a))
    _publish(a, "scheduled")


def ask_another_time(db: Session, customer: User, a: Assignment, pref_day: date | None = None, pref_slot: str | None = None) -> str:
    """"Ask for another time" (optionally with a preferred day / slot). After the 3rd proposal support takes over."""
    _require_refix(a)
    _require_owner(a, customer)
    _require_state(a, "proposed")
    if pref_slot is not None and pref_slot not in SLOT_HOURS:
        raise AppError("err.validation", 422)
    at = now()
    if pref_day is not None:
        _check_window(a, pref_day, at)
    a.refix_pref = f"{pref_day.isoformat() if pref_day else ''}|{pref_slot or ''}" if (pref_day or pref_slot) else None
    _event(db, a, "refix_another_time", "customer", note=a.refix_pref)
    if a.refix_rounds >= _settings().refix_max_rounds:
        escalate(db, a, "too_many_rounds", raised_by=customer.id, at=at)
        return a.refix_state
    a.refix_state = "requested"
    a.refix_slot = a.refix_slot_start = a.refix_slot_end = None
    a.refix_respond_by = at + timedelta(hours=_settings().refix_response_hours)
    a.refix_reminded_at = None
    audit(db, actor_id=customer.id, action="refix.another_time", entity="assignment", entity_id=a.id, pref=a.refix_pref)
    notify(db, a.worker_id, "refix_another_time", job_id=a.job_id, assignment_id=a.id, other_user_id=customer.id,
           name=_first(db, customer.id))
    _publish(a, "another_time")
    return a.refix_state


def cancel(db: Session, customer: User, a: Assignment) -> dict:
    """Customer cancels the visit (no longer needed) - any time before the worker sets off. Frees the re-fix slot."""
    from . import flows
    _require_refix(a)
    _require_owner(a, customer)
    if a.refix_state == "cancelled":
        return {"status": a.job.status.value, "refunded_inr": 0}
    if a.journey_started_at or a.started_at or a.worker_done_at:
        raise AppError("err.refix_cancel_late", 409)
    a.refix_state = "cancelled"
    for d in db.scalars(select(Dispute).where(Dispute.assignment_id == a.id, Dispute.kind == "refix",
                                              Dispute.status != DisputeStatus.resolved)):
        d.status, d.resolution, d.resolved_at = DisputeStatus.resolved, "cancelled by the customer", now()
    out = flows.release_hire(db, customer, a, reason="cancelled", reopen=False)
    notify(db, a.worker_id, "refix_cancelled", job_id=a.job_id, assignment_id=a.id, other_user_id=customer.id,
           name=_first(db, customer.id))
    _publish(a, "cancelled")
    return out


def report_no_show(db: Session, customer: User, a: Assignment) -> dict:
    """Not started by the slot end + 60 min: a strike for the worker and support arranges the visit."""
    _require_refix(a)
    _require_owner(a, customer)
    wp = db.get(WorkerProfile, a.worker_id)
    wp.strikes += 1
    if wp.strikes >= 3:
        wp.is_suspended = True
        audit(db, actor_id=customer.id, action="worker.auto_suspended", entity="user", entity_id=a.worker_id)
    _event(db, a, "refix_no_show", "customer")
    escalate(db, a, "no_show", raised_by=customer.id)
    return {"status": a.job.status.value, "refunded_inr": 0, "refix_state": a.refix_state}


# ------------------------------------------------------------------ gates used by the normal visit flow
def start_from(a: Assignment) -> datetime | None:
    if a.refix_state != "scheduled" or not a.refix_slot_start:
        return None
    return a.refix_slot_start - timedelta(hours=_settings().refix_start_early_hours)


def ensure_can_go(a: Assignment, at: datetime | None = None) -> None:
    """Journey / check-in / start on a re-fix: only once a time is agreed, from 2 h before the slot starts."""
    if not _is_refix(a) or a.started_at or a.journey_started_at:
        return
    if a.refix_state != "scheduled":
        raise AppError("err.refix_not_scheduled", 409)
    frm = start_from(a)
    if frm and (at or now()) < frm:
        raise AppError("err.refix_too_early", 409, time=a.refix_slot_start.astimezone(IST).strftime("%-I:%M %p"),
                       date=a.refix_slot_start.astimezone(IST).date().isoformat())


def no_show_after(a: Assignment) -> datetime | None:
    """A scheduled re-fix the worker never set off for: reportable after the slot end + 60 min."""
    if a.refix_state != "scheduled" or a.journey_started_at or a.started_at or a.worker_done_at or not a.refix_slot_end:
        return None
    return a.refix_slot_end + timedelta(minutes=_settings().refix_noshow_grace_min)


# ------------------------------------------------------------------ time-based rules (lazy + sweep)
def tick(db: Session, a: Assignment, at: datetime | None = None) -> bool:
    """12 h reminder / 24 h escalation for an unanswered request; a proposal the customer never confirmed lapses at
    the slot start (the worker proposes again); the window ending escalates; "re-fix today" reminders."""
    if not _is_refix(a) or a.released_at is not None or a.refix_state not in WAITING_STATES:
        return False
    at = at or now()
    s = _settings()
    if a.refix_state == "requested":
        if a.refix_respond_by and at >= a.refix_respond_by:
            wp = db.get(WorkerProfile, a.worker_id)
            wp.refix_declines = (wp.refix_declines or 0) + 1  # silence counts like a "can't do it"
            escalate(db, a, "no_response", at=at)
            return True
        if a.refix_respond_by and not a.refix_reminded_at and \
                at >= a.refix_respond_by - timedelta(hours=s.refix_response_hours - s.refix_reminder_hours):
            a.refix_reminded_at = at
            left = max(1, int((a.refix_respond_by - at).total_seconds() // 3600))
            notify(db, a.worker_id, "refix_reminder", job_id=a.job_id, assignment_id=a.id, other_user_id=a.job.customer_id,
                   name=_first(db, a.job.customer_id), hours=left)
            return True
        if a.refix_window_until and today_ist(at) > a.refix_window_until:
            escalate(db, a, "window_passed", at=at)
            return True
        return False
    if a.refix_state == "proposed":
        if a.refix_slot_start and at >= a.refix_slot_start:  # the customer never confirmed in time
            if a.refix_rounds >= s.refix_max_rounds or (a.refix_window_until and today_ist(at) > a.refix_window_until):
                escalate(db, a, "too_many_rounds" if a.refix_rounds >= s.refix_max_rounds else "window_passed", at=at)
                return True
            a.refix_state = "requested"
            a.refix_slot = a.refix_slot_start = a.refix_slot_end = None
            a.refix_respond_by = at + timedelta(hours=s.refix_response_hours)
            a.refix_reminded_at = None
            _event(db, a, "refix_lapsed", "system")
            notify(db, a.worker_id, "refix_another_time", job_id=a.job_id, assignment_id=a.id, other_user_id=a.job.customer_id,
                   name=_first(db, a.job.customer_id))
            return True
        return False
    # scheduled: "Re-fix today at ..." for both, ~3 h before the slot
    if not a.refix_day_reminded and a.refix_slot_start and not a.journey_started_at and \
            a.refix_slot_start - DAY_REMINDER_BEFORE <= at < (a.refix_slot_end or a.refix_slot_start):
        a.refix_day_reminded = True
        for uid, other in ((a.worker_id, a.job.customer_id), (a.job.customer_id, a.worker_id)):
            notify(db, uid, "refix_today", job_id=a.job_id, assignment_id=a.id, other_user_id=other, name=_first(db, other),
                   when=slot_text(a))
        return True
    return False


def sweep(db: Session, at: datetime | None = None) -> int:
    rows = db.scalars(select(Assignment).where(Assignment.kind == "refix", Assignment.released_at.is_(None),
                                               Assignment.refix_state.in_(WAITING_STATES))).all()
    n = sum(1 for a in rows if tick(db, a, at))
    if n:
        db.flush()
    return n


# ------------------------------------------------------------------ admin
def admin_reassign(db: Session, admin: User, d: Dispute, worker_id: uuid.UUID, note: str | None = None) -> Assignment:
    """Another worker of the same trade takes the re-fix (he chooses a time like the first one would have)."""
    from . import trust
    if admin.role != Role.admin:
        raise AppError("err.forbidden", 403)
    if d.kind != "refix" or d.status == DisputeStatus.resolved:
        raise AppError("err.already_resolved", 409)
    old = db.get(Assignment, d.assignment_id)
    job = old.job
    if old.released_at is not None or job.status not in (JobStatus.assigned,):
        raise AppError("err.job_closed", 409)
    w = db.get(User, worker_id)
    trades = {wi.trade.value for wi in job.work_items}
    if not w or w.role != Role.worker or not w.worker_profile or w.worker_profile.is_suspended or w.id == old.worker_id:
        raise AppError("err.validation", 422)
    if w.worker_profile.trades and not trades & set(w.worker_profile.trades):
        raise AppError("err.trade_mismatch", 403)
    at = now()
    old.released_at, old.release_reason = at, "reassigned"
    old_bid = db.get(Bid, old.accepted_bid_id)
    transition(db, old_bid, kind="bid", field="status", new=BidStatus.withdrawn, actor_id=admin.id, reason="reassigned")
    _event(db, old, "refix_reassigned", "admin", note=w.name)
    bid = Bid(job_id=job.id, worker_id=w.id, quoted_price_paise=0, status=BidStatus.accepted)
    db.add(bid)
    db.flush()
    r = Assignment(job_id=job.id, worker_id=w.id, accepted_bid_id=bid.id, escrow_status=EscrowState.created, kind="refix",
                   parent_assignment_id=old.parent_assignment_id, refix_reason=old.refix_reason)
    db.add(r)
    db.flush()
    trust.new_nonce(r)
    init_request(db, r, at)
    job.scheduled_for, job.time_slot = None, None
    d.status, d.resolved_by, d.resolved_at = DisputeStatus.resolved, admin.id, at
    d.resolution = (f"Reassigned to {w.name or 'another worker'}" + (f". {note}" if note else ""))[:2000]
    audit(db, actor_id=admin.id, action="refix.reassigned", entity="assignment", entity_id=r.id, old=old.id, worker=w.id)
    notify(db, w.id, "refix_requested", job_id=job.id, assignment_id=r.id, locality=job.locality, reason=(old.refix_reason or "")[:80])
    notify(db, job.customer_id, "refix_reassigned", job_id=job.id, assignment_id=r.id, other_user_id=w.id, name=_first(db, w.id))
    _publish(r, "reassigned")
    return r


def admin_close(db: Session, admin: User, d: Dispute, note: str, refund_note: str | None = None) -> Dispute:
    """Support settled it another way (fixed by phone, customer no longer needs it, a goodwill refund arranged
    from the held advance / by support): the re-fix visit is closed and the note kept on the record."""
    from . import flows
    if admin.role != Role.admin:
        raise AppError("err.forbidden", 403)
    if d.kind != "refix" or d.status == DisputeStatus.resolved:
        raise AppError("err.already_resolved", 409)
    note = (note or "").strip() or "closed by support"
    a = db.get(Assignment, d.assignment_id)
    if a.released_at is None and not (a.started_at or a.worker_done_at) and a.job.status == JobStatus.assigned:
        a.refix_state = "cancelled"
        flows.release_hire(db, admin, a, reason="support_closed", reopen=False)
    d.status, d.resolved_by, d.resolved_at = DisputeStatus.resolved, admin.id, now()
    d.resolution = (note + (f" | refund: {refund_note.strip()}" if refund_note and refund_note.strip() else ""))[:2000]
    audit(db, actor_id=admin.id, action="refix.closed", entity="dispute", entity_id=d.id, note=note, refund_note=refund_note)
    notify(db, a.job.customer_id, "dispute_resolved", job_id=a.job_id, assignment_id=a.id)
    return d


def admin_candidates(db: Session, d: Dispute) -> list[dict]:
    """Workers who could take the re-fix: same trade, not suspended, not the worker who declined; best rated first."""
    from ..routers.views import worker_summary
    a = db.get(Assignment, d.assignment_id)
    trades = {wi.trade.value for wi in a.job.work_items}
    out = []
    for wp in db.scalars(select(WorkerProfile).where(WorkerProfile.is_suspended.is_(False))):
        if wp.user_id == a.worker_id or (wp.trades and not trades & set(wp.trades)):
            continue
        u = db.get(User, wp.user_id)
        if not u or u.role != Role.worker:
            continue
        km = None
        if wp.home_lat is not None:
            km = round(services.maps().distance_km((wp.home_lat, wp.home_lng), (a.job.location_lat, a.job.location_lng)), 1)
        out.append({**worker_summary(db, u), "km": km, "refix_declines": wp.refix_declines or 0})
    out.sort(key=lambda x: (x["km"] is None, x["km"] or 0, -(x.get("rating") or 0)))
    return out[:20]


# ------------------------------------------------------------------ views
def phase(a: Assignment) -> str:
    """One word for the UI: waiting_worker | waiting_customer | scheduled | on_the_way | working | done | support | cancelled."""
    st = a.refix_state
    if a.released_at is not None or st == "cancelled":
        return "cancelled"
    if a.job.status == JobStatus.completed:
        return "done"
    if a.started_at or a.worker_done_at:
        return "working"
    if a.journey_started_at:
        return "on_the_way"
    return {"requested": "waiting_worker", "proposed": "waiting_customer", "scheduled": "scheduled",
            "worker_declined": "support", "escalated": "support"}.get(st or "", "scheduled")


def view(db: Session, a: Assignment, viewer: str) -> dict:
    s = _settings()
    at = now()
    frm = start_from(a)
    pref_day, pref_slot = (a.refix_pref.split("|") + [""])[:2] if a.refix_pref else ("", "")
    out = {
        "state": a.refix_state, "phase": phase(a),
        "requested_at": a.refix_requested_at.isoformat() if a.refix_requested_at else None,
        "respond_by": a.refix_respond_by.isoformat() if a.refix_respond_by else None,
        "window_until": a.refix_window_until.isoformat() if a.refix_window_until else None,
        "slot": a.refix_slot, "slot_start": a.refix_slot_start.isoformat() if a.refix_slot_start else None,
        "slot_end": a.refix_slot_end.isoformat() if a.refix_slot_end else None,
        "rounds": a.refix_rounds, "rounds_max": s.refix_max_rounds,
        "reschedules_left": max(0, s.refix_max_reschedules - (a.refix_reschedules or 0)),
        "pref": {"date": pref_day or None, "slot": pref_slot or None} if a.refix_pref else None,
        "decline_reason": a.refix_decline_reason, "escalation": a.refix_escalation,
        "start_from": frm.isoformat() if frm else None,
        "can_start": bool(a.refix_state == "scheduled" and frm and at >= frm),
        "can_cancel": bool(viewer != "worker" and a.released_at is None and a.refix_state in OPEN_STATES
                           and not (a.journey_started_at or a.started_at or a.worker_done_at)),
        "can_reschedule": bool(viewer == "worker" and a.refix_state == "scheduled" and not a.journey_started_at
                               and (a.refix_reschedules or 0) < s.refix_max_reschedules and a.refix_slot_start and at < a.refix_slot_start),
        "response_hours": s.refix_response_hours, "schedule_days": s.refix_schedule_days,
        "start_early_hours": s.refix_start_early_hours,
    }
    return out
