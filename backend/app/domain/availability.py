"""Worker availability calendar.

Default for every day: available Monday-Saturday, Sunday = rest day (shown busy, NOT penalised in matching).
A worker overrides single days (available -> half_am -> half_pm -> busy); a hire books its day(s) busy
(`source="job"`, rebuilt from the active assignments, so it can never go stale). The online switch still wins
for "now": an online worker is available today unless a hire booked it.
Mirrored in `mobile/lib/core/availability.dart` (+ DemoApi) - keep both in sync.
"""
from __future__ import annotations

from datetime import date, datetime, timedelta, timezone

from sqlalchemy import delete, select
from sqlalchemy.orm import Session

from ..enums import JobStatus
from ..errors import AppError
from ..models import Assignment, Job, User, WorkerAvailability

IST = timezone(timedelta(hours=5, minutes=30))
STATES = ("available", "half_am", "half_pm", "busy")
CYCLE = {"available": "half_am", "half_am": "half_pm", "half_pm": "busy", "busy": "available"}
BUSY_PENALTY, HALF_PENALTY = 15, 5  # points off the best-match score for a job on that day


def today() -> date:
    return datetime.now(IST).date()


def default_state(d: date) -> str:
    return "busy" if d.weekday() == 6 else "available"


def is_free(state: str) -> bool:
    return state != "busy"


def job_day(job: Job) -> date:
    return job.scheduled_for.astimezone(IST).date() if job.scheduled_for else job.start_date


def states(db: Session, worker: User, start: date | None = None, days: int = 14) -> list[dict]:
    """[{day, state, source, default}] for `days` days from `start`."""
    start = start or today()
    end = start + timedelta(days=days - 1)
    rows = {r.day: r for r in db.scalars(select(WorkerAvailability).where(
        WorkerAvailability.worker_id == worker.id, WorkerAvailability.day >= start, WorkerAvailability.day <= end))}
    online = bool(worker.worker_profile and worker.worker_profile.is_online)
    out = []
    for i in range(days):
        d = start + timedelta(days=i)
        r = rows.get(d)
        state, source = (r.state, r.source) if r else (default_state(d), "default")
        if d == today() and online and source != "job":
            state = "available"  # "I'm online now" overrides today's plan
        out.append({"day": d.isoformat(), "state": state, "source": source, "default": r is None})
    return out


def state_on(db: Session, worker: User, d: date) -> str:
    return states(db, worker, d, 1)[0]["state"]


def explicit_state_on(db: Session, worker_id, d: date) -> str | None:
    """Only a day the worker marked or a hire booked (the Sunday default is not an explicit 'busy')."""
    r = db.scalar(select(WorkerAvailability).where(WorkerAvailability.worker_id == worker_id, WorkerAvailability.day == d))
    return r.state if r else None


def compact(db: Session, worker: User) -> dict[str, str]:
    """{iso day: state} for the next 14 days, for worker cards."""
    return {x["day"]: x["state"] for x in states(db, worker, None, get_horizon())}


def get_horizon() -> int:
    from ..config import get_settings
    return get_settings().availability_horizon_days


def set_days(db: Session, worker: User, items: list[tuple[date, str]]) -> None:
    """Worker edits. Booked days (a hire) can't be changed; marking a day back to its default state removes the row."""
    t = today()
    last = t + timedelta(days=get_horizon() - 1)
    for d, state in items:
        if state not in STATES:
            raise AppError("err.validation", 422)
        if d < t or d > last:
            raise AppError("err.avail_range", 422, days=get_horizon())
    for d, state in items:
        row = db.scalar(select(WorkerAvailability).where(WorkerAvailability.worker_id == worker.id, WorkerAvailability.day == d))
        if row and row.source == "job":
            raise AppError("err.day_booked", 409)
        if state == default_state(d):
            if row:
                db.delete(row)
        elif row:
            row.state = state
        else:
            db.add(WorkerAvailability(worker_id=worker.id, day=d, state=state, source="manual"))
    db.flush()


def assignment_days(a: Assignment) -> list[date]:
    start = job_day(a.job)
    n = a.days_planned if a.work_item_id else 1
    return [start + timedelta(days=i) for i in range(max(1, n))]


def refresh_hired_days(db: Session, worker_id) -> None:
    """Rebuild this worker's 'booked by a hire' days from his ACTIVE assignments (future days only)."""
    t = today()
    db.execute(delete(WorkerAvailability).where(WorkerAvailability.worker_id == worker_id, WorkerAvailability.source == "job"))
    db.flush()
    active = db.scalars(select(Assignment).join(Job, Job.id == Assignment.job_id).where(
        Assignment.worker_id == worker_id, Assignment.released_at.is_(None), Assignment.kind == "job",
        Job.status.in_([JobStatus.assigned, JobStatus.in_progress]))).all()
    booked: dict[date, Assignment] = {}
    for a in active:
        for d in assignment_days(a):
            if d >= t:
                booked.setdefault(d, a)
    for d, a in booked.items():
        existing = db.scalar(select(WorkerAvailability).where(WorkerAvailability.worker_id == worker_id, WorkerAvailability.day == d))
        if existing:
            existing.state, existing.source, existing.assignment_id = "busy", "job", a.id
        else:
            db.add(WorkerAvailability(worker_id=worker_id, day=d, state="busy", source="job", assignment_id=a.id))
    db.flush()


def schedule_adjustment(explicit_state: str | None) -> tuple[int, str | None]:
    """(points to subtract from the match score, flag) for a job on a day the worker marked. Pure."""
    if explicit_state == "busy":
        return -BUSY_PENALTY, "busy_on_day"
    if explicit_state in ("half_am", "half_pm"):
        return -HALF_PENALTY, "half_day"
    return 0, None
