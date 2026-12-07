"""Launch offers on the PLATFORM FEE (never on the worker's money). One per phone number (= account) AND per device id
(the same install-id guard the referral programme uses: another account on the same phone cannot take it again).

  first_booking    : the customer's first booking - platform fee waived up to Rs 50 in TOTAL (a team booking shares it).
  second_booking   : a second booking within 30 days of the first PAID booking - Rs 25 off the platform fee (per booking).
  contractor_trial : contractors - platform fees waived on team hires for 7 days from their first team hire.

Offers never stack with a referral discount: the caller applies whichever is larger (flows.accept_bid).
Mirrored in `mobile/lib/core/money.dart` (MoneyRules.bestOffer) + DemoApi.
"""
from __future__ import annotations

from datetime import datetime, timedelta, timezone

from sqlalchemy import func, select
from sqlalchemy.orm import Session

from ..config import get_settings
from ..enums import EscrowState
from ..models import Assignment, Job, Payment, User, WalletTxn

LIVE = (EscrowState.created, EscrowState.held, EscrowState.released, EscrowState.split)  # a booking that still stands
PAID = (EscrowState.held, EscrowState.released, EscrowState.split)
now = lambda: datetime.now(timezone.utc)  # noqa: E731


def _device_peers(db: Session, user: User) -> list:
    if not user.device_id:
        return []
    return list(db.scalars(select(User.id).where(User.device_id == user.device_id, User.id != user.id)))


def _payments(db: Session, user_ids: list, states=LIVE, exclude_payment_id=None):
    q = (select(Payment, Job).join(Assignment, Assignment.id == Payment.assignment_id).join(Job, Job.id == Assignment.job_id)
         .where(Job.customer_id.in_(user_ids), Payment.escrow_state.in_(states)))
    if exclude_payment_id is not None:
        q = q.where(Payment.id != exclude_payment_id)
    return db.execute(q).all()


def _used_on_job(rows, job_id, code: str | None) -> int:
    """Offer money already given on this booking (code=None: any offer - e.g. a contractor trial counts against the
    first-booking cap, so offers never pile up on one booking)."""
    return sum(p.offer_discount_paise for p, j in rows if j.id == job_id and (code is None or p.offer_code == code))


def first_booking(db: Session, customer: User, job: Job, *, exclude_payment_id=None) -> int:
    """Rs cap left for this booking (0 = not eligible)."""
    cap = get_settings().offer_first_booking_cap_inr * 100
    mine = _payments(db, [customer.id], exclude_payment_id=exclude_payment_id)
    if any(j.id != job.id for _, j in mine):
        return 0  # another booking exists: this is not the first
    if db.scalar(select(WalletTxn.id).where(WalletTxn.user_id == customer.id, WalletTxn.kind == "hire_fee",
                                            WalletTxn.job_id != job.id).limit(1)):
        return 0
    peers = _device_peers(db, customer)
    if peers and any(p.offer_code == "first_booking" for p, _ in _payments(db, peers)):
        return 0  # this phone (device) already had its first-booking offer on another account
    return max(0, cap - _used_on_job(mine, job.id, None))


def second_booking(db: Session, customer: User, job: Job, *, exclude_payment_id=None) -> int:
    s = get_settings()
    amount = s.offer_second_booking_inr * 100
    paid = _payments(db, [customer.id], states=PAID, exclude_payment_id=exclude_payment_id)
    other_jobs = {j.id for _, j in paid if j.id != job.id}
    if len(other_jobs) != 1:
        return 0  # needs exactly one earlier paid booking
    first_paid = min((p.paid_at or p.created_at) for p, j in paid if j.id != job.id)
    if now() > first_paid + timedelta(days=s.offer_second_booking_days):
        return 0
    live = _payments(db, [customer.id], exclude_payment_id=exclude_payment_id)
    if any(p.offer_code == "second_booking" and j.id != job.id for p, j in live):
        return 0
    peers = _device_peers(db, customer)
    if peers and any(p.offer_code == "second_booking" for p, _ in _payments(db, peers)):
        return 0
    return max(0, amount - _used_on_job(live, job.id, "second_booking"))


def trial_start(db: Session, customer: User) -> datetime | None:
    """When this contractor's (or this device's) first team hire happened. None = no team hire yet."""
    ids = [customer.id, *_device_peers(db, customer)]
    t1 = db.scalar(select(func.min(Payment.created_at)).join(Assignment, Assignment.id == Payment.assignment_id)
                   .join(Job, Job.id == Assignment.job_id).where(Job.customer_id.in_(ids), Job.kind == "team"))
    t2 = db.scalar(select(func.min(WalletTxn.created_at)).where(WalletTxn.user_id.in_(ids), WalletTxn.kind == "hire_fee"))
    starts = [t for t in (t1, t2) if t is not None]
    return min(starts) if starts else None


def trial_until(db: Session, customer: User) -> datetime | None:
    start = trial_start(db, customer)
    return start + timedelta(days=get_settings().contractor_trial_days) if start else None


def is_contractor(customer: User) -> bool:
    cp = customer.customer_profile
    return bool(cp and cp.type.value == "contractor")


def contractor_trial(db: Session, customer: User, job: Job) -> bool:
    if job.kind != "team" or not is_contractor(customer):
        return False
    until = trial_until(db, customer)
    return until is None or now() < until  # no hire yet: this hire starts the 7 days


def best(db: Session, customer: User, job: Job, base_fee_paise: int, *, exclude_payment_id=None) -> tuple[str | None, int]:
    """The best launch offer for this hire's fee -> (code, paise off the fee, <= base fee)."""
    if base_fee_paise <= 0:
        return None, 0
    cands = []
    if contractor_trial(db, customer, job):
        cands.append(("contractor_trial", base_fee_paise))
    cands.append(("first_booking", min(base_fee_paise, first_booking(db, customer, job, exclude_payment_id=exclude_payment_id))))
    cands.append(("second_booking", min(base_fee_paise, second_booking(db, customer, job, exclude_payment_id=exclude_payment_id))))
    code, amount = max(cands, key=lambda c: c[1])  # first max wins on ties: trial > first > second
    return (code, amount) if amount > 0 else (None, 0)


def home_banner(db: Session, customer: User) -> dict:
    """Customer Home: "First booking: no platform fee" until it is used; contractor trial days left."""
    s = get_settings()
    mine = _payments(db, [customer.id])
    first_open = not mine and not db.scalar(select(WalletTxn.id).where(WalletTxn.user_id == customer.id,
                                                                     WalletTxn.kind == "hire_fee").limit(1))
    peers = _device_peers(db, customer)
    if first_open and peers and any(p.offer_code == "first_booking" for p, _ in _payments(db, peers)):
        first_open = False
    out = {"first_booking": first_open, "first_booking_cap_inr": s.offer_first_booking_cap_inr,
           "second_booking_inr": s.offer_second_booking_inr, "contractor_trial_days": s.contractor_trial_days,
           "contractor_trial_until": None}
    if is_contractor(customer):
        until = trial_until(db, customer)
        out["contractor_trial_until"] = until.isoformat() if until else None
        out["contractor_trial_active"] = until is None or now() < until
    return out
