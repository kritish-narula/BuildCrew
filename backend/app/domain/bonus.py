"""Visit bonus (payment v3, single / homeowner jobs). Mirrored in DemoApi (`_vb*` in demo_money.dart).

Of the visiting fee the customer pays upfront, `visit_bonus` (city config, default Rs 30, never more than the visiting
fee) is earmarked for the worker. The customer's bill does not change: for BuildCrew it is an incentive expense.

  pending   - created when the upfront payment is held
  earned    - the job is completed AND the direct balance is confirmed (worker "Paisa mila" / 48 h auto-release), or the
              customer cancelled after the worker arrived (start code verified: he travelled)
  forfeited - a warranty re-fix was raised on the job, a dispute on it went against the worker, or the worker
              no-showed / cancelled. An admin may restore it (-> earned)
  paid      - included in a monthly payout

Monthly run: every EARNED bonus of an earlier IST month (normally the previous one) is paid on/after the 1st (IST) as ONE
"Monthly visit bonus" credit per worker: added to his earnings and sent to his UPI when he has one (Payout source=bonus).
Runs lazily from the periodic sweep and from an admin button; idempotent (a row is paid once, `payout_id`/status guard).
"""
from __future__ import annotations

from collections import defaultdict
from datetime import date, datetime, timedelta, timezone

from sqlalchemy import func, select
from sqlalchemy.orm import Session

from .. import services
from ..audit import audit
from ..crypto import mask_upi
from ..errors import AppError
from ..models import Assignment, Payment, Payout, User, VisitBonus
from . import fees
from .notify import notify

IST = timezone(timedelta(hours=5, minutes=30))
now = lambda: datetime.now(timezone.utc)  # noqa: E731
FORFEIT_REASONS = ("refix", "dispute", "no_show", "worker_cancelled")


def month_of(at: datetime) -> str:
    return at.astimezone(IST).strftime("%Y-%m")


def pay_date(month: str) -> date:
    """Bonuses earned in `month` are paid on the 1st of the next month (IST)."""
    y, m = (int(x) for x in month.split("-"))
    return date(y + (m == 12), 1 if m == 12 else m + 1, 1)


def of(db: Session, a: Assignment) -> VisitBonus | None:
    return db.scalar(select(VisitBonus).where(VisitBonus.assignment_id == a.id))


def create_pending(db: Session, a: Assignment, p: Payment) -> VisitBonus | None:
    """Upfront payment held for an advance-scheme hire: the worker's visit bonus starts as pending."""
    if p.scheme != "advance" or a.kind != "job" or not p.visiting_fee_paise:
        return None
    vb = of(db, a)
    if vb:
        return vb
    amount = min(fees.visit_bonus(a.job.city), int(p.visiting_fee_paise))
    if amount <= 0:
        return None
    vb = VisitBonus(assignment_id=a.id, worker_id=a.worker_id, amount_paise=amount, status="pending")
    db.add(vb)
    db.flush()
    return vb


def earn(db: Session, a: Assignment, at: datetime | None = None) -> VisitBonus | None:
    vb = of(db, a)
    if vb and vb.status == "pending":
        at = at or now()
        vb.status, vb.earned_at, vb.month, vb.reason = "earned", at, month_of(at), None
        db.flush()
    return vb


def forfeit(db: Session, a: Assignment, reason: str) -> VisitBonus | None:
    """A paid bonus is never clawed back; pending / earned ones are forfeited."""
    vb = of(db, a)
    if vb and vb.status in ("pending", "earned"):
        vb.status, vb.reason = "forfeited", reason if reason in FORFEIT_REASONS else "dispute"
        audit(db, actor_id=None, action="visit_bonus.forfeited", entity="assignment", entity_id=a.id, reason=vb.reason)
        db.flush()
    return vb


def restore(db: Session, admin: User, bonus_id) -> VisitBonus:
    vb = db.get(VisitBonus, bonus_id)
    if not vb:
        raise AppError("err.not_found", 404)
    if vb.status != "forfeited":
        raise AppError("err.validation", 422)
    at = now()
    vb.status, vb.reason = "earned", None
    vb.earned_at = vb.earned_at or at
    vb.month = vb.month or month_of(at)  # an older month is simply paid in the next run
    audit(db, actor_id=admin.id, action="visit_bonus.restored", entity="visit_bonus", entity_id=vb.id)
    db.flush()
    return vb


def due_rows(db: Session, at: datetime | None = None) -> list[VisitBonus]:
    cur = month_of(at or now())
    return list(db.scalars(select(VisitBonus).where(VisitBonus.status == "earned", VisitBonus.payout_id.is_(None),
                                                    VisitBonus.month < cur).order_by(VisitBonus.worker_id, VisitBonus.month)))


def run_monthly(db: Session, at: datetime | None = None, actor_id=None) -> dict:
    """Pay every earned bonus of an EARLIER IST month: one credit (+ UPI payout when possible) per worker. Idempotent."""
    at = at or now()
    rows = due_rows(db, at)
    by_worker: dict = defaultdict(list)
    for r in rows:
        by_worker[r.worker_id].append(r)
    paid_workers = total = 0
    for wid, items in by_worker.items():
        amount = sum(int(r.amount_paise) for r in items)
        months = sorted({r.month for r in items})
        worker = db.get(User, wid)
        wp = worker.worker_profile if worker else None
        payout = None
        if worker and wp and wp.upi_id and worker.kyc_level >= 1:
            try:
                ref, _ = services.payouts().send(upi_id=wp.upi_id, amount_paise=amount,
                                                 reference=f"bonus_{wid.hex[:12]}_{months[-1]}")
                payout = Payout(worker_id=wid, amount_paise=amount, upi_masked=mask_upi(wp.upi_id) or "", status="processing",
                                provider_ref=ref, source="bonus")
                db.add(payout)
                db.flush()
            except Exception:  # provider down: the bonus is credited to the balance; he can withdraw it
                payout = None
        for r in items:
            r.status = "paid"
            r.payout_id = payout.id if payout else None
        if wp:
            wp.lifetime_earnings_paise += amount
        notify(db, wid, "visit_bonus_paid", amount=round(amount / 100), month=months[-1], jobs=len(items))
        audit(db, actor_id=actor_id, action="visit_bonus.paid", entity="user", entity_id=wid, amount=amount, months=months,
              jobs=len(items))
        paid_workers += 1
        total += amount
    db.flush()
    return {"workers": paid_workers, "jobs": len(rows), "amount_inr": total / 100, "month": month_of(at)}


def credited_paise(db: Session, worker_id) -> int:
    """Paid bonuses count as released earnings (a UPI bonus payout is then subtracted as paid out)."""
    return int(db.scalar(select(func.coalesce(func.sum(VisitBonus.amount_paise), 0))
                         .where(VisitBonus.worker_id == worker_id, VisitBonus.status == "paid")) or 0)


def row_view(db: Session, vb: VisitBonus) -> dict:
    a = db.get(Assignment, vb.assignment_id)
    return {"id": str(vb.id), "job_id": str(a.job_id) if a else None, "locality": a.job.locality if a else None,
            "customer_name": ((db.get(User, a.job.customer_id).name or "").split() or [""])[0] if a else None,
            "amount_inr": vb.amount_paise / 100, "status": vb.status, "reason": vb.reason, "month": vb.month,
            "date": (vb.earned_at or vb.created_at).astimezone(IST).date().isoformat(),
            "pay_on": pay_date(vb.month).isoformat() if vb.month and vb.status == "earned" else None}


def worker_view(db: Session, worker_id, at: datetime | None = None) -> dict:
    """Earnings screen: this month's bonus (earned + still pending), the job list and past monthly payouts."""
    at = at or now()
    cur = month_of(at)
    rows = list(db.scalars(select(VisitBonus).where(VisitBonus.worker_id == worker_id)
                           .order_by(VisitBonus.created_at.desc()).limit(60)))
    earned = [r for r in rows if r.status == "earned"]
    pending = [r for r in rows if r.status == "pending"]
    month_rows = [r for r in earned if r.month == cur]
    history: dict[str, dict] = {}
    for r in db.scalars(select(VisitBonus).where(VisitBonus.worker_id == worker_id, VisitBonus.status == "paid")):
        h = history.setdefault(r.month or cur, {"month": r.month or cur, "amount_inr": 0.0, "jobs": 0,
                                                "paid_on": pay_date(r.month or cur).isoformat()})
        h["amount_inr"] += r.amount_paise / 100
        h["jobs"] += 1
    return {"month": cur, "pay_on": pay_date(cur).isoformat(),
            "this_month_inr": sum(r.amount_paise for r in month_rows) / 100, "this_month_jobs": len(month_rows),
            "earned_unpaid_inr": sum(r.amount_paise for r in earned) / 100,
            "pending_inr": sum(r.amount_paise for r in pending) / 100, "pending_jobs": len(pending),
            "per_job_inr": None, "jobs": [row_view(db, r) for r in rows[:30]],
            "payouts": sorted(history.values(), key=lambda h: h["month"], reverse=True)}


def admin_summary(db: Session, at: datetime | None = None) -> dict:
    at = at or now()
    cur = month_of(at)
    agg = {(st, m == cur): (n, int(s)) for st, m, n, s in db.execute(
        select(VisitBonus.status, VisitBonus.month, func.count(), func.coalesce(func.sum(VisitBonus.amount_paise), 0))
        .group_by(VisitBonus.status, VisitBonus.month)).all()}

    def tot(status, current=None):
        return sum(v[1] for (st, c), v in agg.items() if st == status and (current is None or c == current)) / 100

    def cnt(status, current=None):
        return sum(v[0] for (st, c), v in agg.items() if st == status and (current is None or c == current))
    due = due_rows(db, at)
    return {"month": cur, "pending_inr": tot("pending"), "pending_count": cnt("pending"),
            "earned_this_month_inr": tot("earned", True), "earned_this_month_count": cnt("earned", True),
            "payable_now_inr": sum(r.amount_paise for r in due) / 100, "payable_now_count": len(due),
            "paid_inr": tot("paid"), "paid_count": cnt("paid"), "forfeited_inr": tot("forfeited"), "forfeited_count": cnt("forfeited")}


def admin_rows(db: Session, status: str | None = None, limit: int = 200) -> list[dict]:
    q = select(VisitBonus).order_by(VisitBonus.created_at.desc()).limit(limit)
    if status:
        q = q.where(VisitBonus.status == status)
    out = []
    for vb in db.scalars(q):
        w = db.get(User, vb.worker_id)
        out.append({**row_view(db, vb), "worker": w.name if w else None, "worker_id": str(vb.worker_id)})
    return out
