"""Customer reliability score, shown to workers on job cards and job detail ("Priya · 4.8★ · 12 jobs · Pays on time").

Facts only, computed from what already exists: worker→customer ratings (CustomerProfile aggregate), completed
jobs, cancellations after a hire, how fast the customer pays after accepting a quote, and disputes.
Mirrored 1:1 in `mobile/lib/core/demo_api.dart` (`DemoCustomerScore`) - keep both in sync.
"""
from datetime import datetime, timedelta, timezone

from sqlalchemy import func, select
from sqlalchemy.orm import Session

from ..config import get_settings
from ..enums import EscrowState, JobStatus
from ..models import Assignment, Dispute, Job, Payment, User

RECENT = 5                 # "cancelled 3 of last 5 jobs"
RISK_MIN_CANCELLED = 2
RISK_CANCEL_RATIO = 0.4
ON_TIME_RATE = 0.8         # >= 80% of payments on time -> "Pays on time"
LATE_RATE = 0.5            # < 50% (with >= 2 payments) -> "Often pays late"
RISK_DISPUTES = 2


def customer_summary(db: Session, customer_id) -> dict:
    u = db.get(User, customer_id)
    cp = u.customer_profile if u else None
    first = ((u.name or "").split() or ["Customer"])[0] if u else "Customer"
    hours = get_settings().pay_on_time_hours
    now = datetime.now(timezone.utc)

    asg = db.execute(select(Assignment, Job).join(Job, Job.id == Assignment.job_id)
                     .where(Job.customer_id == customer_id, Job.kind == "single", Assignment.kind == "job")
                     .order_by(Job.created_at.desc())).all()
    completed = db.scalar(select(func.count()).select_from(Job).where(Job.customer_id == customer_id,
                                                                      Job.status == JobStatus.completed)) or 0
    # recent outcomes of hired jobs: completed vs cancelled by the customer after hiring
    outcomes = []
    for a, j in asg:
        if j.status == JobStatus.completed:
            outcomes.append(False)
        elif a.release_reason == "cancelled":
            outcomes.append(True)
    recent = outcomes[:RECENT]
    cancelled_recent = sum(1 for x in recent if x)

    pays = db.execute(select(Payment).join(Assignment, Assignment.id == Payment.assignment_id)
                      .join(Job, Job.id == Assignment.job_id).where(Job.customer_id == customer_id,
                                                                    Assignment.kind == "job")).scalars().all()
    on_time = counted = 0
    for p in pays:
        if p.paid_at is not None:
            delay = max(timedelta(0), p.paid_at - p.created_at)
        elif p.escrow_state == EscrowState.created:
            delay = now - p.created_at
            if delay <= timedelta(hours=hours):
                continue  # still inside the grace period: not counted yet
        else:
            continue
        counted += 1
        on_time += 1 if delay <= timedelta(hours=hours) else 0
    from . import cash  # cash sites: each worker's "Paisa mila" counts as on time, each "Nahi mila" as late
    cash_paid, cash_unpaid = cash.pay_facts(db, customer_id)
    counted += cash_paid + cash_unpaid
    on_time += cash_paid
    from . import balance  # v3 homeowner jobs: the worker's answer on the direct balance counts the same way
    bal_paid, bal_unpaid = balance.pay_facts(db, customer_id)
    counted += bal_paid + bal_unpaid
    on_time += bal_paid
    open_balance = balance.open_unpaid(db, customer_id)
    pay = None
    if counted >= 1 and on_time / counted >= ON_TIME_RATE:
        pay = "on_time"
    elif counted >= 2 and on_time / counted < LATE_RATE:
        pay = "late"

    disputes = db.scalar(select(func.count()).select_from(Dispute).join(Assignment, Assignment.id == Dispute.assignment_id)
                         .join(Job, Job.id == Assignment.job_id).where(Job.customer_id == customer_id,
                                                                       Dispute.kind != "refix")) or 0  # a re-fix escalation is the worker's, not the customer's

    rating_count = cp.rating_count if cp else 0
    risk = None
    if cancelled_recent >= RISK_MIN_CANCELLED and cancelled_recent / max(len(recent), 1) >= RISK_CANCEL_RATIO:
        risk = "cancelled"
    elif disputes >= RISK_DISPUTES:
        risk = "disputes"
    elif pay == "late":
        risk = "late_pay"
    if (cash_unpaid and cash.open_unpaid(db, customer_id)) or open_balance:
        risk = risk or "unpaid_cash"  # same label in the app: "Workers said they were not paid"
    return {"name": first, "rating": round(cp.overall_rating, 1) if cp and rating_count else None,
            "rating_count": rating_count, "jobs_completed": completed,
            "cancelled_recent": cancelled_recent, "recent_total": len(recent), "pay": pay, "disputes": disputes,
            "is_new": rating_count == 0 and completed == 0 and not asg, "risk": risk,
            "unpaid_reports": cash.open_unpaid(db, customer_id) + open_balance, "pays_digitally": cash.pays_digitally(db, customer_id)}
