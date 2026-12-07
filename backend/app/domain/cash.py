"""Contractor cash wages (team jobs only; homeowner jobs stay escrow/UPI-only).

wage_mode = cash: the contractor pays wages in cash himself; only BuildCrew's fees go through his prepaid fee wallet
(domain/wallet.py): the hire fee (fee_per_worker) when a worker is confirmed, then fee_per_day at each LATER daily
check-in (the first worked day is covered by the hire fee - the same formula as escrow: per worker + per extra day).
A checked-in day is an "insured" day. Short balance blocks new hires and online check-ins ("Top up your fee wallet").
The worker answers "Did you get paid Rs X?" per worked day: "Nahi mila" opens a cash_unpaid complaint (admin sees it in
Disputes) and lowers the contractor's pays-on-time score; >= cash_unpaid_block_open OPEN complaints block new cash hires.
Mirrored in DemoApi (`_m*`)."""
from __future__ import annotations

from datetime import date, datetime, timedelta, timezone

from sqlalchemy import func, select
from sqlalchemy.orm import Session

from ..audit import audit
from ..config import get_settings
from ..enums import DisputeStatus, EscrowState
from ..errors import AppError
from ..models import Assignment, Attendance, Bid, Dispute, Job, Payment, User, WageConfirm, WalletTxn
from . import fees, offers, referrals, trust, wallet
from .notify import notify

IST = timezone(timedelta(hours=5, minutes=30))
now = lambda: datetime.now(timezone.utc)  # noqa: E731
OK_CODES = ("verified", "not_required")


def is_cash(job: Job) -> bool:
    return job.kind == "team" and (job.wage_mode or "escrow") == "cash"


def open_unpaid(db: Session, customer_id) -> int:
    return db.scalar(select(func.count()).select_from(Dispute).join(Assignment, Assignment.id == Dispute.assignment_id)
                     .join(Job, Job.id == Assignment.job_id)
                     .where(Job.customer_id == customer_id, Dispute.kind == "cash_unpaid",
                            Dispute.status != DisputeStatus.resolved)) or 0


def cash_blocked(db: Session, customer_id) -> bool:
    return open_unpaid(db, customer_id) >= get_settings().cash_unpaid_block_open


def check_allowed(db: Session, customer: User) -> None:
    if cash_blocked(db, customer.id):
        raise AppError("err.cash_blocked", 409, count=open_unpaid(db, customer.id))


def _hire_offer(db: Session, customer: User, job: Job, base: int) -> tuple[str | None, int]:
    return ("contractor_trial", base) if offers.contractor_trial(db, customer, job) else (None, 0)


def hire_fee_quote(db: Session, customer: User, job: Job) -> dict:
    base = fees.hire_fee(job.city)
    code, off = _hire_offer(db, customer, job, base)
    fee, gst = wallet.fee_with_gst(base - off)
    return {"base_paise": base, "offer_code": code, "offer_paise": off, "fee_paise": fee, "gst_paise": gst, "total_paise": fee + gst}


def charge_hire(db: Session, customer: User, job: Job, a: Assignment) -> WalletTxn:
    q = hire_fee_quote(db, customer, job)
    t = wallet.debit(db, customer, "hire_fee", q["fee_paise"], job=job, assignment=a, offer_code=q["offer_code"],
                     offer_paise=q["offer_paise"])
    if not a.start_code_nonce:  # the contractor gets a daily start code to give the worker, like a paid escrow hire
        trust.new_nonce(a)
    return t


def set_wage_mode(db: Session, customer: User, job: Job, mode: str) -> dict:
    """The contractor's choice on the team payment screen. Switching to cash voids the unpaid escrow orders and debits the
    hire fee of every hired worker from the wallet instead (all or nothing). Locked once money moved the other way."""
    from . import team
    if job.customer_id != customer.id:
        raise AppError("err.not_your_job", 403)
    if job.kind != "team" or mode not in ("escrow", "cash"):
        raise AppError("err.validation", 422)
    if (job.wage_mode or "escrow") == mode:
        return {"wage_mode": mode, "wallet": wallet.view(db, customer)}
    active = [a for a in team._assignments(db, job) if a.released_at is None]
    if mode == "cash":
        check_allowed(db, customer)
        pays = [db.scalar(select(Payment).where(Payment.assignment_id == a.id)) for a in active]
        if any(p is not None and p.escrow_state != EscrowState.created for p in pays):
            raise AppError("err.wage_mode_locked", 409)
        need = sum(hire_fee_quote(db, customer, job)["total_paise"] for _ in active)
        if need > wallet.balance(db, customer):
            raise wallet.low_error(db, customer, need)
        for a, p in zip(active, pays):
            if p is not None:
                referrals.free_credit(db, a)
                audit(db, actor_id=customer.id, action="payment.voided", entity="payment", entity_id=p.id, amount=p.amount_paise,
                      reason="wage_mode_cash")
                db.delete(p)
                db.flush()
        job.wage_mode = "cash"
        for a in active:
            charge_hire(db, customer, job, a)
    else:
        if db.scalar(select(WalletTxn.id).where(WalletTxn.job_id == job.id, WalletTxn.kind == "hire_fee").limit(1)):
            raise AppError("err.wage_mode_locked", 409)
        job.wage_mode = "escrow"
    audit(db, actor_id=customer.id, action="job.wage_mode", entity="job", entity_id=job.id, mode=mode)
    return {"wage_mode": job.wage_mode, "wallet": wallet.view(db, customer)}


# ------------------------------------------------------------------ daily check-in = insured day + per-day fee
def worked_days(db: Session, a: Assignment) -> set[date]:
    rows = db.scalars(select(Attendance.checkin_at).where(Attendance.assignment_id == a.id,
                                                          Attendance.code_status.in_(OK_CODES))).all()
    return {r.astimezone(IST).date() for r in rows}


def day_fee_due(db: Session, a: Assignment, day: date) -> bool:
    if a.work_item_id is None or not is_cash(a.job):
        return False
    days = worked_days(db, a)
    if day in days or not days or len(days) >= a.days_planned:
        return False  # already checked in today | the first day is in the hire fee | beyond the booked days
    return not db.scalar(select(WalletTxn.id).where(WalletTxn.assignment_id == a.id, WalletTxn.kind == "day_fee",
                                                    WalletTxn.day == day))


def _day_quote(db: Session, a: Assignment) -> tuple[int, str | None, int]:
    customer = db.get(User, a.job.customer_id)
    base = fees.day_fee(a.job.city)
    code, off = _hire_offer(db, customer, a.job, base)
    return base - off, code, off


def precheck_day(db: Session, a: Assignment, day: date, *, for_worker: bool) -> None:
    """Online check-in on a cash site: refuse (before any code attempt is used) when the contractor's wallet is short."""
    if not day_fee_due(db, a, day):
        return
    fee, _, _ = _day_quote(db, a)
    total = sum(wallet.fee_with_gst(fee))
    customer = db.get(User, a.job.customer_id)
    if not wallet.can_pay(db, customer, total):
        if for_worker:
            raise AppError("err.site_wallet_low", 409)
        raise wallet.low_error(db, customer, total)


def charge_day(db: Session, a: Assignment, day: date, *, allow_negative: bool = False) -> WalletTxn | None:
    """Call BEFORE the new attendance row is flushed (day_fee_due looks at earlier days only)."""
    if not day_fee_due(db, a, day):
        return None
    fee, code, off = _day_quote(db, a)
    customer = db.get(User, a.job.customer_id)
    return wallet.debit(db, customer, "day_fee", fee, job=a.job, assignment=a, day=day, offer_code=code, offer_paise=off,
                        allow_negative=allow_negative)


def mark_present(db: Session, customer: User, job: Job, a: Assignment) -> dict:
    """Contractor marks a team worker present today (instead of the worker typing the start code)."""
    from . import flows
    if job.customer_id != customer.id or a.job_id != job.id or a.work_item_id is None:
        raise AppError("err.not_your_job", 403)
    flows._ensure_active(a)
    flows._require_paid(db, a)
    day = now().astimezone(IST).date()
    if day in worked_days(db, a):
        return {"ok": True, "already": True}
    precheck_day(db, a, day, for_worker=False)
    charge_day(db, a, day)
    db.add(Attendance(assignment_id=a.id, checkin_at=now(), checkin_lat=job.location_lat, checkin_lng=job.location_lng,
                      geofence_ok=True, code_status="verified", offline_synced=False))
    db.flush()
    flows.start_work(db, customer, a)
    audit(db, actor_id=customer.id, action="attendance.marked_present", entity="assignment", entity_id=a.id)
    return {"ok": True, "already": False}


# ------------------------------------------------------------------ "Paisa mila?" (worker confirms cash wages)
def wage_paise(db: Session, a: Assignment) -> int:
    return db.get(Bid, a.accepted_bid_id).quoted_price_paise


def confirms_view(db: Session, a: Assignment) -> list[dict]:
    """Every worked day with the worker's answer: status None (not asked yet) | paid | not_paid. Newest first."""
    if a.work_item_id is None or not is_cash(a.job):
        return []
    got = {c.day: c for c in db.scalars(select(WageConfirm).where(WageConfirm.assignment_id == a.id))}
    wage = wage_paise(db, a)
    return [{"day": d.isoformat(), "amount_inr": wage / 100, "status": got[d].status if d in got else None}
            for d in sorted(worked_days(db, a), reverse=True)]


def confirm_wage(db: Session, worker: User, a: Assignment, day: date, paid: bool) -> dict:
    if a.worker_id != worker.id:
        raise AppError("err.forbidden", 403)
    if a.work_item_id is None or not is_cash(a.job):
        raise AppError("err.validation", 422)
    if day not in worked_days(db, a):
        raise AppError("err.not_checked_in", 409)
    wc = db.scalar(select(WageConfirm).where(WageConfirm.assignment_id == a.id, WageConfirm.day == day))
    if wc is None:
        wc = WageConfirm(assignment_id=a.id, day=day, amount_paise=wage_paise(db, a), status="paid")
        db.add(wc)
    if paid:
        wc.status = "paid"
        if wc.dispute_id:  # "Paisa mila" after an earlier "Nahi mila": the complaint closes itself
            d = db.get(Dispute, wc.dispute_id)
            if d and d.status != DisputeStatus.resolved:
                d.status, d.resolution, d.resolved_at = DisputeStatus.resolved, "worker confirmed the wage was paid", now()
    elif wc.status != "not_paid" or wc.dispute_id is None:
        wc.status = "not_paid"
        d = Dispute(kind="cash_unpaid", assignment_id=a.id, raised_by=worker.id, evidence_refs=[],
                    reason=f"Cash wage not paid for {day.isoformat()}: Rs {wc.amount_paise / 100:g}")
        db.add(d)
        db.flush()
        wc.dispute_id = d.id
        notify(db, a.job.customer_id, "wage_unpaid", job_id=a.job_id, assignment_id=a.id, other_user_id=worker.id,
               name=worker.name or "Worker", amount=round(wc.amount_paise / 100))
    db.flush()
    audit(db, actor_id=worker.id, action="wage.confirmed" if paid else "wage.not_paid", entity="assignment", entity_id=a.id,
          day=day.isoformat())
    return {"day": day.isoformat(), "status": wc.status, "confirms": confirms_view(db, a)}


def pay_facts(db: Session, customer_id) -> tuple[int, int]:
    """(paid, not_paid) worker answers on this contractor's cash sites: they count in the pays-on-time score."""
    rows = db.execute(select(WageConfirm.status, func.count()).join(Assignment, Assignment.id == WageConfirm.assignment_id)
                      .join(Job, Job.id == Assignment.job_id).where(Job.customer_id == customer_id)
                      .group_by(WageConfirm.status)).all()
    d = dict(rows)
    return int(d.get("paid", 0)), int(d.get("not_paid", 0))


def pays_digitally(db: Session, customer_id) -> bool:
    """Contractor who has paid workers through BuildCrew escrow (worker feed badge "Pays digitally")."""
    return bool(db.scalar(select(Payment.id).join(Assignment, Assignment.id == Payment.assignment_id)
                          .join(Job, Job.id == Assignment.job_id)
                          .where(Job.customer_id == customer_id, Job.kind == "team",
                                 Payment.escrow_state.in_([EscrowState.held, EscrowState.released, EscrowState.split])).limit(1)))
