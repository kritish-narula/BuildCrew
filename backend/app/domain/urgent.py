"""Urgent / same-day jobs ("within 2 hours").

* The customer ticks "Urgent" on the schedule step: job.urgent = True, scheduled_for = now and `urgent_until`
  = now + URGENT_WINDOW_MINUTES. Only workers who are online AND within URGENT_RADIUS_KM hear about it.
* Quotes on an urgent job expire after URGENT_QUOTE_TTL_MINUTES (`Bid.expires_at`).
* The URGENT_FEE is added to the customer's payment (Payment.urgent_fee_paise, included in amount_paise and in the
  platform fee). If nobody is hired inside the window the job FALLS BACK to a normal job (`sweep`): the urgent
  flag is cleared, the fee is no longer charged (nothing was ever charged), and if a fee had been paid it is
  refunded together with the hire (the existing full-refund path). Mirrored in `mobile/lib/core/demo_api.dart`.
"""
from datetime import datetime, timedelta, timezone

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..audit import audit
from ..config import get_settings
from ..enums import BidStatus, JobStatus
from ..models import Bid, Job
from .notify import notify

now = lambda: datetime.now(timezone.utc)  # noqa: E731


def window() -> timedelta:
    return timedelta(minutes=get_settings().urgent_window_minutes)


def quote_expiry() -> datetime:
    return now() + timedelta(minutes=get_settings().urgent_quote_ttl_minutes)


def is_live(job: Job) -> bool:
    """Urgent and still inside its window."""
    return bool(job.urgent and job.urgent_until and now() < job.urgent_until)


def fee_for(job: Job) -> int:
    """Urgent fee (paise) charged if the customer pays for a hire on this job right now."""
    return get_settings().urgent_fee_paise if is_live(job) else 0


def lapse(db: Session, job: Job, *, reason: str = "window_over") -> None:
    job.urgent = False
    job.urgent_lapsed_at = now()
    for b in db.scalars(select(Bid).where(Bid.job_id == job.id, Bid.status == BidStatus.pending)):
        b.expires_at = None  # the job is a normal one again: quotes already in stay valid
    audit(db, actor_id=None, action="job.urgent_lapsed", entity="job", entity_id=job.id, reason=reason,
          fee_waived=get_settings().urgent_fee_inr)
    notify(db, job.customer_id, "urgent_lapsed", job_id=job.id, fee=get_settings().urgent_fee_inr)


def sweep(db: Session) -> int:
    """Lazy sweep (called by the job lists): urgent jobs nobody was hired for inside the window fall back to normal."""
    n = 0
    q = select(Job).where(Job.urgent.is_(True), Job.urgent_until <= now(), Job.status.in_([JobStatus.open, JobStatus.bidding]))
    for job in db.scalars(q):
        lapse(db, job)
        n += 1
    # hired in time (or later released): the urgent window is simply over, the badge goes away
    for job in db.scalars(select(Job).where(Job.urgent.is_(True), Job.urgent_until <= now(),
                                             Job.status.notin_([JobStatus.open, JobStatus.bidding]))):
        job.urgent = False
    return n


def quote_expired(bid: Bid) -> bool:
    return bool(bid.expires_at and now() >= bid.expires_at)
