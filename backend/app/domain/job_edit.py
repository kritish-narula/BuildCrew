"""Edit a posted job before anyone is hired (PATCH /customer/jobs/{id}).

Same validations as posting (photos 2-5 per work, description >= 50 characters, a voice note when required, a schedule
that is not in the past, urgent only where allowed). Workers who already quoted are told ("check before your price
stands") and see "Job changed after your quote" until they re-quote (or withdraw); a quote placed after the edit is
current. The first translation cache of an edited description is dropped so every language shows the new text.
"""
import uuid
from datetime import date, datetime, timedelta, timezone
from types import SimpleNamespace

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..audit import audit
from ..config import get_settings
from ..enums import AudioUploadState, BidStatus, JobStatus
from ..errors import AppError
from ..models import Bid, Job, User, WorkItem, WorkItemPhoto
from ..services import ai
from . import flows, trust, urgent
from .notify import notify, notify_nearby_workers

MIN_PHOTOS, MAX_PHOTOS, MIN_DESCRIPTION = 2, 5, 50


def now() -> datetime:
    return datetime.now(timezone.utc)


def can_edit(db: Session, job: Job) -> bool:
    """Single jobs that are still collecting quotes and have no hire."""
    return job.kind == "single" and job.status in (JobStatus.open, JobStatus.bidding) and flows.active_assignment(db, job.id) is None


def job_changed(job: Job, bid: Bid | None) -> bool:
    """True while a pending quote predates the job's last edit (the worker has not re-confirmed his price)."""
    if bid is None or bid.status != BidStatus.pending or not job.edited_at:
        return False
    return job.edited_at > (bid.edit_ack_at or bid.created_at)


def edit_job(db: Session, user: User, job: Job, body, validate_schedule) -> dict:
    """[body] is customer.JobEditIn. [validate_schedule] is customer._validate_schedule (kept in the router with the post rules)."""
    s = get_settings()
    if not can_edit(db, job):
        raise AppError("err.job_not_editable", 409)
    by_id = {wi.id: wi for wi in job.work_items}
    changed: set[str] = set()
    seen: set[uuid.UUID] = set()
    for e in body.work_items:
        wi = by_id.get(e.id)
        if wi is None or e.id in seen:
            raise AppError("err.not_found", 404)
        seen.add(e.id)
        # ---- photos
        drop = set(e.remove_photo_ids)
        if any(p not in {x.id for x in wi.photos} for p in drop):
            raise AppError("err.not_found", 404)
        keep = [p for p in wi.photos if p.id not in drop]
        add = [k.strip() for k in e.add_photo_keys if k and k.strip()]
        if len(keep) + len(add) < MIN_PHOTOS:
            raise AppError("err.photos_required", 422, min=MIN_PHOTOS)
        if len(keep) + len(add) > MAX_PHOTOS:
            raise AppError("err.too_many_photos", 422)
        # ---- description
        if e.text_description is not None:
            text = e.text_description.strip()
            if len(text) < MIN_DESCRIPTION:
                raise AppError("err.description_short", 422, min=MIN_DESCRIPTION)
            if text != (wi.text_description or "").strip():
                wi.text_description = text
                wi.transcript = e.transcript if e.transcript is not None else wi.transcript
                wi.translations = {}  # machine translations are re-made from the new text
                ai.clear(wi)          # the AI summary / details / correction described the old text (re-made in the background)
                changed.add("description")
            if e.description_language:
                wi.description_language = e.description_language
        elif len((wi.text_description or "").strip()) < MIN_DESCRIPTION:
            raise AppError("err.description_short", 422, min=MIN_DESCRIPTION)
        # ---- voice note (new key replaces the old one)
        if e.audio_key and e.audio_key.strip() and e.audio_key != wi.audio_url:
            if e.audio_duration_sec and e.audio_duration_sec > s.audio_max_seconds + 2:
                raise AppError("err.audio_too_long", 422)
            wi.audio_url, wi.audio_duration_sec, wi.audio_size_bytes = e.audio_key, e.audio_duration_sec, e.audio_size_bytes
            wi.audio_upload_state, wi.audio_flagged, wi.audio_muted = AudioUploadState.uploaded, False, False
            if e.transcript is None:
                wi.transcript = None  # the old transcript described the old recording
            wi.translations = {}
            ai.clear(wi)
            changed.add("voice")
        if s.require_voice_note and not (wi.audio_url or "").strip():
            raise AppError("err.voice_required", 422)
        if drop or add:
            for p in list(wi.photos):
                if p.id in drop:
                    wi.photos.remove(p)  # delete-orphan removes the row
            top = max([p.sort_order for p in wi.photos], default=-1)
            for k, key in enumerate(add):
                wi.photos.append(WorkItemPhoto(photo_url=key, sort_order=top + 1 + k))
            changed.add("photos")
    # ---- schedule / urgent
    want_urgent = job.urgent if body.urgent is None else body.urgent
    turned_on = False
    if want_urgent and not urgent.is_live(job):
        if job.direct_worker_id or job.urgent_lapsed_at:  # a "send to one worker first" request / an urgent window that already lapsed
            raise AppError("err.urgent_not_allowed", 422)
        when = now()
        job.urgent, job.urgent_until = True, when + urgent.window()
        job.start_date, job.scheduled_for, job.time_slot = flows.today_ist(), when, "exact"
        changed.add("urgent")
        turned_on = True
    elif not want_urgent and job.urgent:
        job.urgent, job.urgent_until = False, None
        changed.add("urgent")
    if not want_urgent and (body.start_date or body.scheduled_for or body.time_slot):
        start = body.start_date or job.start_date
        if start < flows.today_ist():
            raise AppError("err.date_in_past", 422)
        if start > flows.today_ist() + timedelta(days=365):
            raise AppError("err.date_too_far", 422)
        probe = SimpleNamespace(start_date=start, scheduled_for=body.scheduled_for or job.scheduled_for,
                                time_slot=body.time_slot or job.time_slot)
        when = validate_schedule(probe)
        before = (job.start_date, job.scheduled_for, job.time_slot)
        job.start_date, job.scheduled_for, job.time_slot = start, when, probe.time_slot
        if before != (job.start_date, job.scheduled_for, job.time_slot):
            changed.add("schedule")
    if not changed:
        return {"id": str(job.id), "changed": [], "notified_workers": 0, "edited_at": job.edited_at.isoformat() if job.edited_at else None}
    job.edited_at = now()
    ordered = [c for c in ("photos", "voice", "description", "schedule", "urgent") if c in changed]
    audit(db, actor_id=user.id, action="job.edited", entity="job", entity_id=job.id, changed=ordered)
    told = 0
    for b in db.scalars(select(Bid).where(Bid.job_id == job.id, Bid.status == BidStatus.pending)):
        notify(db, b.worker_id, "job_edited", job_id=job.id, other_user_id=user.id, name=(user.name or "").split(" ")[0] or "Customer")
        told += 1
    if turned_on:
        notify_nearby_workers(db, job)
    return {"id": str(job.id), "changed": ordered, "notified_workers": told, "edited_at": job.edited_at.isoformat()}


def repost_draft(db: Session, job: Job) -> dict:
    """Everything to post this job again (cancelled / lapsed): works with photo KEYS and voice note, place and trade."""
    from ..routers.views import signed
    if job.kind != "single":
        raise AppError("err.validation", 422)
    items = []
    for wi in job.work_items:
        items.append({"trade": wi.trade.value, "text_description": wi.text_description or wi.transcript or "",
                      "description_language": wi.description_language,
                      "photos": [{"key": p.photo_url, "url": signed(p.photo_url)} for p in wi.photos],
                      "audio": {"key": wi.audio_url, "url": signed(wi.audio_url), "duration_sec": wi.audio_duration_sec,
                                "size_bytes": wi.audio_size_bytes} if wi.audio_url else None})
    return {"items": items, "address_text": job.address_text, "lat": job.location_lat, "lng": job.location_lng,
            "city": job.city, "locality": job.locality, "source_job_id": str(job.id)}
