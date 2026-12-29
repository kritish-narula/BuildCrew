"""Payment v3: the 75% balance the customer pays DIRECTLY to the worker, and the held 25% advance.
Mirrored in DemoApi (`_bal*` in demo_money.dart).

  * After the work is confirmed (job completed) the customer pays the balance by UPI (deep link to the worker's UPI ID)
    or cash, then taps "I've paid" (method + optional 12-digit UPI reference).
  * The worker answers "Paisa mila" (-> the held advance is released to him, the visit bonus is earned) or "Nahi mila"
    (-> a `balance_unpaid` dispute: the advance stays held until an admin releases it to the worker or refunds it to the
    customer). "Nahi mila" can be raised any time after completion, even before the customer said "paid".
  * Customer said "paid", worker silent for `balance_auto_release_hours` (48 h) -> the advance is released anyway.
  * Work done, customer has not said "paid" after `balance_reminder_hours` (24 h) -> one reminder.
  * A customer with >= `balance_unpaid_block_open` OPEN balance disputes cannot post new jobs.
These run lazily when either side loads the job, and from the periodic sweep (flows.sweep_auto_confirm).
"""
from __future__ import annotations

import re
from datetime import datetime, timedelta, timezone

from sqlalchemy import func, select
from sqlalchemy.orm import Session

from ..audit import audit
from ..config import get_settings
from ..enums import DisputeStatus, EscrowState, JobStatus
from ..errors import AppError
from ..models import Assignment, Dispute, Job, Payment, User
from . import bonus
from .notify import notify

now = lambda: datetime.now(timezone.utc)  # noqa: E731
UTR_RE = re.compile(r"^\d{12}$")
VPA_RE = re.compile(r"^[a-zA-Z0-9.\-_]{2,256}@[a-zA-Z][a-zA-Z0-9]{1,63}$")
METHODS = ("upi", "cash")


def valid_vpa(v: str | None) -> bool:
    return bool(v and VPA_RE.match(v.strip()))


def normalize_vpa(v: str | None) -> str | None:
    v = (v or "").strip()
    if not v:
        return None
    if not valid_vpa(v):
        raise AppError("err.upi_vpa_invalid", 422)
    return v.lower()


def payment_of(db: Session, a: Assignment) -> Payment | None:
    return db.scalar(select(Payment).where(Payment.assignment_id == a.id))


def is_advance(p: Payment | None) -> bool:
    return bool(p and p.scheme == "advance")


def _first(db: Session, uid) -> str:
    u = db.get(User, uid)
    return ((u.name or "").split() or ["BuildCrew"])[0] if u else "BuildCrew"


def _check(db: Session, a: Assignment) -> Payment:
    p = payment_of(db, a)
    if not is_advance(p) or a.kind != "job" or a.released_at is not None:
        raise AppError("err.validation", 422)
    if a.job.status != JobStatus.completed or p.escrow_state == EscrowState.created:
        raise AppError("err.balance_not_due", 409)
    return p


def state(p: Payment | None) -> str | None:
    """none (not an advance payment) | due | marked (customer said paid) | confirmed (worker: Paisa mila) |
    auto (released after 48 h silence) | not_paid (worker: Nahi mila, dispute open) | settled (admin decided)."""
    if not is_advance(p):
        return None
    if p.balance_answer == "paid":
        return "confirmed"
    if p.advance_outcome == "auto":
        return "auto"
    if p.advance_outcome in ("admin_release", "admin_refund"):
        return "settled"
    if p.balance_answer == "not_paid":
        return "not_paid"
    return "marked" if p.balance_marked_at else "due"


# ------------------------------------------------------------------ release / refund of the held advance
def release_advance(db: Session, a: Assignment, p: Payment, outcome: str, actor_id=None) -> None:
    """Held advance -> the worker (existing release + same-day UPI payout path). Earns the visit bonus."""
    from . import flows
    if p.escrow_state == EscrowState.held:
        flows.release_payment(db, a, actor_id, by_admin=True, reason=f"advance_{outcome}")
        p.advance_outcome = outcome
    bonus.earn(db, a)


def refund_advance(db: Session, a: Assignment, p: Payment, actor_id, outcome: str = "admin_refund") -> int:
    """Held advance (+ its Govt GST on work) -> back to the customer. BuildCrew keeps its fees."""
    from . import flows
    if p.escrow_state != EscrowState.held:
        return 0
    refund = flows.refund_advance_part(db, a, p, actor_id, reason=outcome)
    p.advance_outcome = outcome
    return refund


# ------------------------------------------------------------------ customer: "I've paid Rs X"
def mark_paid(db: Session, customer: User, a: Assignment, method: str, utr: str | None) -> dict:
    if a.job.customer_id != customer.id:
        raise AppError("err.not_your_job", 403)
    p = _check(db, a)
    if method not in METHODS:
        raise AppError("err.validation", 422)
    utr = (utr or "").strip().replace(" ", "") or None
    if method == "cash":
        utr = None
    elif utr and not UTR_RE.match(utr):
        raise AppError("err.utr_invalid", 422)
    first = p.balance_marked_at is None
    p.balance_method, p.balance_utr = method, utr
    p.balance_marked_at = p.balance_marked_at or now()
    db.flush()
    audit(db, actor_id=customer.id, action="balance.marked_paid", entity="assignment", entity_id=a.id, method=method,
          utr=bool(utr))
    if first and p.balance_answer is None:
        notify(db, a.worker_id, "balance_marked", job_id=a.job_id, assignment_id=a.id, other_user_id=customer.id,
               name=_first(db, customer.id), amount=round(p.balance_paise / 100))
    return view(db, a, p, "customer")


# ------------------------------------------------------------------ worker: "Paisa mila" / "Nahi mila"
def worker_answer(db: Session, worker: User, a: Assignment, paid: bool, note: str | None = None) -> dict:
    if a.worker_id != worker.id:
        raise AppError("err.forbidden", 403)
    p = _check(db, a)
    if paid:
        p.balance_answer, p.balance_answered_at = "paid", now()
        if p.balance_dispute_id:  # "Paisa mila" after an earlier "Nahi mila": the complaint closes itself
            d = db.get(Dispute, p.balance_dispute_id)
            if d and d.status != DisputeStatus.resolved:
                d.status, d.resolution, d.resolved_at = DisputeStatus.resolved, "worker confirmed the balance was paid", now()
        release_advance(db, a, p, "confirmed", worker.id)
    elif p.balance_answer != "not_paid" or p.balance_dispute_id is None:
        if p.balance_answer == "paid":
            raise AppError("err.validation", 422)  # he already said he got it
        p.balance_answer, p.balance_answered_at = "not_paid", now()
        cust = f"Customer marked paid at {p.balance_marked_at.isoformat()} by {p.balance_method}" + (
            f", UPI ref {p.balance_utr}" if p.balance_utr else "") if p.balance_marked_at else "Customer has not marked it paid"
        reason = (f"Balance Rs {p.balance_paise / 100:g} not received (paid directly, outside BuildCrew). "
                  f"Worker says: {(note or 'Nahi mila').strip()[:300]}. {cust}.")
        d = Dispute(kind="balance_unpaid", assignment_id=a.id, raised_by=worker.id, evidence_refs=[], reason=reason)
        db.add(d)
        db.flush()
        p.balance_dispute_id = d.id
        notify(db, a.job.customer_id, "balance_unpaid", job_id=a.job_id, assignment_id=a.id, other_user_id=worker.id,
               name=_first(db, worker.id), amount=round(p.balance_paise / 100))
    db.flush()
    audit(db, actor_id=worker.id, action="balance.received" if paid else "balance.not_received", entity="assignment",
          entity_id=a.id)
    return view(db, a, p, "worker")


# ------------------------------------------------------------------ admin: decide a "Nahi mila" dispute
def resolve(db: Session, admin: User, d: Dispute, release: bool, note: str) -> None:
    a = db.get(Assignment, d.assignment_id)
    p = payment_of(db, a)
    if p and p.escrow_state == EscrowState.held:
        if release:
            release_advance(db, a, p, "admin_release", admin.id)
        else:
            refund_advance(db, a, p, admin.id)
            bonus.forfeit(db, a, "dispute")
    elif not release:
        bonus.forfeit(db, a, "dispute")
    d.status, d.resolved_by, d.resolved_at = DisputeStatus.resolved, admin.id, now()
    d.resolution = f"{'advance released to worker' if release else 'advance refunded to customer'}; {note}".strip().rstrip(";")
    for uid in (a.job.customer_id, a.worker_id):
        notify(db, uid, "dispute_resolved", job_id=a.job_id, assignment_id=a.id)
    audit(db, actor_id=admin.id, action="dispute.resolved", entity="dispute", entity_id=d.id, kind=d.kind, release=release)


# ------------------------------------------------------------------ timers (lazy + sweep)
def tick(db: Session, a: Assignment, at: datetime | None = None) -> bool:
    """48 h auto-release after "paid" + 24 h reminder. True when something changed."""
    p = payment_of(db, a)
    if not is_advance(p) or a.kind != "job" or a.released_at is not None or a.job.status != JobStatus.completed:
        return False
    s, at = get_settings(), at or now()
    if (p.escrow_state == EscrowState.held and p.balance_marked_at and p.balance_answer is None
            and at >= p.balance_marked_at + timedelta(hours=s.balance_auto_release_hours)):
        release_advance(db, a, p, "auto", None)
        audit(db, actor_id=None, action="balance.auto_released", entity="assignment", entity_id=a.id)
        return True
    if (not p.balance_marked_at and p.balance_answer is None and not p.balance_reminded_at and a.completed_at
            and at >= a.completed_at + timedelta(hours=s.balance_reminder_hours)):
        p.balance_reminded_at = at
        notify(db, a.job.customer_id, "balance_reminder", job_id=a.job_id, assignment_id=a.id, other_user_id=a.worker_id,
               name=_first(db, a.worker_id), amount=round(p.balance_paise / 100))
        return True
    return False


def sweep(db: Session, at: datetime | None = None) -> int:
    s, at = get_settings(), at or now()
    rows = db.scalars(select(Assignment).join(Payment, Payment.assignment_id == Assignment.id).where(
        Payment.scheme == "advance", Assignment.released_at.is_(None), Payment.balance_answer.is_(None),
        ((Payment.escrow_state == EscrowState.held) & (Payment.balance_marked_at <= at - timedelta(hours=s.balance_auto_release_hours)))
        | (Payment.balance_marked_at.is_(None) & Payment.balance_reminded_at.is_(None)
           & (Assignment.completed_at <= at - timedelta(hours=s.balance_reminder_hours))))).all()
    return sum(1 for a in rows if tick(db, a, at))


# ------------------------------------------------------------------ customer blocks + views
def open_unpaid(db: Session, customer_id) -> int:
    return db.scalar(select(func.count()).select_from(Dispute).join(Assignment, Assignment.id == Dispute.assignment_id)
                     .join(Job, Job.id == Assignment.job_id)
                     .where(Job.customer_id == customer_id, Dispute.kind == "balance_unpaid",
                            Dispute.status != DisputeStatus.resolved)) or 0


def check_can_post(db: Session, customer: User) -> None:
    n = open_unpaid(db, customer.id)
    if n >= get_settings().balance_unpaid_block_open:
        raise AppError("err.balance_unpaid_block", 409, count=n)


def pay_facts(db: Session, customer_id) -> tuple[int, int]:
    """(paid, not_paid) worker answers on this customer's direct balances (pays-on-time score)."""
    rows = db.execute(select(Payment.balance_answer, func.count()).join(Assignment, Assignment.id == Payment.assignment_id)
                      .join(Job, Job.id == Assignment.job_id)
                      .where(Job.customer_id == customer_id, Payment.balance_answer.is_not(None))
                      .group_by(Payment.balance_answer)).all()
    d = dict(rows)
    return int(d.get("paid", 0)), int(d.get("not_paid", 0))


def view(db: Session, a: Assignment, p: Payment | None, viewer: str) -> dict | None:
    """The direct-payment card. The worker's UPI ID is shown ONLY to the customer of a job he is hired on."""
    if not is_advance(p):
        return None
    s = get_settings()
    w = db.get(User, a.worker_id)
    out = {"state": state(p), "amount_inr": p.balance_paise / 100, "advance_inr": p.advance_paise / 100,
           "price_inr": p.labour_paise / 100, "advance_pct": s.advance_pct,
           "due": a.job.status == JobStatus.completed and a.released_at is None,
           "marked_at": p.balance_marked_at.isoformat() if p.balance_marked_at else None,
           "method": p.balance_method, "utr": p.balance_utr, "answer": p.balance_answer,
           "answered_at": p.balance_answered_at.isoformat() if p.balance_answered_at else None,
           "advance_state": p.escrow_state.value, "advance_outcome": p.advance_outcome,
           "auto_release_at": (p.balance_marked_at + timedelta(hours=s.balance_auto_release_hours)).isoformat()
           if p.balance_marked_at and p.balance_answer is None and p.escrow_state == EscrowState.held else None,
           "auto_release_hours": s.balance_auto_release_hours, "dispute_open": bool(p.balance_dispute_id and (
               (d := db.get(Dispute, p.balance_dispute_id)) and d.status != DisputeStatus.resolved))}
    if viewer == "customer":
        wp = w.worker_profile if w else None
        vpa = wp.upi_id if wp and valid_vpa(wp.upi_id) and a.released_at is None else None
        out.update({"worker_name": w.name if w else None, "worker_upi": vpa, "job_ref": f"BC{a.job_id.hex[:8].upper()}"})
    elif viewer == "worker":
        out["customer_name"] = _first(db, a.job.customer_id)
        vb = bonus.of(db, a)
        out["visit_bonus"] = {"amount_inr": vb.amount_paise / 100, "status": vb.status, "reason": vb.reason,
                              "max_inr": bonus.max_of(vb) / 100, "stars": vb.stars, "basis": vb.basis, "rated": vb.basis is not None,
                              "pay_on": bonus.pay_date(vb.month).isoformat() if vb.month else None} if vb else None
    return out
