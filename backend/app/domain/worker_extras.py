"""Worker-side extras: hide / save marks, the "best for you" feed score, earnings insights.
Demo twin: mobile/lib/core/demo_imp2.dart (keep the formulas identical)."""
import uuid
from collections import defaultdict
from datetime import date, timedelta

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..enums import EscrowState, RatingDirection
from ..errors import AppError
from ..models import Assignment, Attendance, Job, Payment, Rating, User, WorkerJobMark
from . import trust

HIDE_REASONS = ("too_far", "low_pay", "not_my_work")
WEEKS = 8


# ---------------------------------------------------------------- hide / save
def marks(db: Session, worker_id: uuid.UUID, kind: str) -> dict[uuid.UUID, WorkerJobMark]:
    return {m.job_id: m for m in db.scalars(select(WorkerJobMark).where(WorkerJobMark.worker_id == worker_id,
                                                                        WorkerJobMark.kind == kind))}


def _mark(db: Session, worker_id: uuid.UUID, job_id: uuid.UUID, kind: str) -> WorkerJobMark | None:
    return db.scalar(select(WorkerJobMark).where(WorkerJobMark.worker_id == worker_id, WorkerJobMark.job_id == job_id,
                                                 WorkerJobMark.kind == kind))


def hide(db: Session, user: User, job: Job, reason: str | None) -> None:
    if reason is not None and reason not in HIDE_REASONS:
        raise AppError("err.validation", 422)
    if job.direct_worker_id == user.id:
        raise AppError("err.validation", 422)  # a "hire again" request is declined, not hidden
    m = _mark(db, user.id, job.id, "hidden")
    if m:
        m.reason = reason or m.reason
    else:
        db.add(WorkerJobMark(worker_id=user.id, job_id=job.id, kind="hidden", reason=reason))
    saved = _mark(db, user.id, job.id, "saved")
    if saved:
        db.delete(saved)  # not interested overrides a bookmark


def unhide(db: Session, user: User, job: Job) -> None:
    m = _mark(db, user.id, job.id, "hidden")
    if m:
        db.delete(m)


def save(db: Session, user: User, job: Job) -> None:
    if not _mark(db, user.id, job.id, "saved"):
        db.add(WorkerJobMark(worker_id=user.id, job_id=job.id, kind="saved"))
    unhide(db, user, job)  # saving a job brings it back into the feed


def unsave(db: Session, user: User, job: Job) -> None:
    m = _mark(db, user.id, job.id, "saved")
    if m:
        db.delete(m)


def hidden_reason_counts(db: Session) -> dict[str, int]:
    """For the admin KPIs later: how many hides per reason (None = no reason given)."""
    out: dict[str, int] = defaultdict(int)
    for (r,) in db.execute(select(WorkerJobMark.reason).where(WorkerJobMark.kind == "hidden")):
        out[r or "none"] += 1
    return dict(out)


# ---------------------------------------------------------------- "best for you"
def match_score(*, distance_km: float | None, radius_km: float, urgent: bool, est_pay_inr: float | None,
                min_wage_inr: float | None, cust: dict | None) -> int:
    """0..100: nearness 40 + urgency 15 + fair pay 20 + customer 25.
    Fair pay = how far the market median sits above the legal minimum wage (a job priced near the floor scores low)."""
    near = 40 * max(0.0, 1 - distance_km / radius_km) if distance_km is not None else 20.0
    urg = 15.0 if urgent else 0.0
    pay = 10.0
    if est_pay_inr and min_wage_inr:
        pay = 20 * max(0.0, min(1.0, (est_pay_inr / min_wage_inr - 1) / 1.5))
    c = 12.0
    if cust:
        if cust.get("rating") is not None:
            c = 25 * (float(cust["rating"]) / 5)
        if cust.get("pay") == "on_time":
            c = min(25.0, c + 5)
        if cust.get("risk"):
            c = max(0.0, c - 10)
    return int(round(max(0.0, min(100.0, near + urg + pay + c))))


# ---------------------------------------------------------------- earnings insights
def week_start(d: date) -> date:
    return d - timedelta(days=d.weekday())  # Monday


def insights(db: Session, user: User) -> dict:
    today = trust.now().astimezone(trust.IST).date()
    this_ws = week_start(today)
    starts = [this_ws - timedelta(days=7 * i) for i in range(WEEKS - 1, -1, -1)]
    rows = db.execute(select(Payment, Assignment).join(Assignment, Assignment.id == Payment.assignment_id)
                      .where(Assignment.worker_id == user.id,
                             Payment.escrow_state.in_([EscrowState.released, EscrowState.split]))).all()
    weeks = {s: 0.0 for s in starts}
    by_trade: dict[str, float] = defaultdict(float)
    by_loc: dict[str, float] = defaultdict(float)
    days: set[date] = set()
    history = []
    for p, a in rows:
        when = (p.released_at or a.completed_at or p.created_at).astimezone(trust.IST)
        amt = p.worker_payout_paise / 100
        ws = week_start(when.date())
        if ws in weeks:
            weeks[ws] += amt
            days.add(when.date())
            trades = sorted({wi.trade.value for wi in a.job.work_items})
            for tr in trades[:1]:
                by_trade[tr] += amt
            if a.job.locality:
                by_loc[a.job.locality] += amt
        rating = db.scalar(select(Rating.overall).where(Rating.assignment_id == a.id,
                                                        Rating.direction == RatingDirection.customer_to_worker,
                                                        Rating.is_auto.is_(False)))
        cust = db.get(User, a.job.customer_id)
        history.append({"assignment_id": str(a.id), "job_id": str(a.job_id), "customer_name": (cust.name or "").split(" ")[0] if cust else "",
                        "date": when.date().isoformat(), "month": when.strftime("%Y-%m"), "amount_inr": amt,
                        "rating": round(float(rating), 1) if rating is not None else None,
                        "locality": a.job.locality, "trades": sorted({wi.trade.value for wi in a.job.work_items})})
    # days actually worked in the 8 weeks: attendance days where there are any, else the day the job was paid
    att = db.scalars(select(Attendance.checkin_at).join(Assignment, Assignment.id == Attendance.assignment_id)
                     .where(Assignment.worker_id == user.id))
    att_days = {c.astimezone(trust.IST).date() for c in att if week_start(c.astimezone(trust.IST).date()) in weeks}
    worked = att_days | days
    total8 = sum(weeks.values())
    this_w, last_w = weeks[starts[-1]], weeks[starts[-2]]
    history.sort(key=lambda h: h["date"], reverse=True)

    def best(m: dict[str, float]):
        if not m:
            return None
        k = max(m, key=lambda x: (m[x], x))
        return k, m[k]
    bt, bl = best(by_trade), best(by_loc)
    return {"weeks": [{"start": s.isoformat(), "total_inr": weeks[s]} for s in starts],
            "this_week_inr": this_w, "last_week_inr": last_w,
            "change_pct": round((this_w - last_w) / last_w * 100) if last_w > 0 else None,
            "days_worked": len(worked), "total_8w_inr": total8,
            "avg_per_day_inr": round(total8 / len(worked)) if worked else 0,
            "best_trade": {"code": bt[0], "total_inr": bt[1]} if bt else None,
            "best_locality": {"name": bl[0], "total_inr": bl[1]} if bl else None,
            "history": history}
