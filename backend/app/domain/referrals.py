"""Referrals: invite a friend with your code; rewards come AFTER the friend's first completed job.

worker -> worker  : both get Rs 50 added to their earnings (WalletCredit worker_referral, counted as released money).
customer -> customer: the new customer gets Rs 100 off the first job (platform absorbs it, shown as "Referral discount"
                    at payment); the referrer gets Rs 100 off their next job once the friend's first job is completed.
Guards: no self-referral, a device can be referred once and never by its own owner, a code can be applied once per user,
at most `referral_max_rewards` paid referrals per referrer. Mirrored in `mobile/lib/core/referral.dart` + DemoApi.
"""
from __future__ import annotations

import random
import re
from datetime import datetime, timezone

from sqlalchemy import func, select
from sqlalchemy.orm import Session

from ..audit import audit
from ..config import get_settings
from ..enums import JobStatus, Role
from ..errors import AppError
from ..models import Assignment, Job, Payment, Referral, User, WalletCredit
from .notify import notify

now = lambda: datetime.now(timezone.utc)  # noqa: E731
WORKER_KIND, CUSTOMER_KIND, DISCOUNT_KIND = "worker_referral", "customer_referral", "new_customer_discount"
CODE_RE = re.compile(r"^[A-Z0-9]{4,16}$")


def _rupees(key: str) -> int:
    return getattr(get_settings(), key) * 100


def rules(role: str) -> dict:
    s = get_settings()
    if role == "worker":
        return {"referrer_inr": s.referral_worker_reward_inr, "referee_inr": s.referral_worker_reward_inr, "kind": "earnings"}
    return {"referrer_inr": s.referral_customer_credit_inr, "referee_inr": s.referral_customer_discount_inr, "kind": "job_discount"}


# ------------------------------------------------------------------ code
def code_for(db: Session, user: User) -> str:
    """NAME + 2 digits (RAMESH42). Created on first use, unique, never changes."""
    if user.referral_code:
        return user.referral_code
    base = re.sub(r"[^A-Z]", "", (user.name or "").split(" ")[0].upper())[:6] or ("WORKER" if user.role == Role.worker else "BUILD")
    for width in (2, 3, 4):
        for _ in range(30):
            cand = f"{base}{random.randint(10 ** (width - 1), 10 ** width - 1)}"
            if not db.scalar(select(User.id).where(User.referral_code == cand)):
                user.referral_code = cand
                db.flush()
                return cand
    raise AppError("err.internal", 500)


def link(code: str) -> str:
    return f"{get_settings().referral_link_base}/{code}"


# ------------------------------------------------------------------ apply a code
def _has_done_work(db: Session, user: User) -> bool:
    if user.role == Role.worker:
        return bool(user.worker_profile and user.worker_profile.completed_jobs > 0) or bool(
            db.scalar(select(Assignment.id).where(Assignment.worker_id == user.id).limit(1)))
    return bool(db.scalar(select(Job.id).where(Job.customer_id == user.id, Job.status.notin_([JobStatus.open, JobStatus.bidding, JobStatus.cancelled])).limit(1)))


def apply_code(db: Session, referee: User, raw_code: str, device_id: str | None = None) -> Referral:
    code = (raw_code or "").strip().upper()
    if not CODE_RE.match(code):
        raise AppError("err.referral_invalid", 404)
    referrer = db.scalar(select(User).where(User.referral_code == code))
    if not referrer:
        raise AppError("err.referral_invalid", 404)
    if referrer.id == referee.id or referrer.phone == referee.phone:
        raise AppError("err.referral_self", 409)
    if referrer.role != referee.role:
        raise AppError("err.referral_role", 409, role=referrer.role.value)
    if db.scalar(select(Referral.id).where(Referral.referee_id == referee.id)):
        raise AppError("err.referral_already", 409)
    if _has_done_work(db, referee):
        raise AppError("err.referral_too_late", 409)
    device = (device_id or "").strip()[:64] or None
    if device and (referrer.device_id == device or db.scalar(select(Referral.id).where(Referral.referee_device == device))):
        raise AppError("err.referral_device", 409)
    if device and not referee.device_id:
        referee.device_id = device
    role = referee.role.value
    ref = Referral(referrer_id=referrer.id, referee_id=referee.id, code=code, role=role, referee_device=device)
    db.add(ref)
    db.flush()
    if role == "customer":  # the new customer's discount is theirs from the start (used on the first job)
        db.add(WalletCredit(user_id=referee.id, kind=DISCOUNT_KIND, amount_paise=_rupees("referral_customer_discount_inr"),
                            referral_id=ref.id))
    audit(db, actor_id=referee.id, action="referral.joined", entity="referral", entity_id=ref.id, referrer=str(referrer.id))
    return ref


# ------------------------------------------------------------------ rewards
def paid_count(db: Session, referrer_id) -> int:
    return db.scalar(select(func.count()).select_from(Referral).where(
        Referral.referrer_id == referrer_id, Referral.status == "reward_paid", Referral.referrer_reward_paise > 0)) or 0


def on_first_job_done(db: Session, user_id) -> Referral | None:
    """Call when `user_id`'s payment was released (a completed job). Pays the referral once, on the first job."""
    ref = db.scalar(select(Referral).where(Referral.referee_id == user_id, Referral.status == "joined"))
    if not ref:
        return None
    s = get_settings()
    ref.first_job_at = now()
    ref.status = "first_job_done"
    capped = paid_count(db, ref.referrer_id) >= s.referral_max_rewards
    if ref.role == "worker":
        amount = s.referral_worker_reward_inr * 100
        ref.referee_reward_paise = amount
        db.add(WalletCredit(user_id=ref.referee_id, kind=WORKER_KIND, amount_paise=amount, referral_id=ref.id))
        notify(db, ref.referee_id, "referral_reward", amount=round(amount / 100))
        if not capped:
            ref.referrer_reward_paise = amount
            db.add(WalletCredit(user_id=ref.referrer_id, kind=WORKER_KIND, amount_paise=amount, referral_id=ref.id))
            notify(db, ref.referrer_id, "referral_reward", amount=round(amount / 100))
    else:
        ref.referee_reward_paise = s.referral_customer_discount_inr * 100  # already given as the first-job discount
        if not capped:
            amount = s.referral_customer_credit_inr * 100
            ref.referrer_reward_paise = amount
            db.add(WalletCredit(user_id=ref.referrer_id, kind=CUSTOMER_KIND, amount_paise=amount, referral_id=ref.id))
            notify(db, ref.referrer_id, "referral_reward", amount=round(amount / 100))
    ref.status, ref.rewarded_at = "reward_paid", now()
    audit(db, actor_id=None, action="referral.rewarded", entity="referral", entity_id=ref.id,
          referrer_paise=ref.referrer_reward_paise, referee_paise=ref.referee_reward_paise, capped=capped)
    db.flush()
    return ref


def worker_credit_paise(db: Session, worker_id) -> int:
    return int(db.scalar(select(func.coalesce(func.sum(WalletCredit.amount_paise), 0)).where(
        WalletCredit.user_id == worker_id, WalletCredit.kind == WORKER_KIND)) or 0)


# ------------------------------------------------------------------ job discount (customers)
def available_credits(db: Session, customer_id) -> list[WalletCredit]:
    return list(db.scalars(select(WalletCredit).where(
        WalletCredit.user_id == customer_id, WalletCredit.kind.in_([DISCOUNT_KIND, CUSTOMER_KIND]),
        WalletCredit.payment_id.is_(None)).order_by(WalletCredit.created_at)))


def pending_credit_paise(db: Session, customer_id) -> int:
    return sum(c.amount_paise for c in available_credits(db, customer_id))


def discount_for(db: Session, customer_id, quote_paise: int) -> tuple[int, WalletCredit | None]:
    """One credit per job, oldest first, never more than the quote itself."""
    credits = available_credits(db, customer_id)
    if not credits:
        return 0, None
    c = credits[0]
    return min(c.amount_paise, max(0, quote_paise)), c


def reserve(credit: WalletCredit, payment: Payment) -> None:
    credit.payment_id = payment.id


def free_credit(db: Session, assignment: Assignment) -> None:
    """The hire ended before the work: the credit is the customer's again."""
    p = db.scalar(select(Payment).where(Payment.assignment_id == assignment.id))
    if not p:
        return
    for c in db.scalars(select(WalletCredit).where(WalletCredit.payment_id == p.id)):
        c.payment_id = None


# ------------------------------------------------------------------ screen data
def view(db: Session, user: User) -> dict:
    code = code_for(db, user)
    role = user.role.value
    rows = db.execute(select(Referral, User).join(User, User.id == Referral.referee_id)
                      .where(Referral.referrer_id == user.id).order_by(Referral.created_at.desc())).all()
    items = [{"name": u.name or "—", "status": r.status, "reward_inr": r.referrer_reward_paise / 100,
              "at": r.created_at.isoformat()} for r, u in rows]
    mine = db.scalar(select(Referral).where(Referral.referee_id == user.id))
    s = get_settings()
    return {"code": code, "link": link(code), "role": role, "rules": rules(role), "max_rewards": s.referral_max_rewards,
            "invited": len(items), "joined": sum(1 for i in items if i["status"] == "joined"),
            "first_job_done": sum(1 for i in items if i["status"] == "first_job_done"),
            "rewarded": sum(1 for i in items if i["status"] == "reward_paid"),
            "earned_inr": sum(i["reward_inr"] for i in items) + ((mine.referee_reward_paise / 100) if mine and role == "worker" else 0),
            "pending_credit_inr": pending_credit_paise(db, user.id) / 100 if role == "customer" else 0,
            "referred_by": (db.get(User, mine.referrer_id).name if mine else None),
            "can_apply": bool(not mine and not _has_done_work(db, user)),
            "items": items}
