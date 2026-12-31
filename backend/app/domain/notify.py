"""Notifications: one row per important event, rendered in the READER's language; push is sent after the commit."""
import logging
import uuid
from datetime import datetime, timedelta, timezone

from sqlalchemy import event, select, update
from sqlalchemy.orm import Session

from .. import services
from ..config import get_settings
from ..i18n import t
from ..models import Notification, PushToken, User

log = logging.getLogger("app.notify")
KINDS = ("new_job", "new_quote", "quote_accepted", "payment_held", "worker_on_way", "worker_arrived", "work_finished",
         "work_confirmed", "sent_back", "dispute_opened", "dispute_resolved", "payment_released", "payout_paid",
         "chat_message", "direct_request", "refix_requested", "payment_failed", "refund_done", "urgent_job", "urgent_lapsed", "referral_reward", "job_edited",
         "wage_unpaid", "balance_marked", "balance_unpaid", "balance_reminder", "visit_bonus_paid", "visit_cancelled",
         # scheduled re-fix (domain/refix.py)
         "refix_time_proposed", "refix_confirmed", "refix_another_time", "refix_reminder", "refix_today", "refix_cancelled",
         "refix_escalated", "refix_reassigned")

# ---- preferences: which push categories a user wants, and quiet hours (no sound; the inbox still records everything)
IST = timezone(timedelta(hours=5, minutes=30))
CATEGORIES = ("quotes", "work", "payments", "messages", "offers")
CATEGORY_OF = {
    "new_quote": "quotes", "quote_accepted": "quotes", "direct_request": "quotes", "job_edited": "quotes",
    "payment_held": "payments", "payment_released": "payments", "payout_paid": "payments", "payment_failed": "payments",
    "refund_done": "payments", "wage_unpaid": "payments", "balance_marked": "payments", "balance_unpaid": "payments",
    "balance_reminder": "payments", "visit_bonus_paid": "payments",
    "chat_message": "messages",
    "referral_reward": "offers",
}  # everything else is "work" (new jobs, progress, disputes, urgent)
DEFAULT_QUIET = {"enabled": False, "start": "22:00", "end": "07:00"}


def category_of(kind: str) -> str:
    return CATEGORY_OF.get(kind, "work")


def _hhmm(v, fallback: str) -> str:
    try:
        h, m = str(v).split(":")
        if 0 <= int(h) <= 23 and 0 <= int(m) <= 59:
            return f"{int(h):02d}:{int(m):02d}"
    except (ValueError, AttributeError):
        pass
    return fallback


def prefs_view(raw: dict | None) -> dict:
    """Stored prefs -> the full, normalised shape (defaults for anything missing)."""
    raw = raw or {}
    cats = raw.get("categories") or {}
    quiet = raw.get("quiet") or {}
    return {"categories": {c: bool(cats.get(c, True)) for c in CATEGORIES},
            "quiet": {"enabled": bool(quiet.get("enabled", DEFAULT_QUIET["enabled"])),
                      "start": _hhmm(quiet.get("start"), DEFAULT_QUIET["start"]),
                      "end": _hhmm(quiet.get("end"), DEFAULT_QUIET["end"])}}


def in_quiet_hours(quiet: dict, at: datetime | None = None) -> bool:
    if not quiet.get("enabled"):
        return False
    t = (at or datetime.now(timezone.utc)).astimezone(IST)
    now_m = t.hour * 60 + t.minute
    sh, sm = map(int, quiet["start"].split(":"))
    eh, em = map(int, quiet["end"].split(":"))
    a, b = sh * 60 + sm, eh * 60 + em
    if a == b:
        return False
    return a <= now_m < b if a < b else (now_m >= a or now_m < b)  # a window across midnight (22:00-07:00)


def push_decision(user: User, kind: str, at: datetime | None = None) -> tuple[bool, bool]:
    """-> (send_push, silent). A category the user switched off sends no push; quiet hours send it without sound."""
    p = prefs_view(user.notif_prefs)
    if not p["categories"][category_of(kind)]:
        return False, False
    return True, in_quiet_hours(p["quiet"], at)


def notify(db: Session, user_id, kind: str, *, job_id=None, assignment_id=None, other_user_id=None, **params) -> Notification | None:
    if not user_id:
        return None
    assert kind in KINDS, kind
    params = {k: (str(v) if isinstance(v, uuid.UUID) else v) for k, v in params.items()}
    n = Notification(user_id=user_id, kind=kind, params=params, job_id=job_id, assignment_id=assignment_id,
                     other_user_id=other_user_id)
    db.add(n)
    db.info.setdefault("push", []).append(n)
    return n


def _p(params: dict, lang: str | None = None) -> dict:
    p = {**params, "phone": get_settings().support_phone}
    if "trades" in p:  # stored as codes, shown in the reader's language
        p["trades"] = ", ".join(t(f"trade.{c}", lang) for c in str(p["trades"]).split(",") if c)
    if "trade" in p:
        p["trade"] = t(f"trade.{p['trade']}", lang).lower()
    return p


def notify_nearby_workers(db: Session, job, limit: int = 60) -> int:
    """New job -> workers who can do one of its trades and are inside the feed radius (or have no home set yet)."""
    from ..models import WorkerProfile
    if job.direct_worker_id:  # exclusive offer: only that worker hears (direct_request)
        return 0
    trades = {wi.trade.value for wi in job.work_items}
    urgent = bool(job.urgent)
    n = 0
    for wp in db.scalars(select(WorkerProfile).where(WorkerProfile.is_suspended.is_(False))):
        if wp.trades and not trades & set(wp.trades):
            continue
        d = None
        if urgent and not wp.is_online:
            continue  # urgent: only workers who switched "available" on
        if wp.home_lat is not None:
            d = services.maps().distance_km((wp.home_lat, wp.home_lng), (job.location_lat, job.location_lng))
            if d is not None and d > (get_settings().urgent_radius_km if urgent else get_settings().worker_feed_radius_km):
                continue
        elif urgent:
            continue  # urgent needs a known position
        elif wp.city and wp.city != job.city:
            continue
        if urgent:
            first = sorted(trades)[0]
            notify(db, wp.user_id, "urgent_job", job_id=job.id, other_user_id=job.customer_id, locality=job.locality,
                   trade=first, km=f"{d:.1f}" if d is not None else "?", trades=",".join(sorted(trades)))
            n += 1
            if n >= limit:
                break
            continue
        notify(db, wp.user_id, "new_job", job_id=job.id, other_user_id=job.customer_id, locality=job.locality,
               trades=",".join(sorted(trades)))
        n += 1
        if n >= limit:
            break
    return n


def render(n: Notification, lang: str | None) -> dict:
    p = _p(n.params or {}, lang)
    return {"id": str(n.id), "kind": n.kind, "title": t(f"notif.{n.kind}.title", lang, **p),
            "body": t(f"notif.{n.kind}.body", lang, **p), "job_id": str(n.job_id) if n.job_id else None,
            "assignment_id": str(n.assignment_id) if n.assignment_id else None,
            "with_user": str(n.other_user_id) if n.other_user_id else None,
            "read": n.read_at is not None, "at": n.created_at.isoformat() if n.created_at else None}


def deep_link(n: Notification) -> str:
    """Route the app opens when a notification is tapped (go_router)."""
    if n.kind == "chat_message" and n.job_id and n.other_user_id:
        return f"/chat/{n.job_id}/{n.other_user_id}"
    if n.assignment_id and n.kind not in ("new_job", "direct_request"):
        return f"/assignment/{n.assignment_id}" + (f"?job={n.job_id}" if n.job_id else "")  # customers open by job id
    if n.job_id:
        return f"/job/{n.job_id}"
    return "/notifications"


def mark_read(db: Session, user_id, ids: list[uuid.UUID] | None) -> int:
    q = update(Notification).where(Notification.user_id == user_id, Notification.read_at.is_(None))
    if ids:
        q = q.where(Notification.id.in_(ids))
    r = db.execute(q.values(read_at=datetime.now(timezone.utc)))
    return r.rowcount or 0


def _deliver(pending: list[Notification]) -> None:
    """Runs after the commit, on its OWN session (the committed one cannot emit SQL). Never raises."""
    from ..db import SessionLocal
    try:
        with SessionLocal() as db:
            for n in pending:
                user = db.get(User, n.user_id)
                tokens = list(db.scalars(select(PushToken.token).where(PushToken.user_id == n.user_id)))
                if not user or not tokens:
                    continue
                r = render(n, user.language_code)
                send, silent = push_decision(user, n.kind)
                if not send:
                    continue  # category off: the inbox row stays, no push
                data = {"kind": n.kind, "link": deep_link(n), "id": r["id"]}
                if silent:
                    data["silent"] = "1"  # quiet hours: delivered without sound
                dead = services.push().send(tokens, r["title"], r["body"], data)
                if dead:
                    db.execute(PushToken.__table__.delete().where(PushToken.token.in_(dead)))
                    db.commit()
    except Exception:
        log.exception("push delivery failed")


@event.listens_for(Session, "after_commit")
def _after_commit(session: Session) -> None:
    pending = session.info.pop("push", None)
    if pending:
        _deliver(pending)


@event.listens_for(Session, "after_rollback")
def _after_rollback(session: Session) -> None:
    session.info.pop("push", None)
