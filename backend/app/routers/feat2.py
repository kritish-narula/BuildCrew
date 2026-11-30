"""feat2: worker availability calendar, referrals, bills (GST invoices) + the public bill check."""
import html
import uuid
from datetime import date

from fastapi import APIRouter, Depends, Request
from fastapi.responses import HTMLResponse
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from ..db import get_db
from ..domain import availability, billing, referrals
from ..enums import Role
from ..errors import AppError
from ..models import Assignment, Job, User
from ..security import client_ip, current_user, rate_limit, require

worker_router = APIRouter(prefix="/worker", tags=["availability"])
me_router = APIRouter(prefix="/me", tags=["referrals"])
customer_router = APIRouter(prefix="/customer", tags=["bills"])
public_router = APIRouter(tags=["public"])
W, C = require(Role.worker), require(Role.customer)


# ------------------------------------------------------------------ availability
def _avail_out(db: Session, user: User) -> dict:
    return {"horizon_days": availability.get_horizon(), "online": bool(user.worker_profile.is_online),
            "days": availability.states(db, user, None, availability.get_horizon())}


class DayIn(BaseModel):
    day: date
    state: str = Field(pattern="^(available|half_am|half_pm|busy)$")


class AvailabilityIn(BaseModel):
    days: list[DayIn] = Field(min_length=1, max_length=31)


@worker_router.get("/availability")
def get_availability(user: User = Depends(W), db: Session = Depends(get_db)):
    return _avail_out(db, user)


@worker_router.put("/availability")
def put_availability(body: AvailabilityIn, user: User = Depends(W), db: Session = Depends(get_db)):
    """Set one or many days (quick actions send several at once). Days booked by a hire answer 409 err.day_booked."""
    availability.set_days(db, user, [(d.day, d.state) for d in body.days])
    db.commit()
    return _avail_out(db, user)


# ------------------------------------------------------------------ referrals
class ApplyIn(BaseModel):
    code: str = Field(min_length=3, max_length=16)
    device_id: str | None = Field(default=None, max_length=64)


@me_router.get("/referral")
def my_referral(user: User = Depends(current_user), db: Session = Depends(get_db)):
    if user.role == Role.admin:
        raise AppError("err.forbidden", 403)
    out = referrals.view(db, user)
    db.commit()
    return out


@me_router.post("/referral/apply")
def apply_referral(body: ApplyIn, user: User = Depends(current_user), db: Session = Depends(get_db)):
    if user.role == Role.admin:
        raise AppError("err.forbidden", 403)
    ref = referrals.apply_code(db, user, body.code, body.device_id)
    db.commit()
    return {"ok": True, "status": ref.status, "role": ref.role, "rules": referrals.rules(ref.role)}


# ------------------------------------------------------------------ bills
@customer_router.get("/jobs/{job_id}/bill")
def job_bill(job_id: uuid.UUID, assignment_id: uuid.UUID | None = None, user: User = Depends(C), db: Session = Depends(get_db)):
    """Bill data (JSON, paise). Single job: one bill. Team site: one consolidated bill, or one worker's settlement
    with ?assignment_id=. The number is issued on first request and never changes."""
    job = db.get(Job, job_id)
    if not job or job.customer_id != user.id:
        raise AppError("err.not_found", 404)
    a = None
    if assignment_id:
        a = db.get(Assignment, assignment_id)
        if not a or a.job_id != job.id:
            raise AppError("err.not_found", 404)
    out = billing.build_bill(db, user, job, a)
    db.commit()
    return out


@public_router.get("/public/bill/{number}")
def public_bill(number: str, request: Request, db: Session = Depends(get_db)):
    """Verify a bill number (what the QR on the PDF opens). Says nothing about who or how much."""
    rate_limit(f"bill:{client_ip(request)}", 60, 60)
    return billing.public_check(db, number)


@public_router.get("/b/{number}", response_class=HTMLResponse)
def public_bill_page(number: str, request: Request, db: Session = Depends(get_db)):
    rate_limit(f"bill:{client_ip(request)}", 60, 60)
    try:
        d = billing.public_check(db, number)
    except AppError:
        return HTMLResponse("<!doctype html><meta charset=utf-8><meta name=viewport content='width=device-width'>"
                            "<body style='font-family:sans-serif;padding:24px'><h2>Bill not found</h2>"
                            "<p>This bill number was not issued by BuildCrew.</p></body>", status_code=404,
                            headers={"X-Robots-Tag": "noindex"})
    e = html.escape
    return HTMLResponse(f"<!doctype html><meta charset=utf-8><meta name=viewport content='width=device-width,initial-scale=1'>"
                        f"<meta name=robots content=noindex><body style='font-family:sans-serif;padding:24px;max-width:480px;margin:auto'>"
                        f"<h2>&#9989; Genuine BuildCrew bill</h2><p><b>{e(d['bill_no'])}</b></p><p>Issued on {e(d['issued_on'])}</p>"
                        f"<p style='color:#666'>Issued by BuildCrew</p></body>",
                        headers={"X-Robots-Tag": "noindex", "Referrer-Policy": "no-referrer"})
