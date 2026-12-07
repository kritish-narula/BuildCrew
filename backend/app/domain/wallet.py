"""Contractor's prepaid FEE wallet (cash-wage team jobs only). Wages never pass through it; only BuildCrew's platform
fees (+18% GST) are debited: the hire fee when a worker is confirmed, the per-day fee at each later daily check-in.
Top-ups use the existing Razorpay order flow (mock provider: instant success). PAISE integers.
Mirrored in DemoApi (`_mWallet*`)."""
from __future__ import annotations

import uuid
from datetime import date

from sqlalchemy import select
from sqlalchemy.orm import Session

from .. import services
from ..audit import audit
from ..config import get_settings
from ..errors import AppError
from ..models import Assignment, FeeWallet, Job, User, WalletTxn
from . import fees

TOPUP_CHIPS_INR = (500, 1000, 2000)


def get(db: Session, user: User, *, lock: bool = False) -> FeeWallet:
    q = select(FeeWallet).where(FeeWallet.user_id == user.id)
    w = db.scalar(q.with_for_update() if lock else q)
    if w is None:
        w = FeeWallet(user_id=user.id, balance_paise=0)
        db.add(w)
        db.flush()
    return w


def balance(db: Session, user: User) -> int:
    w = db.scalar(select(FeeWallet).where(FeeWallet.user_id == user.id))
    return int(w.balance_paise) if w else 0


def fee_with_gst(fee_paise: int) -> tuple[int, int]:
    gst = fees.pct_of(fee_paise, get_settings().gst_rate_pct)
    return fee_paise, gst


def can_pay(db: Session, user: User, amount_paise: int) -> bool:
    return balance(db, user) >= amount_paise


def low_error(db: Session, user: User, need_paise: int) -> AppError:
    return AppError("err.wallet_low", 409, need=round(need_paise / 100, 2), balance=round(balance(db, user) / 100, 2))


def debit(db: Session, user: User, kind: str, fee_paise: int, *, job: Job, assignment: Assignment | None, day: date | None = None,
          offer_code: str | None = None, offer_paise: int = 0, allow_negative: bool = False) -> WalletTxn:
    """One fee debit (fee + GST). Idempotent per (assignment, kind, day). Raises err.wallet_low if the balance is short."""
    if assignment is not None:
        dup = db.scalar(select(WalletTxn).where(WalletTxn.assignment_id == assignment.id, WalletTxn.kind == kind,
                                                WalletTxn.day == day if day is not None else WalletTxn.day.is_(None)))
        if dup:
            return dup
    fee, gst = fee_with_gst(max(0, fee_paise))
    w = get(db, user, lock=True)
    if fee + gst > w.balance_paise and not allow_negative:
        raise low_error(db, user, fee + gst)
    w.balance_paise -= fee + gst
    db.flush()
    t = WalletTxn(user_id=user.id, kind=kind, amount_paise=-(fee + gst), fee_paise=fee, gst_paise=gst, offer_code=offer_code,
                  offer_paise=offer_paise, job_id=job.id, assignment_id=assignment.id if assignment else None, day=day)
    db.add(t)
    db.flush()
    audit(db, actor_id=user.id, action=f"wallet.{kind}", entity="wallet", entity_id=user.id, fee=fee, gst=gst,
          offer=offer_paise, balance=w.balance_paise)
    return t


def topup(db: Session, user: User, amount_inr: int) -> dict:
    """Start a top-up. Mock provider: credited at once. Live Razorpay: a pending txn + Checkout params (confirm_topup)."""
    s = get_settings()
    if not s.wallet_topup_min_inr <= amount_inr <= s.wallet_topup_max_inr:
        raise AppError("err.wallet_topup_range", 422, min=s.wallet_topup_min_inr, max=s.wallet_topup_max_inr)
    amount = amount_inr * 100
    pay = services.payment()
    order = pay.create_escrow_order(receipt=f"wal_{uuid.uuid4().hex[:20]}", amount_paise=amount, worker_payout_paise=0,
                                    worker_account_id="")
    t = WalletTxn(user_id=user.id, kind="topup", amount_paise=amount, status="pending", ref=order.order_id)
    db.add(t)
    db.flush()
    if pay.live:
        return {"provider": "razorpay", "order_id": order.order_id, "key_id": pay.checkout_key_id(), "amount": amount,
                "currency": "INR", "name": "BuildCrew", "description": "Fee wallet top-up", "txn_id": str(t.id)}
    _credit(db, user, t)
    return {"provider": "mock", **view(db, user)}


def _credit(db: Session, user: User, t: WalletTxn) -> None:
    if t.status == "done":
        return
    w = get(db, user, lock=True)
    w.balance_paise += t.amount_paise
    t.status = "done"
    db.flush()  # the session does not autoflush: make the ledger query see it
    audit(db, actor_id=user.id, action="wallet.topup", entity="wallet", entity_id=user.id, amount=t.amount_paise, balance=w.balance_paise)


def confirm_topup(db: Session, user: User, order_id: str, payment_id: str, signature: str) -> dict:
    t = db.scalar(select(WalletTxn).where(WalletTxn.user_id == user.id, WalletTxn.kind == "topup", WalletTxn.ref == order_id))
    if not t:
        raise AppError("err.not_found", 404)
    if t.status != "done":
        if not services.payment().verify_checkout_signature(order_id, payment_id, signature):
            raise AppError("err.payment_signature", 403)
        _credit(db, user, t)
    return view(db, user)


def txn_view(t: WalletTxn) -> dict:
    return {"id": str(t.id), "kind": t.kind, "amount_inr": t.amount_paise / 100, "fee_inr": t.fee_paise / 100,
            "gst_inr": t.gst_paise / 100, "offer_code": t.offer_code, "offer_inr": t.offer_paise / 100,
            "job_id": str(t.job_id) if t.job_id else None, "assignment_id": str(t.assignment_id) if t.assignment_id else None,
            "day": t.day.isoformat() if t.day else None, "status": t.status, "at": t.created_at.isoformat()}


def view(db: Session, user: User) -> dict:
    s = get_settings()
    rows = db.scalars(select(WalletTxn).where(WalletTxn.user_id == user.id, WalletTxn.status == "done")
                      .order_by(WalletTxn.created_at.desc(), WalletTxn.id).limit(100)).all()
    return {"balance_inr": balance(db, user) / 100, "chips_inr": list(TOPUP_CHIPS_INR), "min_inr": s.wallet_topup_min_inr,
            "max_inr": s.wallet_topup_max_inr, "gst_rate_pct": s.gst_rate_pct,
            "fees_paid_inr": sum(-t.amount_paise for t in rows if t.kind != "topup") / 100,
            "items": [txn_view(t) for t in rows]}
