import statistics
import uuid
from datetime import date, datetime, time, timedelta, timezone

from fastapi import APIRouter, BackgroundTasks, Depends, Query
from pydantic import BaseModel, Field
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from .. import services
from ..audit import audit
from ..config import get_settings
from ..db import get_db
from ..domain import refix as refix_flow, availability, balance, cash, fees, flows, job_edit, levels, matching, offers, pricing, team, trust, urgent, wallet
from ..domain.notify import notify_nearby_workers
from ..domain.state import transition
from ..enums import AudioUploadState, BidStatus, EscrowState, JobStatus, Role, Trade
from ..errors import AppError
from ..models import Assignment, Bid, Job, Payment, PriceHistory, User, WorkerProfile, WorkItem, WorkItemPhoto
from ..security import require
from ..services import ai
from .views import assignment_view, job_card, payment_view, rating_breakdown, work_item_view, worker_history, worker_summary

router = APIRouter(prefix="/customer", tags=["customer"])
C = require(Role.customer)


def _own(db: Session, user: User, job_id: uuid.UUID) -> Job:
    job = db.get(Job, job_id)
    if not job or job.customer_id != user.id:
        raise AppError("err.not_found", 404)
    return job


def _level_mult(w: User) -> float:
    wp = w.worker_profile
    return levels.level_for(wp.completed_jobs, wp.overall_rating if wp.rating_count else 0.0, wp.refix_count)["fair_multiplier"]


def _assignment(db: Session, job: Job) -> Assignment:
    """The ACTIVE hire. After a cancel / no-show / change-of-worker there is none (err.hire_cancelled);
    anything still running on an old screen (e.g. a late "Pay") is refused instead of touching money."""
    a = flows.active_assignment(db, job.id)
    if not a:
        raise AppError("err.hire_cancelled", 409)
    flows.maybe_auto_confirm(db, a)  # the 48 h rule applies before ANY customer action is evaluated
    return a


@router.get("/jobs")
def jobs(user: User = Depends(C), db: Session = Depends(get_db)):
    """C1. Active + completed jobs with bid counts and the 'rate to release payment' flag."""
    swept = urgent.sweep(db)
    if flows.sweep_auto_confirm(db) or swept:
        db.commit()
    rows = db.scalars(select(Job).where(Job.customer_id == user.id).order_by(Job.created_at.desc())).all()
    counts = dict(db.execute(select(Bid.job_id, func.count()).where(Bid.job_id.in_([j.id for j in rows]),
                                                                    Bid.status != BidStatus.withdrawn)
                             .group_by(Bid.job_id)).all()) if rows else {}
    out = []
    for j in rows:
        a = flows.active_assignment(db, j.id)
        p = db.scalar(select(Payment).where(Payment.assignment_id == a.id)) if a else None
        row = {**job_card(db, j, user.language_code), "bid_count": counts.get(j.id, 0),
               "needs_rating": j.status == JobStatus.completed and p is not None and p.escrow_state.value == "held" and p.scheme != "advance",
               "balance": balance.view(db, a, p, "customer") if a and p else None,  # v3: "Pay Rs 75 to Ramesh directly"
               "refix": bool(a and a.kind == "refix"), "direct_state": trust.direct_state(j),
               "refix_phase": refix_flow.phase(a) if a and a.kind == "refix" else None,
               "refix_slot_start": a.refix_slot_start.isoformat() if a and a.kind == "refix" and a.refix_slot_start else None,
               "refix_slot": a.refix_slot if a and a.kind == "refix" else None,
               "direct_until": j.direct_until.isoformat() if j.direct_until else None,
               "direct_worker": (db.get(User, j.direct_worker_id).name if j.direct_worker_id else None),
               "hire_again_worker_id": str(a.worker_id) if a and j.kind == "single" and a.kind == "job" else None,
               "warranty": trust.warranty_view(db, a) if a and j.kind == "single" else None,
               "worker_name": a.worker.name if a else None,
               "payment_state": p.escrow_state.value if p else None,
               "needs_action": bool(a and j.status == JobStatus.in_progress and a.worker_done_at and not a.rework_open),
               "rework_open": bool(a and a.rework_open),
               "auto_confirm_at": (flows.auto_confirm_at(a).isoformat() if a and flows.auto_confirm_at(a) else None),
               "no_quotes_24h": flows.no_quotes_hint(db, j)}
        if j.kind == "team":  # roster-level facts instead of a single worker
            ros = team.roster(db, j, user.language_code)
            row.update({"needs_rating": False, "worker_name": None, "payment_state": "created" if ros["payment_due_count"] else
                        (p.escrow_state.value if p else None), "payment_due_inr": ros["payment_due_inr"],
                        "to_settle": sum(1 for w in ros["workers"] if not w["settled"] and w["payment"]
                                         and w["payment"]["escrow_state"] == "held" and w["days_worked"] >= w["days_planned"])})
        out.append(row)
    return out


class WorkItemIn(BaseModel):
    trade: Trade
    text_description: str | None = Field(default=None, max_length=1000)
    transcript: str | None = Field(default=None, max_length=4000)  # customer-reviewed STT
    description_language: str = "hi"
    audio_key: str | None = None
    audio_duration_sec: int | None = Field(default=None, ge=1)
    audio_size_bytes: int | None = None
    photo_keys: list[str] = []
    # the customer's corrected "Workers will see" summary (post-job review step); wins over the AI's
    ai_summary_text: str | None = Field(default=None, max_length=400)
    ai_summary_lang: str | None = None
    # team jobs only: `headcount` workers x `days` days at `daily_wage_inr` each
    headcount: int = Field(default=1, ge=1, le=100)
    days: int = Field(default=1, ge=1, le=120)
    daily_wage_inr: int | None = Field(default=None, ge=1, le=100_000)


class JobIn(BaseModel):
    location_lat: float
    location_lng: float
    address_text: str = Field(min_length=3, max_length=300)
    city: str = ""
    locality: str | None = None
    start_date: date
    scheduled_for: datetime | None = None   # exact start; naive values are read as IST
    time_slot: str | None = Field(default=None, pattern="^(morning|afternoon|evening|exact)$")
    kind: str = Field(default="single", pattern="^(single|team)$")
    work_items: list[WorkItemIn]
    direct_worker_id: uuid.UUID | None = None  # "Send to <worker> first": exclusive for 2 hours (hire again)
    urgent: bool = False                        # "Urgent - within 2 hours": +URGENT_FEE, start = now, only nearby online workers


MIN_PHOTOS, MIN_DESCRIPTION = 2, 50
SLOT_HOURS = {"morning": (8, 11), "afternoon": (12, 15), "evening": (16, 19)}  # local (IST) start, end


def _validate_schedule(body: "JobIn") -> datetime | None:
    """Not in the past: a slot is still bookable until it ends; an exact time needs >= now - 2 min."""
    now = datetime.now(timezone.utc)
    today = now.astimezone(team.IST).date()
    if body.start_date < today:
        raise AppError("err.schedule_past", 422)
    when = body.scheduled_for
    if when is None:
        return None
    if when.tzinfo is None:
        when = when.replace(tzinfo=team.IST)
    when = when.astimezone(timezone.utc)
    slot = body.time_slot
    if slot in SLOT_HOURS:
        end = datetime.combine(when.astimezone(team.IST).date(), time(SLOT_HOURS[slot][1]), tzinfo=team.IST)
        if end <= now:
            raise AppError("err.schedule_past", 422)
    elif when < now - timedelta(minutes=2):
        raise AppError("err.schedule_past", 422)
    return when


@router.post("/jobs")
def create_job(body: JobIn, background: BackgroundTasks, user: User = Depends(C), db: Session = Depends(get_db)):
    """C2. One job, many work cards; each may have photos AND text AND a voice note."""
    s = get_settings()
    if not body.work_items:
        raise AppError("err.no_work_items", 422)
    balance.check_can_post(db, user)  # v3: >= 2 open "Nahi mila" balance complaints block new posts
    if body.urgent:
        body.start_date = flows.today_ist()  # urgent = starts now, whatever date the client sent
    if body.start_date < flows.today_ist():
        raise AppError("err.date_in_past", 422)
    if body.start_date > flows.today_ist() + timedelta(days=365):
        raise AppError("err.date_too_far", 422)
    is_team = body.kind == "team"
    if is_team and not (user.customer_profile and user.customer_profile.type.value == "contractor"):
        raise AppError("err.contractor_only", 403)
    if body.urgent:
        if is_team or body.direct_worker_id:
            raise AppError("err.urgent_not_allowed", 422)
        when, body.start_date, body.time_slot = datetime.now(timezone.utc), flows.today_ist(), "exact"
    else:
        when = _validate_schedule(body)
    for wi in body.work_items:
        if len(wi.photo_keys) > 5:
            raise AppError("err.too_many_photos", 422)
        if wi.audio_duration_sec and wi.audio_duration_sec > s.audio_max_seconds + 2:
            raise AppError("err.audio_too_long", 422)
        if len(wi.photo_keys) < MIN_PHOTOS:
            raise AppError("err.photos_required", 422, min=MIN_PHOTOS)
        if len((wi.text_description or "").strip()) < MIN_DESCRIPTION:
            raise AppError("err.description_short", 422, min=MIN_DESCRIPTION)
        if s.require_voice_note and not (wi.audio_key or "").strip():
            raise AppError("err.voice_required", 422)
        if is_team:
            if wi.daily_wage_inr is None:
                raise AppError("err.validation", 422)
            team.wage_floor_check(wi.trade.value, wi.daily_wage_inr, body.city)
    if is_team and len({wi.trade for wi in body.work_items}) != len(body.work_items):
        raise AppError("err.validation", 422)  # one line per trade
    locality = body.locality or services.maps().reverse_locality(body.location_lat, body.location_lng) or body.city
    item_ids = []
    job = Job(customer_id=user.id, location_lat=body.location_lat, location_lng=body.location_lng,
              address_text=body.address_text, city=body.city, locality=locality, start_date=body.start_date,
              scheduled_for=when, time_slot=body.time_slot, kind=body.kind)
    if body.urgent:
        job.urgent, job.urgent_until = True, when + urgent.window()
    db.add(job)
    db.flush()
    for i, w in enumerate(body.work_items):
        item = WorkItem(job_id=job.id, sort_order=i, trade=w.trade, text_description=w.text_description,
                        transcript=w.transcript, description_language=w.description_language,
                        headcount=w.headcount if is_team else 1, days=w.days if is_team else 1,
                        daily_wage_paise=w.daily_wage_inr * 100 if is_team else None,
                        audio_url=w.audio_key, audio_duration_sec=w.audio_duration_sec, audio_size_bytes=w.audio_size_bytes,
                        audio_upload_state=AudioUploadState.uploaded if w.audio_key else None)
        if (w.ai_summary_text or "").strip():
            item.ai_summary_override = {"lang": w.ai_summary_lang or user.language_code, "text": ai.redact(w.ai_summary_text)[:400]}
        db.add(item)
        db.flush()
        item_ids.append(item.id)
        for k, key in enumerate(w.photo_keys):
            db.add(WorkItemPhoto(work_item_id=item.id, photo_url=key, sort_order=k))
    if body.direct_worker_id:
        trust.set_direct(db, user, job, body.direct_worker_id)
    audit(db, actor_id=user.id, action="job.posted", entity="job", entity_id=job.id, items=len(body.work_items), kind=body.kind)
    notified = notify_nearby_workers(db, job)
    db.commit()
    background.add_task(ai.run_for_items, item_ids)  # AI job summary: after the response, never blocks posting
    return {"id": str(job.id), "status": job.status.value, "locality": locality, "notified_workers": notified,
            "direct_until": job.direct_until.isoformat() if job.direct_until else None,
            "urgent": job.urgent, "urgent_until": job.urgent_until.isoformat() if job.urgent_until else None,
            "urgent_fee_inr": s.urgent_fee_inr if job.urgent else 0}


class WorkItemEdit(BaseModel):
    id: uuid.UUID
    text_description: str | None = Field(default=None, max_length=1000)  # None = keep
    transcript: str | None = Field(default=None, max_length=4000)
    description_language: str | None = None
    audio_key: str | None = None                                        # a NEW voice note replaces the old one
    audio_duration_sec: int | None = Field(default=None, ge=1)
    audio_size_bytes: int | None = None
    remove_photo_ids: list[uuid.UUID] = []                              # ids from work_items[].photo_ids
    add_photo_keys: list[str] = []


class JobEditIn(BaseModel):
    work_items: list[WorkItemEdit] = []
    start_date: date | None = None
    scheduled_for: datetime | None = None
    time_slot: str | None = Field(default=None, pattern="^(morning|afternoon|evening|exact)$")
    urgent: bool | None = None


@router.patch("/jobs/{job_id}")
def edit_job(job_id: uuid.UUID, body: JobEditIn, background: BackgroundTasks, user: User = Depends(C), db: Session = Depends(get_db)):
    """Edit a posted job before anyone is hired. Same rules as posting; workers who already quoted are told."""
    job = _own(db, user, job_id)
    out = job_edit.edit_job(db, user, job, body, _validate_schedule)
    db.commit()
    if out.get("changed"):
        background.add_task(ai.run_for_items, [wi.id for wi in job.work_items])  # idempotent: only changed items are re-summarised
    return out


# ------------------------------------------------------------------ AI job summary (preview + correction)
class AiSummarizeIn(BaseModel):
    text: str = Field(default="", max_length=1000)
    trade: Trade
    lang: str | None = None                    # language the customer wrote / spoke in (default: their app language)
    audio_key: str | None = None               # an uploaded voice note (key from /media/upload) -> transcribed when STT is configured
    transcript: str | None = Field(default=None, max_length=4000)
    photo_keys: list[str] = Field(default=[], max_length=5)


def _own_key(user: User, key: str) -> bool:
    return key.startswith("http") or f"/{user.id.hex[:8]}/" in f"/{key}"


@router.post("/ai/summarize")
def ai_summarize(body: AiSummarizeIn, user: User = Depends(C)):
    """Post-job review step: "Workers will see: ...". Nothing is stored. `{available, text, lang, langs, source, details}`;
    `available: false` when AI_SUMMARY_ENABLED is off or nothing could be made (the app then just hides the card)."""
    s = get_settings()
    if not s.ai_summary_enabled:
        return {"available": False}
    keys = [k.strip() for k in [body.audio_key or "", *body.photo_keys] if k and k.strip()]
    if any(not _own_key(user, k) for k in keys):
        raise AppError("err.media_forbidden", 403)
    lang = body.lang or user.language_code
    prov = ai.provider()
    transcript = body.transcript or ""
    if not transcript and body.audio_key and s.speech_provider != "mock":
        try:
            transcript = services.speech().transcribe(services.storage().get(body.audio_key), lang)
        except Exception:
            ai.log.exception("AI preview: transcription failed")
    photos = []
    if prov.uses_images:
        for k in body.photo_keys[: s.ai_max_photos]:
            if k.startswith("http"):
                continue
            try:
                raw = services.storage().get(k)
            except Exception:
                continue
            ext = k.rsplit(".", 1)[-1].lower()
            if len(raw) <= ai._MAX_IMG and ext in ai._MEDIA:
                photos.append((ai._MEDIA[ext], raw))
    res = ai.summarize(ai.AiRequest(trade=body.trade.value, text=body.text, transcript=transcript, lang=lang, photos=photos), prov)
    wi = WorkItem(trade=body.trade, ai_summary=res["summary"], ai_details=res["details"], ai_source=res["source"])  # transient, never added to the session
    v = ai.view(wi, lang, translate=False)
    return {"available": True, **(v or {})}


class AiSummaryOverrideIn(BaseModel):
    text: str = Field(default="", max_length=400)   # empty = go back to the AI summary
    lang: str | None = None                          # language the text is written in (default: the customer's app language)


@router.put("/jobs/{job_id}/work-items/{item_id}/summary")
def set_summary(job_id: uuid.UUID, item_id: uuid.UUID, body: AiSummaryOverrideIn, user: User = Depends(C), db: Session = Depends(get_db)):
    """"Edit summary": the customer's own wording wins over the AI's, for every worker. Only while the job can still be edited."""
    job = _own(db, user, job_id)
    wi = next((x for x in job.work_items if x.id == item_id), None)
    if wi is None:
        raise AppError("err.not_found", 404)
    if not job_edit.can_edit(db, job):
        raise AppError("err.job_not_editable", 409)
    text = ai.redact(body.text)[:400]
    wi.ai_summary_override = {"lang": body.lang or user.language_code, "text": text} if text else None
    audit(db, actor_id=user.id, action="job.summary_edited", entity="job", entity_id=job.id, work_item=str(wi.id), cleared=not text)
    db.commit()
    return {"ai": ai.view(wi, user.language_code)}


@router.get("/jobs/{job_id}/repost")
def repost_job(job_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    """Prefill for "Post again" (cancelled / lapsed job): works with photo keys + voice note, place and description."""
    return job_edit.repost_draft(db, _own(db, user, job_id))


@router.get("/price-estimate")
def price_estimate(trades: str | None = None, locality: str | None = None, city: str | None = None,
                   texts: str | None = Query(None, description="work-card texts, '|'-separated, aligned with `trades`"),
                   job_id: uuid.UUID | None = None, user: User = Depends(C), db: Session = Depends(get_db)):
    """C2 step 4: fair price = unit-rate model (domain/pricing.py: trade rate x quantity parsed from the
    text, x city-tier multiplier), blended with completed-job PriceHistory when it has >= 5 samples.
    The city comes from the job / request; nothing assumes a default city."""
    pairs: list[tuple] = []
    if job_id:
        job = _own(db, user, job_id)
        city = city or job.city
        locality = locality or job.locality
        pairs = [(wi.trade.value, wi.text_description or wi.transcript, ai.effective_details(wi)) for wi in job.work_items]
    elif trades:
        codes = [c.strip() for c in trades.split(",") if c.strip()]
        tx = texts.split("|") if texts is not None else []
        if texts is None:
            codes = list(dict.fromkeys(codes))
        pairs = [(c, (tx[i].strip() or None) if i < len(tx) else None) for i, c in enumerate(codes)]
    out, low_sum, med_sum, high_sum = [], 0, 0, 0
    est = pricing.estimate_items([p for p in pairs if p[0] in Trade._value2member_map_], city)
    for item in est["items"]:
        trade = Trade(item["trade"])
        q = select(PriceHistory.price_paise).where(PriceHistory.trade == trade)
        if city:
            q = q.where(PriceHistory.city == city)
        prices = db.scalars(q.where(PriceHistory.locality == locality)).all() if locality else []
        scope = "locality"
        if len(prices) < 5:
            prices, scope = db.scalars(q).all(), "city" if city else "all"
        if len(prices) < 5 and city:  # new city with no history yet -> national data
            prices, scope = db.scalars(select(PriceHistory.price_paise).where(PriceHistory.trade == trade)).all(), "all"
        item = pricing.blend_with_history(item, [p / 100 for p in prices])
        low_sum, med_sum, high_sum = low_sum + item["low_inr"], med_sum + item["median_inr"], high_sum + item["high_inr"]
        out.append({**item, "samples": len(prices), "scope": scope if len(prices) >= 5 else "model", "city": city,
                    "city_multiplier": pricing.city_multiplier(city)})
    if out:
        low_sum, med_sum, high_sum = pricing.spread(low_sum, med_sum, high_sum)
    return {"items": out, "total_low_inr": low_sum, "total_median_inr": med_sum, "total_high_inr": high_sum,
            "city": city, "platform_fee_inr": fees.hire_fee(city) / 100, "fee_per_day_inr": fees.day_fee(city) / 100,
            "gst_rate_pct": get_settings().gst_rate_pct, "fee_gst_exclusive": True,
            "urgent_fee_inr": get_settings().urgent_fee_inr}


@router.get("/wage-suggestion")
def wage_suggestion(trades: str, city: str | None = None, user: User = Depends(C)):
    """Contractor team posting: suggested daily wage per trade (low <= median <= high) and the legal minimum."""
    codes = [c.strip() for c in trades.split(",") if c.strip() in Trade._value2member_map_]
    return {"city": city, "items": [pricing.day_wage_range(c, city) for c in dict.fromkeys(codes)]}


def _add_matching(db: Session, job: Job, bids: list[Bid], rows: list[dict]) -> None:
    """Best-match fields per quote: match_score, best_match, match_reasons, distance_km, can_come_today."""
    today = flows.today_ist()
    at = job.scheduled_for.astimezone(team.IST).date() if job.scheduled_for else job.start_date
    job_is_today = at <= today
    for b, row in zip(bids, rows):
        wp = b.worker.worker_profile
        km = None
        if wp.home_lat is not None and wp.home_lng is not None:
            km = round(services.maps().distance_km((wp.home_lat, wp.home_lng), (job.location_lat, job.location_lng)), 1)
        resp = max(0.0, (b.created_at - job.created_at).total_seconds() / 60.0)
        busy = False
        if job_is_today:
            other = db.execute(select(Job.scheduled_for, Job.start_date).join(Assignment, Assignment.job_id == Job.id)
                               .where(Assignment.worker_id == b.worker_id, Assignment.released_at.is_(None),
                                      Assignment.job_id != job.id,
                                      Job.status.in_([JobStatus.assigned, JobStatus.in_progress]))).all()
            busy = any((s.astimezone(team.IST).date() if s else d) <= today for s, d in other)
        facts = dict(verdict=row["fair"]["verdict"], rating=wp.overall_rating, rating_count=wp.rating_count,
                     completed_jobs=wp.completed_jobs, distance_km=km, police_verified=row["worker"]["police_verified"],
                     level=row["worker"]["level"], response_min=resp)
        sc, flag = matching.apply_schedule(matching.score(**facts), availability.explicit_state_on(db, b.worker_id, at)
                                           if b.status == BidStatus.pending else None)
        row.update({"match_score": sc, "match_reasons": matching.reasons(**facts), "schedule_flag": flag,
                    "distance_km": km, "can_come_today": matching.can_come_today(job_is_today=job_is_today, distance_km=km, busy_today=busy)})
    matching.mark_best(rows)


@router.get("/jobs/{job_id}")
def job_detail(job_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    """C3/C4. Work items, bids for comparison, assignment tracking + escrow + ratings."""
    job = _own(db, user, job_id)
    a = flows.active_assignment(db, job.id)
    swept = urgent.sweep(db)
    if (a and flows.maybe_auto_confirm(db, a)) or swept:
        db.commit()
    bids = db.scalars(select(Bid).where(Bid.job_id == job.id, Bid.status != BidStatus.withdrawn)
                      .order_by(Bid.quoted_price_paise)).all()
    out = {**job_card(db, job, user.language_code),
           "no_quotes_24h": flows.no_quotes_hint(db, job), "nudged_at": job.nudged_at.isoformat() if job.nudged_at else None,
           "work_items": [work_item_view(db, wi, user.language_code, include_audio=True) for wi in job.work_items],
           "bids": [{"id": str(b.id), "price_inr": b.quoted_price_paise / 100, "status": b.status.value,
                     "created_at": b.created_at.isoformat(), "worker": worker_summary(db, b.worker),
                     "expires_at": b.expires_at.isoformat() if b.expires_at else None, "expired": urgent.quote_expired(b),
                     "warranty_days": trust.warranty_for_quote(job, b.worker),
                     "fair": pricing.fair_check(b.quoted_price_paise / 100, job, b.worker.worker_profile.trades,
                                                _level_mult(b.worker)),
                     "split": flows.quote_split(db, user, job, b) if b.status == BidStatus.pending else None} for b in bids],
           "direct": trust.direct_view(db, job), "can_edit": job_edit.can_edit(db, job),
           "assignment": assignment_view(db, a, user.language_code, viewer="customer") if job.kind != "team" else None,
           "fee_inr": fees.hire_fee(job.city) / 100, "fee_per_day_inr": fees.day_fee(job.city) / 100,
           "gst_rate_pct": get_settings().gst_rate_pct, "card_charge_pct": get_settings().card_charge_pct,
           "advance_pct": get_settings().advance_pct if job.kind != "team" else None,
           "visiting_fee_inr": fees.visiting_fee(job.city) / 100 if job.kind != "team" else 0}
    code, off = offers.best(db, user, job, fees.base_fee(1, job.city))
    out["offer_preview"] = {"code": code, "amount_inr": off / 100} if code else None  # "First booking: no platform fee"
    if job.kind != "team":
        _add_matching(db, job, bids, out["bids"])
        # Best match first (match score: fair price, rating, distance...), NOT cheapest; the app has a "Lowest price" chip.
        rank = {"accepted": 0, "pending": 1}
        out["bids"].sort(key=lambda b: (rank.get(b["status"], 2), -(b.get("match_score") or 0), b["price_inr"]))
    if job.kind == "team":
        out["team"] = team.roster(db, job, user.language_code)
        for b_out, b in zip(out["bids"], bids):
            wi = db.get(WorkItem, b.work_item_id) if b.work_item_id else None
            b_out.update({"trade": wi.trade.value if wi else None, "work_item_id": str(wi.id) if wi else None,
                          "daily_wage_inr": b.quoted_price_paise / 100, "days": wi.days if wi else 1,
                          "min_wage": pricing.min_wage_per_day(wi.trade.value, job.city) if wi else None})
    db.commit()
    return out


@router.post("/jobs/{job_id}/bids/{bid_id}/accept")
def accept(job_id: uuid.UUID, bid_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    job = _own(db, user, job_id)
    bid = db.get(Bid, bid_id)
    if not bid:
        raise AppError("err.not_found", 404)
    if bid.job_id != job.id:
        raise AppError("err.not_found", 404)
    a = flows.accept_bid(db, user, job, bid)
    db.commit()
    p = db.scalar(select(Payment).where(Payment.assignment_id == a.id))
    if p is None:  # cash-wage team site: the hire fee came out of the fee wallet, there is nothing to pay here
        return {"assignment_id": str(a.id), "payment": None, "checkout": None, "wage_mode": "cash",
                "wallet": wallet.view(db, user)}
    # Checkout params for the client (key_id is PUBLIC; the secret never leaves the server).
    return {"assignment_id": str(a.id), "payment": payment_view(p),
            "checkout": {"order_id": p.razorpay_ref, "key_id": services.payment().checkout_key_id(),
                         "amount_paise": p.amount_paise}}


class PayIn(BaseModel):
    method: str = Field("upi", pattern="^(upi|card|netbanking)$")
    razorpay_payment_id: str | None = None
    razorpay_signature: str | None = None
    razorpay_order_id: str | None = None  # team jobs have one order per hired worker


def _checkout(p: Payment, remaining: int) -> dict:
    """Everything the app needs to open Razorpay Checkout. key_id is PUBLIC; the secret never leaves the server."""
    return {"provider": "razorpay", "order_id": p.razorpay_ref, "key_id": services.payment().checkout_key_id(),
            "amount": p.amount_paise, "currency": "INR", "name": "BuildCrew", "description": "Advance + BuildCrew fees" if p.scheme == "advance" else "Work payment (held safely until you rate)",
            "remaining": remaining}


@router.post("/jobs/{job_id}/pay")
def pay(job_id: uuid.UUID, body: PayIn, user: User = Depends(C), db: Session = Depends(get_db)):
    """Payment page → money into escrow. Amount is NOT accepted from the client."""
    job = _own(db, user, job_id)
    live = services.payment().live
    if job.kind == "team":
        unpaid = [p for a in team._assignments(db, job)
                  if (p := db.scalar(select(Payment).where(Payment.assignment_id == a.id))) and p.escrow_state == EscrowState.created]
        if cash.is_cash(job):
            raise AppError("err.cash_job_no_escrow", 409)
        if live and not body.razorpay_payment_id and unpaid:  # start the NEXT worker's checkout
            a0 = db.get(Assignment, unpaid[0].assignment_id)
            flows.prepare_checkout(db, a0, unpaid[0], body.method)
            db.commit()
            return _checkout(unpaid[0], len(unpaid))
        out = team.pay_team(db, user, job, method=body.method, razorpay_payment_id=body.razorpay_payment_id,
                            signature=body.razorpay_signature, razorpay_order_id=body.razorpay_order_id)
        db.commit()
        out["provider"] = "razorpay" if live else "mock"
        out["remaining"] = len(unpaid) - out["count"] if live else 0
        return out
    a = _assignment(db, job)
    if live and not body.razorpay_payment_id:
        p = db.scalar(select(Payment).where(Payment.assignment_id == a.id))
        if p and p.escrow_state == EscrowState.created and a.job.customer_id == user.id:
            flows.prepare_checkout(db, a, p, body.method)  # card adds "Payment charges": a new order when the amount changes
            db.commit()
            return _checkout(p, 1)
    p = flows.pay_escrow(db, user, a, method=body.method,
                         razorpay_payment_id=body.razorpay_payment_id, signature=body.razorpay_signature)
    db.commit()
    return {**payment_view(p), "provider": "razorpay" if live else "mock", "remaining": 0}


class SettleIn(BaseModel):
    quality: int
    timeliness: int
    behaviour: int
    value_for_money: int
    comment: str | None = None


@router.get("/jobs/{job_id}/team")
def team_roster(job_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    """Contractor roster: per worker today's attendance, days worked, amount due, payment state."""
    job = _own(db, user, job_id)
    if job.kind != "team":
        raise AppError("err.not_found", 404)
    return team.roster(db, job, user.language_code)


@router.post("/jobs/{job_id}/team/{assignment_id}/settle")
def team_settle(job_id: uuid.UUID, assignment_id: uuid.UUID, body: SettleIn, user: User = Depends(C), db: Session = Depends(get_db)):
    """Rate one team member (mandatory) -> pay him for the days he worked; unworked days go back to the contractor."""
    job = _own(db, user, job_id)
    a = db.get(Assignment, assignment_id)
    if not a or a.job_id != job.id:
        raise AppError("err.not_found", 404)
    out = team.settle_worker(db, user, job, a, quality=body.quality, timeliness=body.timeliness, behaviour=body.behaviour,
                             value_for_money=body.value_for_money, comment=body.comment)
    db.commit()
    return out


@router.post("/jobs/{job_id}/complete")
def complete(job_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    job = _own(db, user, job_id)
    if job.kind == "team":  # team jobs finish when every worker is settled
        raise AppError("err.team_use_roster", 409)
    flows.complete_work(db, user, _assignment(db, job))
    db.commit()
    return {"status": job.status.value}


class RateIn(BaseModel):
    quality: int
    timeliness: int
    behaviour: int
    value_for_money: int
    comment: str | None = None


@router.post("/jobs/{job_id}/rate")
def rate(job_id: uuid.UUID, body: RateIn, user: User = Depends(C), db: Session = Depends(get_db)):
    """C5. Mandatory rating → releases escrow in the same transaction."""
    job = _own(db, user, job_id)
    a = _assignment(db, job)
    r = flows.rate_worker(db, user, a, quality=body.quality, timeliness=body.timeliness, behaviour=body.behaviour,
                          value_for_money=body.value_for_money, comment=body.comment)
    db.commit()
    p = db.scalar(select(Payment).where(Payment.assignment_id == a.id))
    return {"overall": r.overall, "payment": payment_view(p)}


@router.post("/jobs/{job_id}/release")
def release(job_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    """Exists so the rule is testable/obvious: without a rating this ALWAYS fails."""
    job = _own(db, user, job_id)
    p = flows.release_payment(db, _assignment(db, job), user.id)
    db.commit()
    return payment_view(p)


@router.post("/jobs/{job_id}/cancel")
def cancel(job_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    """Cancel the job. Before a hire: free. Hired but work not started: the hire ends and anything paid is
    refunded IN FULL. Work started: not here - report a problem (support decides). Idempotent."""
    job = _own(db, user, job_id)
    if job.status == JobStatus.cancelled:
        return {"status": "cancelled", "refunded_inr": 0}
    if job.status in (JobStatus.open, JobStatus.bidding):
        transition(db, job, kind="job", field="status", new=JobStatus.cancelled, actor_id=user.id)
        for b in db.scalars(select(Bid).where(Bid.job_id == job.id, Bid.status == BidStatus.pending)):
            transition(db, b, kind="bid", field="status", new=BidStatus.rejected, actor_id=user.id)
        db.commit()
        return {"status": job.status.value, "refunded_inr": 0}
    a = flows.active_assignment(db, job.id)
    if job.status == JobStatus.assigned and a and a.kind == "refix":  # re-fix visit: before the worker sets off
        out = refix_flow.cancel(db, user, a)
        db.commit()
        return out
    if job.status == JobStatus.assigned and a:
        out = flows.customer_cancel_hire(db, user, a, reopen=False)
        db.commit()
        return out
    if job.status == JobStatus.in_progress and a and job.kind != "team" and a.started_at and not a.worker_done_at:
        out = flows.cancel_after_arrival(db, user, a)  # v3: worker came; advance refunded, visiting + platform fee kept
        db.commit()
        return out
    raise AppError("err.job_started_dispute" if job.status == JobStatus.in_progress else "err.job_closed", 409)


@router.post("/jobs/{job_id}/reopen")
def reopen(job_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    """"Choose another worker": ends the current hire (refund if paid) and puts the job back on the market;
    earlier quotes return."""
    job = _own(db, user, job_id)
    a = flows.active_assignment(db, job.id)
    if not a:
        if job.status in (JobStatus.open, JobStatus.bidding):
            return {"status": job.status.value, "refunded_inr": 0}  # idempotent double tap
        raise AppError("err.job_closed", 409)
    if a.kind == "refix":  # a free re-fix is not put on the market; support reassigns it if needed
        raise AppError("err.refix_bad_state", 409)
    out = flows.customer_cancel_hire(db, user, a, reopen=True)
    db.commit()
    return out


@router.post("/jobs/{job_id}/no-show")
def no_show(job_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    """"Worker never arrived": allowed 60 min after the ETA. Refund if paid, job re-opens, worker gets a strike."""
    job = _own(db, user, job_id)
    out = flows.report_no_show(db, user, _assignment(db, job))
    db.commit()
    return out


@router.post("/jobs/{job_id}/nudge")
def nudge(job_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    """No quotes yet: remind nearby workers (max once every 6 h)."""
    flows.nudge_workers(db, user, _own(db, user, job_id))
    db.commit()
    return {"ok": True}


class ReworkIn(BaseModel):
    reasons: list[str] = Field(min_length=1, max_length=5)
    note: str | None = Field(default=None, max_length=1000)
    photos: list[str] = Field(default=[], max_length=5)


@router.post("/jobs/{job_id}/rework")
def rework(job_id: uuid.UUID, body: ReworkIn, user: User = Depends(C), db: Session = Depends(get_db)):
    """"Not done yet - send back" (rounds 1-2). The 3rd disagreement opens a dispute automatically."""
    job = _own(db, user, job_id)
    out = flows.request_rework(db, user, _assignment(db, job), body.reasons, body.note, body.photos)
    db.commit()
    return out


class BalancePaidIn(BaseModel):
    method: str = Field(pattern="^(upi|cash)$")
    utr: str | None = Field(default=None, max_length=40)  # optional 12-digit UPI reference


@router.post("/jobs/{job_id}/balance-paid")
def balance_paid(job_id: uuid.UUID, body: BalancePaidIn, user: User = Depends(C), db: Session = Depends(get_db)):
    """v3: "I've paid Rs X" directly to the worker (UPI / cash). The worker then confirms "Paisa mila" / "Nahi mila"."""
    job = _own(db, user, job_id)
    out = balance.mark_paid(db, user, _assignment(db, job), body.method, body.utr)
    db.commit()
    return out


class DisputeIn(BaseModel):
    reason: str = Field(min_length=5, max_length=2000)


@router.post("/jobs/{job_id}/dispute")
def dispute(job_id: uuid.UUID, body: DisputeIn, user: User = Depends(C), db: Session = Depends(get_db)):
    job = _own(db, user, job_id)
    d = flows.raise_dispute(db, user, _assignment(db, job), body.reason)
    db.commit()
    return {"id": str(d.id), "status": d.status.value}


@router.get("/payments")
def payments(user: User = Depends(C), db: Session = Depends(get_db)):
    """C6 receipts."""
    rows = db.execute(select(Payment, Assignment).join(Assignment, Assignment.id == Payment.assignment_id)
                      .join(Job, Job.id == Assignment.job_id).where(Job.customer_id == user.id)
                      .order_by(Job.created_at.desc())).all()
    out = []
    for p, a in rows:
        wv = trust.warranty_view(db, a)
        out.append({**payment_view(p), "job_id": str(a.job_id), "locality": a.job.locality, "worker_name": a.worker.name,
                    "trades": sorted({wi.trade.value for wi in a.job.work_items}),
                    "warranty_days": wv["days"] if wv else 0, "warranty_until": wv["until"] if wv else None,
                    "assignment_id": str(a.id), "job_kind": a.job.kind})
    return out


@router.get("/workers")
def browse_workers(trade: Trade | None = None, free_on: date | None = None, user: User = Depends(C), db: Session = Depends(get_db)):
    """'Browse workers nearby' — verified, not suspended, best rated first."""
    q = select(User).join(WorkerProfile, WorkerProfile.user_id == User.id).where(
        User.role == Role.worker, WorkerProfile.is_suspended.is_(False), User.kyc_level >= 1)
    if trade:
        q = q.where(WorkerProfile.trades.any(trade.value))
    rows = db.scalars(q.order_by(WorkerProfile.overall_rating.desc()).limit(200)).all()
    if free_on:  # availability calendar: only workers who are not busy that day (half days count as free)
        rows = [w for w in rows if availability.is_free(availability.state_on(db, w, free_on))]
    # best rated first (to 1 decimal); at equal rating the police-verified worker ranks higher ("Verified first" tie-breaker)
    rows = sorted(rows, key=lambda w: (-round(w.worker_profile.overall_rating, 1), w.worker_profile.police_status != "verified",
                                       -w.worker_profile.rating_count))[:50]
    return [{**worker_summary(db, w), "online": w.worker_profile.is_online} for w in rows]


@router.get("/workers/{worker_id}")
def worker_profile(worker_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    w = db.get(User, worker_id)
    if not w or w.role != Role.worker:
        raise AppError("err.not_found", 404)
    wp = w.worker_profile
    return {**worker_summary(db, w), "breakdown": rating_breakdown(db, w.id), "history": worker_history(db, w.id),
            "warranty_record": trust.worker_warranty_record(db, wp), "level_card": levels.level_view(wp),
            "streak": levels.streak(db, w.id)}


@router.get("/favourites")
def favourites(user: User = Depends(C), db: Session = Depends(get_db)):
    """"Your workers": everyone this customer rated 4 or more (real ratings only)."""
    return trust.favourites(db, user)


@router.get("/workers/{worker_id}/rebook")
def rebook_worker(worker_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    """Prefill for "Hire again" from a worker's profile: last job done together (else the latest address)."""
    w = db.get(User, worker_id)
    if not w or w.role != Role.worker or not w.worker_profile:
        raise AppError("err.not_found", 404)
    return trust.rebook_draft(db, user, worker=w)


@router.get("/jobs/{job_id}/rebook")
def rebook_job(job_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    """Prefill for "Hire again" from a past booking: trade, address and last description + the worker who did it."""
    job = _own(db, user, job_id)
    if job.kind == "team":
        raise AppError("err.validation", 422)
    return trust.rebook_draft(db, user, job=job)


@router.post("/jobs/{job_id}/share-trip")
def share_trip(job_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    """Share live trip: a link (https://buildcrew.app/t/<token>) with the worker, his ETA and nothing about the customer."""
    out = trust.share_trip(db, user, _assignment(db, _own(db, user, job_id)))
    db.commit()
    return out


class RefixIn(BaseModel):
    reason: str = Field(min_length=5, max_length=1000)
    photos: list[str] = Field(default=[], max_length=5)
    assignment_id: uuid.UUID | None = None  # team jobs: which worker


@router.post("/jobs/{job_id}/refix")
def refix(job_id: uuid.UUID, body: RefixIn, user: User = Depends(C), db: Session = Depends(get_db)):
    """"Problem came back": inside the warranty window the SAME worker returns for free (a linked re-fix visit)."""
    job = _own(db, user, job_id)
    if job.kind == "team":
        a = db.get(Assignment, body.assignment_id) if body.assignment_id else None
        if not a or a.job_id != job.id:
            raise AppError("err.not_found", 404)
    else:
        a = flows.active_assignment(db, job.id)
        if not a:
            raise AppError("err.hire_cancelled", 409)
    r = trust.request_refix(db, user, a, body.reason, body.photos)
    db.commit()
    return {"job_id": str(r.job_id), "assignment_id": str(r.id), "refix_state": r.refix_state}


def _refix_asg(db: Session, user: User, job_id: uuid.UUID) -> Assignment:
    a = _assignment(db, _own(db, user, job_id))
    if a.kind != "refix":
        raise AppError("err.not_found", 404)
    return a


@router.post("/jobs/{job_id}/refix/confirm")
def refix_confirm(job_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    """Confirm the time the worker proposed for the re-fix visit."""
    a = _refix_asg(db, user, job_id)
    refix_flow.confirm(db, user, a)
    db.commit()
    return {"refix_state": a.refix_state, "slot_start": a.refix_slot_start.isoformat() if a.refix_slot_start else None}


class AnotherTimeIn(BaseModel):
    day: date | None = None    # preferred day (inside the re-fix window), optional
    slot: str | None = Field(default=None, pattern="^(morning|afternoon|evening)$")


@router.post("/jobs/{job_id}/refix/another-time")
def refix_another_time(job_id: uuid.UUID, body: AnotherTimeIn | None = None, user: User = Depends(C), db: Session = Depends(get_db)):
    """"Ask for another time": the worker proposes again (after the 3rd proposal support takes over)."""
    body = body or AnotherTimeIn()
    a = _refix_asg(db, user, job_id)
    st = refix_flow.ask_another_time(db, user, a, body.day, body.slot)
    db.commit()
    return {"refix_state": st}


# ------------------------------------------------------------------ money v2: offers, wage mode, fee wallet, mark present
@router.get("/offers")
def my_offers(user: User = Depends(C), db: Session = Depends(get_db)):
    """Customer Home banner: "First booking: no platform fee" until used; contractor trial."""
    return offers.home_banner(db, user)


class WageModeIn(BaseModel):
    mode: str = Field(pattern="^(escrow|cash)$")


@router.post("/jobs/{job_id}/wage-mode")
def set_wage_mode(job_id: uuid.UUID, body: WageModeIn, user: User = Depends(C), db: Session = Depends(get_db)):
    """Team site: "Pay workers via BuildCrew (UPI)" (escrow) or "Pay workers in cash myself" (fees from the fee wallet)."""
    out = cash.set_wage_mode(db, user, _own(db, user, job_id), body.mode)
    db.commit()
    return out


@router.get("/wallet")
def fee_wallet(user: User = Depends(C), db: Session = Depends(get_db)):
    out = wallet.view(db, user)
    db.commit()
    return out


class TopupIn(BaseModel):
    amount_inr: int = Field(ge=1, le=1_000_000)


@router.post("/wallet/topup")
def wallet_topup(body: TopupIn, user: User = Depends(C), db: Session = Depends(get_db)):
    """Mock provider: credited at once. Live: Razorpay Checkout params; then POST /wallet/topup/verify."""
    out = wallet.topup(db, user, body.amount_inr)
    db.commit()
    return out


class TopupVerifyIn(BaseModel):
    razorpay_order_id: str
    razorpay_payment_id: str
    razorpay_signature: str


@router.post("/wallet/topup/verify")
def wallet_topup_verify(body: TopupVerifyIn, user: User = Depends(C), db: Session = Depends(get_db)):
    out = wallet.confirm_topup(db, user, body.razorpay_order_id, body.razorpay_payment_id, body.razorpay_signature)
    db.commit()
    return out


@router.post("/jobs/{job_id}/team/{assignment_id}/present")
def team_mark_present(job_id: uuid.UUID, assignment_id: uuid.UUID, user: User = Depends(C), db: Session = Depends(get_db)):
    """Contractor marks a worker present today (instead of the start code). Cash site: charges the per-day fee."""
    job = _own(db, user, job_id)
    a = db.get(Assignment, assignment_id)
    if not a or a.job_id != job.id:
        raise AppError("err.not_found", 404)
    out = cash.mark_present(db, user, job, a)
    db.commit()
    return out
