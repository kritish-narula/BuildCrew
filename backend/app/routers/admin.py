import csv
import io
import uuid
from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, Depends
from fastapi.responses import Response
from pydantic import BaseModel, Field
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from .. import services
from ..audit import audit
from ..db import get_db
from ..domain import refix as refix_flow, balance, bonus, cash, cities, flows, levels, team, trust, wallet
from ..domain.state import transition
from ..enums import BidStatus, DisputeStatus, DocStatus, EscrowState, JobStatus, Role, TicketStatus
from ..errors import AppError
from ..models import (
    Assignment, AssignmentEvent, Attendance, AuditLog, Bid, ChatMessage, Dispute, Job, Notification, Payment, Payout, Rating,
    SupportTicket, User, VisitBonus, WalletTxn, WebhookEvent, WorkerProfile, WorkItem, FeeWallet,
)
from ..security import require
from .views import assignment_view, job_card, payment_view, rating_breakdown, signed, work_item_view, worker_summary

IST = timezone(timedelta(hours=5, minutes=30))


def _opt(obj, name):
    """Optional columns another engineer may add later (urgent flag, urgent fee, referral discount, availability):
    read defensively so the admin keeps working before / after those migrations land."""
    return getattr(obj, name, None)


def _inr(paise):
    return None if paise is None else paise / 100

router = APIRouter(prefix="/admin", tags=["admin"])
A = require(Role.admin)


settled = (EscrowState.released, EscrowState.split)


def _sum(db: Session, col, states) -> int:
    return int(db.scalar(select(func.coalesce(func.sum(col), 0)).where(Payment.escrow_state.in_(states))) or 0)


def _wallet_sum(db: Session, col) -> int:
    return int(db.scalar(select(func.coalesce(func.sum(col), 0)).where(WalletTxn.kind.in_(["hire_fee", "day_fee"]))) or 0)


@router.get("/kpis")
def kpis(user: User = Depends(A), db: Session = Depends(get_db)):
    now = datetime.now(timezone.utc)
    today = now.astimezone(IST).replace(hour=0, minute=0, second=0, microsecond=0)
    week = today - timedelta(days=6)
    active = [JobStatus.open, JobStatus.bidding, JobStatus.assigned, JobStatus.in_progress]
    by_status = dict(db.execute(select(Job.status, func.count()).group_by(Job.status)).all())

    def gmv(since):
        return (db.scalar(select(func.coalesce(func.sum(Payment.amount_paise), 0)).where(
            Payment.escrow_state != EscrowState.created, Payment.paid_at >= since)) or 0) / 100

    # marketplace health over the last 30 days (re-fix visits are not marketplace demand)
    since30 = now - timedelta(days=30)
    refix_jobs = select(Assignment.job_id).where(Assignment.kind == "refix")
    posted = db.scalars(select(Job).where(Job.created_at >= since30, Job.id.not_in(refix_jobs))).all()
    first_bid = dict(db.execute(select(Bid.job_id, func.min(Bid.created_at)).group_by(Bid.job_id)).all())
    gaps = [(first_bid[j.id] - j.created_at).total_seconds() / 60 for j in posted if j.id in first_bid]
    hired = set(db.scalars(select(Assignment.job_id).where(Assignment.kind == "job")).all())
    hire_rate = round(100 * sum(1 for j in posted if j.id in hired) / len(posted)) if posted else 0
    urgent_col = _opt(Job, "is_urgent")
    urgent = db.scalar(select(func.count()).select_from(Job).where(Job.status.in_(active), urgent_col.is_(True))) if urgent_col is not None else 0
    pend = db.execute(select(Payout.status, func.count(), func.coalesce(func.sum(Payout.amount_paise), 0))
                      .where(Payout.status.in_(["processing", "failed"])).group_by(Payout.status)).all()
    pend = {st: (n, int(amt) / 100) for st, n, amt in pend}
    bonus_cost = int(db.scalar(select(func.coalesce(func.sum(VisitBonus.amount_paise), 0)).where(
        VisitBonus.status.in_(["earned", "paid"]))) or 0)
    direct: dict = {}
    for p in db.scalars(select(Payment).where(Payment.scheme == "advance", Payment.escrow_state != EscrowState.created)):
        st = balance.state(p) or "due"
        d = direct.setdefault(st, {"count": 0, "amount_inr": 0.0})
        d["count"] += 1
        d["amount_inr"] += p.balance_paise / 100
    loc = db.execute(select(Job.locality, Job.city, func.count()).where(Job.created_at >= since30)
                     .group_by(Job.locality, Job.city).order_by(func.count().desc()).limit(6)).all()
    return {
        "active_jobs": db.scalar(select(func.count()).select_from(Job).where(Job.status.in_(active))),
        "workers_online": db.scalar(select(func.count()).select_from(WorkerProfile).where(WorkerProfile.is_online)),
        "workers_total": db.scalar(select(func.count()).select_from(WorkerProfile)),
        "bids_today": db.scalar(select(func.count()).select_from(Bid).where(Bid.created_at >= today)),
        "gmv_inr": (db.scalar(select(func.coalesce(func.sum(Payment.amount_paise), 0))
                              .where(Payment.escrow_state != EscrowState.created)) or 0) / 100,
        "in_escrow_inr": (db.scalar(select(func.coalesce(func.sum(Payment.amount_paise), 0))
                                    .where(Payment.escrow_state == EscrowState.held)) or 0) / 100,
        # Revenue = BuildCrew's own fees (platform fee net of offers + visiting fee - workers' visit bonuses + urgent fee + card
        # charges + fee-wallet fees), GST EXCLUDED. GST collected (fee GST + "Govt GST on work") is a liability shown
        # separately, never revenue. Advances held for workers are a liability too.
        "platform_revenue_inr": (_sum(db, Payment.platform_fee_paise + Payment.urgent_fee_paise + Payment.card_charge_paise, settled)
                                 + _wallet_sum(db, WalletTxn.fee_paise) - bonus_cost) / 100,
        "visiting_fees_inr": _sum(db, Payment.visiting_fee_paise, settled) / 100,
        "visit_bonus_cost_inr": bonus_cost / 100,
        "advances_held_inr": (db.scalar(select(func.coalesce(func.sum(Payment.advance_paise), 0)).where(
            Payment.scheme == "advance", Payment.escrow_state == EscrowState.held)) or 0) / 100,
        "direct_balances": direct,
        "balance_disputes_open": db.scalar(select(func.count()).select_from(Dispute).where(
            Dispute.kind == "balance_unpaid", Dispute.status != DisputeStatus.resolved)) or 0,
        "visit_bonus": bonus.admin_summary(db),
        "gst_collected_inr": (_sum(db, Payment.fee_gst_paise + Payment.labour_gst_paise, settled) + _wallet_sum(db, WalletTxn.gst_paise)) / 100,
        "labour_gst_collected_inr": _sum(db, Payment.labour_gst_paise, settled) / 100,
        "fee_gst_collected_inr": (_sum(db, Payment.fee_gst_paise, settled) + _wallet_sum(db, WalletTxn.gst_paise)) / 100,
        "offers_given_inr": (_sum(db, Payment.offer_discount_paise, settled) + _wallet_sum(db, WalletTxn.offer_paise)) / 100,
        "wallet_balances_inr": (db.scalar(select(func.coalesce(func.sum(FeeWallet.balance_paise), 0))) or 0) / 100,
        "cash_complaints_open": db.scalar(select(func.count()).select_from(Dispute).where(
            Dispute.kind == "cash_unpaid", Dispute.status != DisputeStatus.resolved)) or 0,
        "open_disputes": db.scalar(select(func.count()).select_from(Dispute).where(Dispute.status != DisputeStatus.resolved)),
        "pending_bids": db.scalar(select(func.count()).select_from(Bid).where(Bid.status == BidStatus.pending)),
        "kyc_pending": db.scalar(select(func.count()).select_from(WorkerProfile).where(
            (WorkerProfile.aadhaar_status == DocStatus.pending) | (WorkerProfile.pan_status == DocStatus.pending))),
        "police_pending": db.scalar(select(func.count()).select_from(WorkerProfile).where(WorkerProfile.police_status == "pending")),
        "jobs_by_status": {k.value: v for k, v in by_status.items()},
        # ---- v2
        "jobs_today": db.scalar(select(func.count()).select_from(Job).where(Job.created_at >= today)),
        "open_jobs": by_status.get(JobStatus.open, 0) + by_status.get(JobStatus.bidding, 0),
        "urgent_jobs": urgent or 0,
        "avg_first_quote_min": round(sum(gaps) / len(gaps)) if gaps else None,
        "hire_rate_pct": hire_rate,
        "gmv_today_inr": gmv(today),
        "gmv_7d_inr": gmv(week),
        "payouts_pending_count": sum(n for n, _ in pend.values()),
        "payouts_pending_inr": sum(a for _, a in pend.values()),
        "payouts_failed_count": pend.get("failed", (0, 0))[0],
        "top_localities": [{"locality": a, "city": b, "jobs": n} for a, b, n in loc],
    }


@router.get("/map")
def job_map(user: User = Depends(A), db: Session = Depends(get_db)):
    """A1 live map data: active jobs by locality + pins."""
    active = [JobStatus.open, JobStatus.bidding, JobStatus.assigned, JobStatus.in_progress, JobStatus.disputed]
    jobs = db.scalars(select(Job).where(Job.status.in_(active))).all()
    loc: dict[str, int] = {}
    for j in jobs:
        loc[j.locality] = loc.get(j.locality, 0) + 1
    return {"pins": [{"id": str(j.id), "lat": j.location_lat, "lng": j.location_lng, "status": j.status.value,
                      "locality": j.locality, "trades": [wi.trade.value for wi in j.work_items]} for j in jobs],
            "by_locality": sorted(({"locality": k, "count": v} for k, v in loc.items()), key=lambda x: -x["count"])}


# ------------------------------------------------------------------ A2 workers
@router.get("/workers")
def workers(trade: str | None = None, kyc: int | None = None, min_rating: float | None = None, city: str | None = None,
            q: str | None = None, suspended: bool | None = None, user: User = Depends(A), db: Session = Depends(get_db)):
    stmt = select(User).join(WorkerProfile, WorkerProfile.user_id == User.id).where(User.role == Role.worker)
    if trade:
        stmt = stmt.where(WorkerProfile.trades.any(trade))
    if kyc is not None:
        stmt = stmt.where(User.kyc_level == kyc)
    if min_rating is not None:
        stmt = stmt.where(WorkerProfile.overall_rating >= min_rating)
    if city:
        stmt = stmt.where(WorkerProfile.city == city)
    if suspended is not None:
        stmt = stmt.where(WorkerProfile.is_suspended.is_(suspended))
    if q:
        stmt = stmt.where(User.name.ilike(f"%{q}%") | User.phone.like(f"%{q}%"))
    out = []
    for w in db.scalars(stmt.order_by(User.created_at.desc())).all():
        wp = w.worker_profile
        out.append({**worker_summary(db, w), "phone": w.phone, "city": wp.city, "suspended": wp.is_suspended,
                    "strikes": wp.strikes, "online": wp.is_online, "aadhaar": wp.aadhaar_status.value,
                    "pan": wp.pan_status.value, "eshram": bool(wp.eshram_id), "police_status": wp.police_status,
                    "earned_inr": wp.lifetime_earnings_paise / 100, "refix_count": wp.refix_count,
                    "refix_rate": levels.refix_rate(wp.completed_jobs, wp.refix_count),
                    "streak_weeks": levels.streak(db, w.id)["weeks"], "availability": _opt(wp, "availability")})
    return out


@router.get("/workers/{worker_id}")
def worker_detail(worker_id: uuid.UUID, user: User = Depends(A), db: Session = Depends(get_db)):
    """Ops view of one worker: level + streak, warranty re-fix rate, strikes / suspension history, payouts, recent hires."""
    w = db.get(User, worker_id)
    if not w or not w.worker_profile:
        raise AppError("err.not_found", 404)
    wp = w.worker_profile
    bal = flows.worker_balance(db, w.id)
    trust.settle_payouts(db, w.id)
    hist = db.scalars(select(AuditLog).where(AuditLog.entity == "user", AuditLog.entity_id == str(w.id),
                                             AuditLog.action.in_(["worker.suspended", "worker.reinstated", "worker.auto_suspended"]))
                      .order_by(AuditLog.created_at.desc()).limit(20)).all()
    pays = db.scalars(select(Payout).where(Payout.worker_id == w.id).order_by(Payout.created_at.desc()).limit(10)).all()
    hires = db.scalars(select(Assignment).where(Assignment.worker_id == w.id).order_by(Assignment.id.desc()).limit(15)).all()
    out = {**worker_summary(db, w), "phone": w.phone, "city": wp.city, "suspended": wp.is_suspended, "strikes": wp.strikes,
           "online": wp.is_online, "police_status": wp.police_status, "earned_inr": wp.lifetime_earnings_paise / 100,
           "level_card": levels.level_view(wp), "streak": levels.streak(db, w.id),
           "warranty": trust.worker_warranty_record(db, wp), "availability": _opt(wp, "availability"),
           "balance": {k.replace("_paise", "_inr"): v / 100 for k, v in bal.items()},
           "suspension_history": [{"action": r.action, "at": r.created_at.isoformat(), "reason": (r.meta or {}).get("reason")} for r in hist],
           "payouts": [_payout_row(db, p) for p in pays],
           "hires": [{"assignment_id": str(a.id), "job_id": str(a.job_id), "kind": a.kind, "locality": a.job.locality,
                      "started_at": a.started_at.isoformat() if a.started_at else None,
                      "completed_at": a.completed_at.isoformat() if a.completed_at else None,
                      "released_at": a.released_at.isoformat() if a.released_at else None,
                      "release_reason": a.release_reason} for a in hires]}
    db.commit()
    return out


@router.get("/kyc-queue")
def kyc_queue(user: User = Depends(A), db: Session = Depends(get_db)):
    rows = db.scalars(select(User).join(WorkerProfile, WorkerProfile.user_id == User.id).where(
        (WorkerProfile.aadhaar_status == DocStatus.pending) | (WorkerProfile.pan_status == DocStatus.pending))).all()
    return [{**worker_summary(db, w), "phone": w.phone, "doc_type": w.worker_profile.kyc_doc_type or "aadhaar",
             "doc_url": signed(w.worker_profile.kyc_doc_key) or signed(w.worker_profile.selfie_url),
             "earned_inr": w.worker_profile.lifetime_earnings_paise / 100} for w in rows]


class KycDecision(BaseModel):
    approve: bool
    note: str | None = Field(default=None, max_length=300)


@router.post("/workers/{worker_id}/kyc")
def kyc_decide(worker_id: uuid.UUID, body: KycDecision, user: User = Depends(A), db: Session = Depends(get_db)):
    w = db.get(User, worker_id)
    if not w or not w.worker_profile:
        raise AppError("err.not_found", 404)
    wp = w.worker_profile
    doc = wp.kyc_doc_type or ("aadhaar" if wp.aadhaar_status == DocStatus.pending else "pan")
    setattr(wp, f"{doc}_status", DocStatus.approved if body.approve else DocStatus.rejected)
    wp.kyc_note = None if body.approve else (body.note or "Document not clear")
    if body.approve:
        w.kyc_level = 2
    audit(db, actor_id=user.id, action="kyc.approved" if body.approve else "kyc.rejected", entity="user",
          entity_id=w.id, doc=doc, note=body.note)
    db.commit()
    return {"kyc_level": w.kyc_level}


@router.get("/police-queue")
def police_queue(status: str = "pending", user: User = Depends(A), db: Session = Depends(get_db)):
    """Police-verification requests (pending by default; status=all for history)."""
    q = select(User).join(WorkerProfile, WorkerProfile.user_id == User.id).where(User.role == Role.worker)
    q = q.where(WorkerProfile.police_status != "none") if status == "all" else q.where(WorkerProfile.police_status == status)
    rows = db.scalars(q.order_by(WorkerProfile.police_requested_at)).all()
    return [{**worker_summary(db, w), "phone": w.phone, "city": w.worker_profile.city, "police_status": w.worker_profile.police_status,
             "requested_at": w.worker_profile.police_requested_at.isoformat() if w.worker_profile.police_requested_at else None,
             "note": w.worker_profile.police_note, "kyc_level": w.kyc_level,
             "earned_inr": w.worker_profile.lifetime_earnings_paise / 100} for w in rows]


@router.post("/workers/{worker_id}/police")
def police_decide(worker_id: uuid.UUID, body: KycDecision, user: User = Depends(A), db: Session = Depends(get_db)):
    w = db.get(User, worker_id)
    if not w or not w.worker_profile:
        raise AppError("err.not_found", 404)
    out = trust.decide_police(db, user, w, body.approve, body.note)
    db.commit()
    return out


class SuspendIn(BaseModel):
    suspend: bool
    reason: str = Field(default="", max_length=300)


@router.post("/workers/{worker_id}/suspend")
def suspend(worker_id: uuid.UUID, body: SuspendIn, user: User = Depends(A), db: Session = Depends(get_db)):
    w = db.get(User, worker_id)
    if not w or not w.worker_profile:
        raise AppError("err.not_found", 404)
    w.worker_profile.is_suspended = body.suspend
    if not body.suspend:
        w.worker_profile.strikes = 0
    audit(db, actor_id=user.id, action="worker.suspended" if body.suspend else "worker.reinstated", entity="user",
          entity_id=w.id, reason=body.reason.strip())
    db.commit()
    return {"suspended": body.suspend, "strikes": w.worker_profile.strikes, "reason": body.reason.strip()}


# ------------------------------------------------------------------ A3 jobs
def _urgent(j: Job) -> dict:
    return {"urgent": bool(_opt(j, "is_urgent")), "urgent_fee_inr": _inr(_opt(j, "urgent_fee_paise"))}


@router.get("/jobs")
def jobs(status: JobStatus | None = None, kind: str | None = None, user: User = Depends(A), db: Session = Depends(get_db)):
    stmt = select(Job).order_by(Job.created_at.desc())
    if status:
        stmt = stmt.where(Job.status == status)
    if kind:
        stmt = stmt.where(Job.kind == kind)
    rows = db.scalars(stmt.limit(300)).all()
    counts = dict(db.execute(select(Bid.job_id, func.count()).group_by(Bid.job_id)).all())
    ended = dict(db.execute(select(Assignment.job_id, func.count()).where(Assignment.released_at.is_not(None))
                            .group_by(Assignment.job_id)).all())
    refix_of = dict(db.execute(select(Assignment.job_id, Assignment.parent_assignment_id)
                               .where(Assignment.kind == "refix")).all())
    parent_job = {}
    if refix_of:
        parent_job = dict(db.execute(select(Assignment.id, Assignment.job_id).where(Assignment.id.in_(set(refix_of.values())))).all())
    return [{**job_card(db, j, "en"), "bid_count": counts.get(j.id, 0), **_urgent(j),
             "customer": db.get(User, j.customer_id).name, "hires_ended": ended.get(j.id, 0),
             "refix_of_job_id": str(parent_job[refix_of[j.id]]) if j.id in refix_of and refix_of[j.id] in parent_job else None}
            for j in rows]


def _team_roster(db: Session, j: Job) -> dict:
    r = team.roster(db, j, "en")
    for row in r["workers"]:
        att = db.scalars(select(Attendance).where(Attendance.assignment_id == uuid.UUID(row["assignment_id"]))
                         .order_by(Attendance.checkin_at)).all()
        row["attendance"] = [{"day": x.checkin_at.astimezone(IST).date().isoformat(), "in": x.checkin_at.isoformat(),
                              "out": x.checkout_at.isoformat() if x.checkout_at else None, "offline": x.offline_synced,
                              "geofence_ok": x.geofence_ok, "code_status": x.code_status,
                              "selfie": signed(x.checkin_selfie_url)} for x in att]
        row["settlement_inr"] = (row["payment"] or {}).get("worker_payout_inr")
    return r


@router.get("/jobs/{job_id}")
def job_detail(job_id: uuid.UUID, user: User = Depends(A), db: Session = Depends(get_db)):
    j = db.get(Job, job_id)
    if not j:
        raise AppError("err.not_found", 404)
    is_team = j.kind == "team"
    a = None if is_team else flows.active_assignment(db, j.id)  # a team site has one hire per worker: see `team`
    all_asg = db.scalars(select(Assignment).where(Assignment.job_id == j.id).order_by(Assignment.id)).all()
    asg_ids = [x.id for x in all_asg]
    events = db.scalars(select(AssignmentEvent).where(AssignmentEvent.assignment_id.in_(asg_ids))
                        .order_by(AssignmentEvent.created_at)).all() if asg_ids else []
    who = {x.id: (x.worker.name or x.worker.phone) for x in all_asg}
    # re-fix links: this job may BE a re-fix (parent) or have re-fix visits (children)
    me_refix = next((x for x in all_asg if x.kind == "refix" and x.parent_assignment_id), None)
    parent = db.get(Assignment, me_refix.parent_assignment_id) if me_refix else None
    kids = db.scalars(select(Assignment).where(Assignment.parent_assignment_id.in_(asg_ids), Assignment.kind == "refix")).all() if asg_ids else []
    out = {**job_card(db, j, "en"), **_urgent(j), "customer": db.get(User, j.customer_id).name,
           "customer_phone": db.get(User, j.customer_id).phone,
           "work_items": [{**work_item_view(db, wi, "en", include_audio=True, admin=True), "headcount": wi.headcount,
                           "days": wi.days, "daily_wage_inr": _inr(wi.daily_wage_paise)} for wi in j.work_items],
           "bids": [{"id": str(b.id), "price_inr": b.quoted_price_paise / 100, "status": b.status.value,
                     "created_at": b.created_at.isoformat(), "worker": worker_summary(db, b.worker)} for b in j.bids],
           "assignment": assignment_view(db, a, "en"),
           "team_roster": _team_roster(db, j) if is_team else None,
           "hires": [{"assignment_id": str(x.id), "worker": x.worker.name, "worker_id": str(x.worker_id), "kind": x.kind,
                      "trade_item_id": str(x.work_item_id) if x.work_item_id else None,
                      "started_at": x.started_at.isoformat() if x.started_at else None,
                      "released_at": x.released_at.isoformat() if x.released_at else None,
                      "release_reason": x.release_reason, "refix_reason": x.refix_reason} for x in all_asg],
           "events": [{"kind": e.kind, "by": e.actor_role, "worker": who.get(e.assignment_id), "at": e.created_at.isoformat(),
                       "reasons": list(e.reasons or []), "note": e.note, "photos": [signed(k) for k in (e.photos or [])]} for e in events],
           "refix_parent_job_id": str(parent.job_id) if parent else None,
           "refix_reason": me_refix.refix_reason if me_refix else None,
           "refix_jobs": [{"job_id": str(k.job_id), "reason": k.refix_reason, "worker": k.worker.name} for k in kids],
           "direct_request": trust.direct_view(db, j),
           "audit": [{"action": r.action, "at": r.created_at.isoformat(), "meta": r.meta}
                     for r in db.scalars(select(AuditLog).where(AuditLog.entity_id == str(j.id)).order_by(AuditLog.created_at))]}
    db.commit()
    return out


@router.post("/jobs/{job_id}/cancel")
def cancel_job(job_id: uuid.UUID, user: User = Depends(A), db: Session = Depends(get_db)):
    """Intervene on a stuck job. Escrow (if any) is refunded in full."""
    j = db.get(Job, job_id)
    if not j:
        raise AppError("err.not_found", 404)
    a = flows.active_assignment(db, j.id)
    if a:
        p = db.scalar(select(Payment).where(Payment.assignment_id == a.id))
        if p and p.escrow_state == EscrowState.held:
            flows.refund_or_split(db, a, user, 0)
    transition(db, j, kind="job", field="status", new=JobStatus.cancelled, actor_id=user.id, reason="admin_intervention")
    db.commit()
    return {"status": j.status.value}


# ------------------------------------------------------------------ A4 disputes
@router.get("/disputes")
def disputes(status: str = "all", min_amount: float | None = None, max_amount: float | None = None,
             older_than_hours: float | None = None, user: User = Depends(A), db: Session = Depends(get_db)):
    """status: open (anything not resolved) | resolved | all. Amount filters are INR on the escrowed total."""
    stmt = select(Dispute).order_by(Dispute.status, Dispute.created_at.desc())
    if status == "open":
        stmt = stmt.where(Dispute.status != DisputeStatus.resolved)
    elif status == "resolved":
        stmt = stmt.where(Dispute.status == DisputeStatus.resolved)
    if older_than_hours:
        stmt = stmt.where(Dispute.created_at <= datetime.now(timezone.utc) - timedelta(hours=older_than_hours))
    out = []
    for d in db.scalars(stmt).all():
        a = db.get(Assignment, d.assignment_id)
        p = db.scalar(select(Payment).where(Payment.assignment_id == a.id))
        amount = p.amount_paise / 100 if p else 0
        if (min_amount is not None and amount < min_amount) or (max_amount is not None and amount > max_amount):
            continue
        end = d.resolved_at or datetime.now(timezone.utc)
        out.append({"id": str(d.id), "status": d.status.value, "reason": d.reason, "created_at": d.created_at.isoformat(),
                    "age_hours": round((end - d.created_at).total_seconds() / 3600, 1),
                    "raised_by": db.get(User, d.raised_by).name, "job_id": str(a.job_id), "locality": a.job.locality,
                    "worker": a.worker.name, "customer": db.get(User, a.job.customer_id).name,
                    "amount_inr": amount, "escrow_state": p.escrow_state.value if p else None, "resolution": d.resolution,
                    "kind": a.job.kind, "dispute_kind": d.kind, "cash_payment": cash.is_cash(a.job), **_urgent(a.job),
                    "balance": balance.view(db, a, p, "admin") if p else None,
                    "refix": _refix_row(a) if a.kind == "refix" else None})
    return out


def _refix_row(a: Assignment) -> dict:
    """Re-fix escalation facts for the Disputes list: why support got it and the problem the customer reported."""
    return {"state": a.refix_state, "escalation": a.refix_escalation, "decline_reason": a.refix_decline_reason,
            "problem": a.refix_reason, "requested_at": a.refix_requested_at.isoformat() if a.refix_requested_at else None,
            "rounds": a.refix_rounds, "released": a.released_at is not None,
            "trades": sorted({wi.trade.value for wi in a.job.work_items})}


@router.get("/disputes/{dispute_id}")
def dispute_evidence(dispute_id: uuid.UUID, user: User = Depends(A), db: Session = Depends(get_db)):
    """Evidence viewer: photos, text, the customer's AUDIO + transcript side by side, chat,
    attendance and both parties' rating history."""
    d = db.get(Dispute, dispute_id)
    if not d:
        raise AppError("err.not_found", 404)
    a = db.get(Assignment, d.assignment_id)
    job = a.job
    customer = db.get(User, job.customer_id)
    chat = db.scalars(select(ChatMessage).where(ChatMessage.job_id == job.id).order_by(ChatMessage.created_at)).all()
    cust_ratings = db.scalars(select(Rating).where(Rating.ratee_id == customer.id).order_by(Rating.created_at.desc()).limit(10)).all()
    out = {"id": str(d.id), "status": d.status.value, "reason": d.reason, "resolution": d.resolution, "dispute_kind": d.kind,
           "created_at": d.created_at.isoformat(), "raised_by": db.get(User, d.raised_by).name,
           "job": {**job_card(db, job, "en"),
                   "work_items": [work_item_view(db, wi, "en", include_audio=True, admin=True) for wi in job.work_items]},
           "customer": {"id": str(customer.id), "name": customer.name, "phone": customer.phone,
                        "rating": customer.customer_profile.overall_rating if customer.customer_profile else None,
                        "ratings": [{"overall": r.overall, "comment": r.comment} for r in cust_ratings]},
           "worker": {**worker_summary(db, a.worker), "phone": a.worker.phone, "strikes": a.worker.worker_profile.strikes,
                      "breakdown": rating_breakdown(db, a.worker_id)},
           "assignment": assignment_view(db, a, "en"),
           "chat": [{"from": "customer" if m.sender_id == customer.id else "worker", "body": m.body,
                     "at": m.created_at.isoformat()} for m in chat]}
    asg = out["assignment"]
    sendbacks = [e for e in asg["timeline"] if e["kind"] == "rework_requested"]
    p = db.scalar(select(Payment).where(Payment.assignment_id == a.id))
    end = d.resolved_at or datetime.now(timezone.utc)
    out.update({
        "job_id": str(job.id), "locality": job.locality, "age_hours": round((end - d.created_at).total_seconds() / 3600, 1),
        "resolved_at": d.resolved_at.isoformat() if d.resolved_at else None,
        "evidence": {"before_photos": asg["before_photos"], "proof_photos": asg["proof_photos"], "worker_note": asg["worker_done_note"],
                     "sendbacks": [{"at": e["at"], "reasons": e["reasons"], "note": e["note"], "photos": e["photos"]} for e in sendbacks],
                     "timeline": asg["timeline"], "ratings": asg["ratings"]},
        "payment": {**(payment_view(p) or {}), "razorpay_payment_id": p.razorpay_payment_id if p else None,
                    "refund_ref": p.refund_ref if p else None, "transfer_ref": p.transfer_ref if p else None,
                    "urgent_fee_inr": _inr(_opt(p, "urgent_fee_paise")), "referral_discount_inr": _inr(_opt(p, "referral_discount_paise"))} if p else None,
        "team_member": bool(a.work_item_id), **_urgent(job), "refix": _refix_row(a) if a.kind == "refix" else None})
    db.commit()
    return out


class ResolveIn(BaseModel):
    worker_share_pct: int = Field(ge=0, le=100)  # 100 = release, 0 = refund, else split
    penalise: bool = False
    note: str = Field(default="", max_length=500)


@router.post("/disputes/{dispute_id}/resolve")
def resolve(dispute_id: uuid.UUID, body: ResolveIn, user: User = Depends(A), db: Session = Depends(get_db)):
    d = db.get(Dispute, dispute_id)
    if not d:
        raise AppError("err.not_found", 404)
    flows.resolve_dispute(db, user, d, worker_share_pct=body.worker_share_pct, penalise=body.penalise, note=body.note)
    db.commit()
    return {"status": d.status.value, "resolution": d.resolution}


# ------------------------------------------------------------------ re-fix escalations (declined / no answer / no-show ...)
@router.get("/disputes/{dispute_id}/refix-candidates")
def refix_candidates(dispute_id: uuid.UUID, user: User = Depends(A), db: Session = Depends(get_db)):
    d = db.get(Dispute, dispute_id)
    if not d or d.kind != "refix":
        raise AppError("err.not_found", 404)
    return refix_flow.admin_candidates(db, d)


class RefixReassignIn(BaseModel):
    worker_id: uuid.UUID
    note: str | None = Field(default=None, max_length=500)


@router.post("/disputes/{dispute_id}/refix-reassign")
def refix_reassign(dispute_id: uuid.UUID, body: RefixReassignIn, user: User = Depends(A), db: Session = Depends(get_db)):
    """Give the re-fix to another worker of the same trade (a new re-fix assignment; he chooses a time)."""
    d = db.get(Dispute, dispute_id)
    if not d:
        raise AppError("err.not_found", 404)
    r = refix_flow.admin_reassign(db, user, d, body.worker_id, body.note)
    db.commit()
    return {"status": d.status.value, "resolution": d.resolution, "assignment_id": str(r.id), "job_id": str(r.job_id)}


class RefixCloseIn(BaseModel):
    note: str = Field(min_length=3, max_length=500)
    refund_note: str | None = Field(default=None, max_length=500)  # e.g. "Rs 200 goodwill refund from the advance"


@router.post("/disputes/{dispute_id}/refix-close")
def refix_close(dispute_id: uuid.UUID, body: RefixCloseIn, user: User = Depends(A), db: Session = Depends(get_db)):
    """Mark the re-fix escalation resolved (the visit is closed) with a note and an optional refund note."""
    d = db.get(Dispute, dispute_id)
    if not d:
        raise AppError("err.not_found", 404)
    refix_flow.admin_close(db, user, d, body.note, body.refund_note)
    db.commit()
    return {"status": d.status.value, "resolution": d.resolution}


class AudioModeration(BaseModel):
    flagged: bool | None = None
    muted: bool | None = None


@router.post("/work-items/{item_id}/audio")
def moderate_audio(item_id: uuid.UUID, body: AudioModeration, user: User = Depends(A), db: Session = Depends(get_db)):
    """Flag / mute from the worker feed. The file is RETAINED (audit + evidence), never deleted."""
    wi = db.get(WorkItem, item_id)
    if not wi:
        raise AppError("err.not_found", 404)
    if body.flagged is not None:
        wi.audio_flagged = body.flagged
    if body.muted is not None:
        wi.audio_muted = body.muted
    audit(db, actor_id=user.id, action="audio.moderated", entity="work_item", entity_id=wi.id,
          flagged=wi.audio_flagged, muted=wi.audio_muted, key=wi.audio_url)
    db.commit()
    return {"flagged": wi.audio_flagged, "muted": wi.audio_muted}


# ------------------------------------------------------------------ A5 payments
@router.get("/payments")
def ledger(state: EscrowState | None = None, user: User = Depends(A), db: Session = Depends(get_db)):
    q = select(Payment, Assignment).join(Assignment, Assignment.id == Payment.assignment_id)
    if state:
        q = q.where(Payment.escrow_state == state)
    rows = db.execute(q.order_by(Payment.released_at.desc().nullsfirst())).all()
    return [{**payment_view(p), "job_id": str(a.job_id), "locality": a.job.locality, "worker": a.worker.name,
             "customer": db.get(User, a.job.customer_id).name, "job_status": a.job.status.value,
             "kind": a.kind, "razorpay_payment_id": p.razorpay_payment_id, "refund_ref": p.refund_ref, "transfer_ref": p.transfer_ref,
             "urgent_fee_inr": _inr(_opt(p, "urgent_fee_paise")), "referral_discount_inr": _inr(_opt(p, "referral_discount_paise"))}
            for p, a in rows]


def _payout_row(db: Session, p: Payout) -> dict:
    return {"id": str(p.id), "worker": db.get(User, p.worker_id).name, "worker_id": str(p.worker_id),
            "amount_inr": p.amount_paise / 100, "upi": p.upi_masked, "status": p.status, "source": p.source,
            "at": p.created_at.isoformat(), "paid_at": p.paid_at.isoformat() if p.paid_at else None, "ref": p.provider_ref,
            "assignment_id": str(p.assignment_id) if p.assignment_id else None}


@router.get("/payouts")
def payouts(status: str | None = None, user: User = Depends(A), db: Session = Depends(get_db)):
    """Withdraw queue + RazorpayX payout history (processing | paid | failed | processed=manual withdraw)."""
    trust.settle_payouts(db)  # lazily resolve processing payouts, as the worker app does
    db.commit()
    q = select(Payout).order_by(Payout.created_at.desc())
    if status:
        q = q.where(Payout.status == status)
    rows = db.scalars(q.limit(300)).all()
    pending = []
    for w in db.scalars(select(User).where(User.role == Role.worker)):
        bal = flows.worker_balance(db, w.id)["available_paise"]
        if bal > 0:
            pending.append({"worker": w.name, "worker_id": str(w.id), "available_inr": bal / 100, "kyc_level": w.kyc_level})
    agg = db.execute(select(Payout.status, func.count(), func.coalesce(func.sum(Payout.amount_paise), 0)).group_by(Payout.status)).all()
    return {"queue": pending, "history": [_payout_row(db, p) for p in rows],
            "summary": {st: {"count": n, "amount_inr": int(amt) / 100} for st, n, amt in agg}}


@router.post("/payouts/{payout_id}/retry")
def payout_retry(payout_id: uuid.UUID, user: User = Depends(A), db: Session = Depends(get_db)):
    """Re-send a FAILED payout through the payout provider (new provider ref, status back to processing)."""
    p = db.get(Payout, payout_id)
    if not p:
        raise AppError("err.not_found", 404)
    if p.status != "failed":
        raise AppError("err.validation", 409)
    w = db.get(User, p.worker_id)
    upi = w.worker_profile.upi_id if w.worker_profile else None
    if not upi:
        raise AppError("err.upi_required", 409)
    ref, st = services.payouts().send(upi_id=upi, amount_paise=p.amount_paise, reference=f"retry_{p.id.hex[:16]}_{uuid.uuid4().hex[:4]}")
    p.status = "failed" if st == "failed" else "processing"
    p.provider_ref = ref
    audit(db, actor_id=user.id, action="payout.retried", entity="payout", entity_id=p.id, ref=ref)
    db.commit()
    return _payout_row(db, p)


@router.get("/webhooks")
def webhooks(limit: int = 100, user: User = Depends(A), db: Session = Depends(get_db)):
    """Razorpay webhook idempotency log (event id, type, time) with counts by type."""
    limit = max(1, min(limit, 500))
    rows = db.scalars(select(WebhookEvent).order_by(WebhookEvent.created_at.desc()).limit(limit)).all()
    by = db.execute(select(WebhookEvent.event, func.count()).group_by(WebhookEvent.event).order_by(func.count().desc())).all()
    return {"events": [{"id": e.id, "event": e.event, "at": e.created_at.isoformat()} for e in rows],
            "by_event": [{"event": k, "count": n} for k, n in by], "total": sum(n for _, n in by)}


# ------------------------------------------------------------------ A5b support + notifications
@router.get("/support")
def support(user: User = Depends(A), db: Session = Depends(get_db)):
    since = datetime.now(timezone.utc) - timedelta(days=7)
    tickets = db.scalars(select(SupportTicket).order_by(SupportTicket.created_at.desc()).limit(200)).all()
    by_kind = db.execute(select(Notification.kind, func.count(), func.count(Notification.read_at))
                         .where(Notification.created_at >= since).group_by(Notification.kind).order_by(func.count().desc())).all()
    recent = db.scalars(select(Notification).order_by(Notification.created_at.desc()).limit(30)).all()
    return {"tickets": [{"id": str(t.id), "user": db.get(User, t.user_id).name, "phone": db.get(User, t.user_id).phone,
                         "role": db.get(User, t.user_id).role.value, "channel": t.channel.value, "subject": t.subject,
                         "status": t.status.value, "transcript": t.transcript, "created_at": t.created_at.isoformat()} for t in tickets],
            "notifications": {"window_days": 7, "total": sum(n for _, n, _ in by_kind),
                              "by_kind": [{"kind": k, "count": n, "read": r} for k, n, r in by_kind],
                              "recent": [{"kind": n.kind, "user": db.get(User, n.user_id).name, "at": n.created_at.isoformat(),
                                          "read": n.read_at is not None, "job_id": str(n.job_id) if n.job_id else None} for n in recent]}}


class TicketStatusIn(BaseModel):
    status: TicketStatus


@router.post("/support/{ticket_id}/status")
def support_status(ticket_id: uuid.UUID, body: TicketStatusIn, user: User = Depends(A), db: Session = Depends(get_db)):
    t = db.get(SupportTicket, ticket_id)
    if not t:
        raise AppError("err.not_found", 404)
    t.status = body.status
    audit(db, actor_id=user.id, action="support.status", entity="support_ticket", entity_id=t.id, status=body.status.value)
    db.commit()
    return {"status": t.status.value}


# ------------------------------------------------------------------ A6 compliance
def _compliance_rows(db: Session) -> list[dict]:
    out = []
    for w in db.scalars(select(User).where(User.role == Role.worker).order_by(User.name)):
        wp = w.worker_profile
        out.append({"card_id": f"BC-{w.id.hex[:8].upper()}", "name": w.name or "", "trades": ",".join(wp.trades or []),
                    "city": wp.city or "", "kyc_level": w.kyc_level, "eshram_registered": bool(wp.eshram_id),
                    "aadhaar": wp.aadhaar_status.value, "pan": wp.pan_status.value,
                    "earned_inr": wp.lifetime_earnings_paise / 100, "jobs": wp.completed_jobs})
    return out


@router.get("/compliance")
def compliance(user: User = Depends(A), db: Session = Depends(get_db)):
    rows = _compliance_rows(db)
    return {"rows": rows, "eshram_registered": sum(r["eshram_registered"] for r in rows), "total": len(rows)}


@router.get("/compliance.csv")
def compliance_csv(user: User = Depends(A), db: Session = Depends(get_db)):
    rows = _compliance_rows(db)
    buf = io.StringIO()
    w = csv.DictWriter(buf, fieldnames=list(rows[0].keys()) if rows else ["card_id"])
    w.writeheader()
    w.writerows(rows)
    audit(db, actor_id=user.id, action="compliance.exported", entity="report", entity_id="eshram", rows=len(rows))
    db.commit()
    return Response(buf.getvalue(), media_type="text/csv",
                    headers={"Content-Disposition": "attachment; filename=buildcrew-compliance.csv"})


# ------------------------------------------------------------------ money v2: city config, trade GST flags, fee wallets
@router.get("/cities")
def city_list(user: User = Depends(A), db: Session = Depends(get_db)):
    return cities.list_cities(db)


class CityIn(BaseModel):
    display_name: str | None = Field(default=None, max_length=60)
    state_code: str | None = Field(default=None, max_length=2)
    fee_per_worker_inr: float | None = Field(default=None, ge=0, le=1000)
    fee_per_day_inr: float | None = Field(default=None, ge=0, le=1000)
    visiting_fee_inr: float | None = Field(default=None, ge=0, le=1000)   # v3 single jobs (BuildCrew's)
    visit_bonus_inr: float | None = Field(default=None, ge=0, le=1000)    # MAX worker bonus per job (<= visiting fee), x stars/5
    min_wage_unskilled_inr: int | None = Field(default=None, ge=100, le=10_000)
    min_wage_semi_skilled_inr: int | None = Field(default=None, ge=100, le=10_000)
    min_wage_skilled_inr: int | None = Field(default=None, ge=100, le=10_000)
    note: str | None = Field(default=None, max_length=200)


@router.put("/cities/{key}")
def city_put(key: str, body: CityIn, user: User = Depends(A), db: Session = Depends(get_db)):
    """Create or edit a city row (fees in rupees here, stored in paise)."""
    data = body.model_dump(exclude_unset=True)
    for k in ("fee_per_worker", "fee_per_day", "visiting_fee", "visit_bonus"):
        if data.get(f"{k}_inr") is not None:
            data[f"{k}_paise"] = int(round(data.pop(f"{k}_inr") * 100))
        else:
            data.pop(f"{k}_inr", None)
    out = cities.upsert_city(db, user, key, data)
    db.commit()
    return out


@router.get("/trades")
def trade_flags(user: User = Depends(A), db: Session = Depends(get_db)):
    return cities.list_trades(db)


class TradeFlagIn(BaseModel):
    gst_on_labour: bool | None = None
    labour_gst_bp: int | None = Field(default=None, ge=0, le=2800)   # 500 = 5% (pending CA confirmation)
    warranty_days: int | None = Field(default=None, ge=0, le=90)      # free re-fix guarantee for NEW hires of this trade


@router.put("/trades/{trade}")
def trade_flag_put(trade: str, body: TradeFlagIn, user: User = Depends(A), db: Session = Depends(get_db)):
    out = cities.set_trade(db, user, trade, body.gst_on_labour, body.labour_gst_bp, body.warranty_days)
    db.commit()
    return out


@router.get("/wallets")
def wallets(user: User = Depends(A), db: Session = Depends(get_db)):
    """Contractors' fee wallets: balance, fees paid, open "Nahi mila" complaints, blocked from cash hires?"""
    out = []
    ids = set(db.scalars(select(FeeWallet.user_id))) | set(db.scalars(select(WalletTxn.user_id)))
    for uid in ids:
        u = db.get(User, uid)
        txns = db.scalars(select(WalletTxn).where(WalletTxn.user_id == uid, WalletTxn.status == "done")).all()
        out.append({"user_id": str(uid), "name": u.name, "phone": u.phone,
                    "business": u.customer_profile.org_name if u.customer_profile else None,
                    "balance_inr": wallet.balance(db, u) / 100,
                    "topups_inr": sum(t.amount_paise for t in txns if t.kind == "topup") / 100,
                    "fees_inr": sum(t.fee_paise for t in txns if t.kind != "topup") / 100,
                    "gst_inr": sum(t.gst_paise for t in txns if t.kind != "topup") / 100,
                    "open_complaints": cash.open_unpaid(db, uid), "cash_blocked": cash.cash_blocked(db, uid),
                    "recent": [wallet.txn_view(t) for t in sorted(txns, key=lambda t: t.created_at, reverse=True)[:10]]})
    out.sort(key=lambda r: (-r["open_complaints"], r["balance_inr"]))
    return out


# ------------------------------------------------------------------ payment v3: visit bonuses (worker's share of the visiting fee)
@router.get("/visit-bonuses")
def visit_bonuses(status: str | None = None, user: User = Depends(A), db: Session = Depends(get_db)):
    return {"summary": bonus.admin_summary(db), "rows": bonus.admin_rows(db, status)}


@router.post("/visit-bonuses/run")
def visit_bonus_run(user: User = Depends(A), db: Session = Depends(get_db)):
    """Pay every earned bonus of earlier months now (the sweep does this on/after the 1st by itself). Idempotent."""
    out = bonus.run_monthly(db, actor_id=user.id)
    db.commit()
    return out


@router.post("/visit-bonuses/{bonus_id}/restore")
def visit_bonus_restore(bonus_id: uuid.UUID, user: User = Depends(A), db: Session = Depends(get_db)):
    vb = bonus.restore(db, user, bonus_id)
    db.commit()
    return bonus.row_view(db, vb)
