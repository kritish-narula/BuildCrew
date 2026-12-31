"""All persistent entities. Money columns are integer PAISE (suffix _paise).

Additions beyond the written spec (each noted inline): OtpCode, ChatMessage, PriceHistory,
audio moderation flags on WorkItem, and rating sub-scores for the worker→customer direction.
"""
import uuid
from datetime import date, datetime

from sqlalchemy import (
    BigInteger, Boolean, Date, DateTime, Enum, Float, ForeignKey, Index, Integer, SmallInteger,
    String, Text, UniqueConstraint, func, text,
)
from sqlalchemy.dialects.postgresql import ARRAY, JSONB
from sqlalchemy.orm import Mapped, mapped_column, relationship

from .crypto import EncryptedString
from .db import Base
from .enums import (
    AudioUploadState, BidStatus, CustomerType, DisputeStatus, DocStatus, EscrowState, JobStatus,
    RatingDirection, Role, SupportChannel, TicketStatus, Trade,
)


def _pk() -> Mapped[uuid.UUID]:
    return mapped_column(primary_key=True, default=uuid.uuid4)


def _created() -> Mapped[datetime]:
    return mapped_column(DateTime(timezone=True), server_default=func.now(), nullable=False)


def _enum(e):  # store enum *values* as native PG enums with stable names
    return Enum(e, name=e.__name__.lower(), values_callable=lambda x: [m.value for m in x])


class User(Base):
    __tablename__ = "users"
    id: Mapped[uuid.UUID] = _pk()
    phone: Mapped[str] = mapped_column(String(15), unique=True, index=True)
    role: Mapped[Role] = mapped_column(_enum(Role))
    name: Mapped[str | None] = mapped_column(String(120))
    language_code: Mapped[str] = mapped_column(String(5), default="hi")
    kyc_level: Mapped[int] = mapped_column(SmallInteger, default=0)  # 0 phone | 1 name+selfie+UPI | 2 Aadhaar/PAN
    referral_code: Mapped[str | None] = mapped_column(String(16), unique=True, index=True)  # created lazily (domain/referrals.py)
    device_id: Mapped[str | None] = mapped_column(String(64), index=True)  # app install id: referral abuse guard only
    # Notification preferences (domain/notify.py): {"categories": {quotes|work|payments|messages|offers: bool}, "quiet": {...}}
    notif_prefs: Mapped[dict | None] = mapped_column(JSONB)
    created_at: Mapped[datetime] = _created()

    worker_profile: Mapped["WorkerProfile | None"] = relationship(back_populates="user", uselist=False)
    customer_profile: Mapped["CustomerProfile | None"] = relationship(back_populates="user", uselist=False)


class OtpCode(Base):  # addition: backing store for the OTP stub (hash only, never plaintext)
    __tablename__ = "otp_codes"
    id: Mapped[uuid.UUID] = _pk()
    phone: Mapped[str] = mapped_column(String(15), index=True)
    code_hash: Mapped[str] = mapped_column(String(128))
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    attempts: Mapped[int] = mapped_column(SmallInteger, default=0)
    consumed: Mapped[bool] = mapped_column(Boolean, default=False)
    created_at: Mapped[datetime] = _created()


class WorkerProfile(Base):
    __tablename__ = "worker_profiles"
    user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    trades: Mapped[list[str]] = mapped_column(ARRAY(String(20)), default=list)
    selfie_url: Mapped[str | None] = mapped_column(String(500))  # storage KEY, never a public URL
    upi_id: Mapped[str | None] = mapped_column(EncryptedString(400))  # encrypted at rest
    aadhaar_status: Mapped[DocStatus] = mapped_column(_enum(DocStatus), default=DocStatus.not_submitted)
    pan_status: Mapped[DocStatus] = mapped_column(_enum(DocStatus), default=DocStatus.not_submitted)
    eshram_id: Mapped[str | None] = mapped_column(EncryptedString(300))  # encrypted at rest
    # NOTE: Aadhaar/PAN *numbers* are never stored — only verification status (UIDAI rules).
    badges: Mapped[list[str]] = mapped_column(ARRAY(String(40)), default=list)
    overall_rating: Mapped[float] = mapped_column(Float, default=0.0)
    rating_count: Mapped[int] = mapped_column(Integer, default=0)
    is_suspended: Mapped[bool] = mapped_column(Boolean, default=False)
    # additions: feed distance, online KPI, KYC-cap tracking
    home_lat: Mapped[float | None] = mapped_column(Float)
    home_lng: Mapped[float | None] = mapped_column(Float)
    city: Mapped[str | None] = mapped_column(String(60))
    is_online: Mapped[bool] = mapped_column(Boolean, default=False)
    completed_jobs: Mapped[int] = mapped_column(Integer, default=0)
    lifetime_earnings_paise: Mapped[int] = mapped_column(BigInteger, default=0)
    # Level-2 KYC document (image key in private storage; the NUMBER is never stored)
    kyc_doc_type: Mapped[str | None] = mapped_column(String(10))  # aadhaar | pan
    kyc_doc_key: Mapped[str | None] = mapped_column(String(500))
    kyc_note: Mapped[str | None] = mapped_column(String(300))  # rejection reason shown to worker
    strikes: Mapped[int] = mapped_column(SmallInteger, default=0)  # no-shows / penalties
    # Police verification (optional, reviewed by admin / a partner): none | pending | verified | rejected
    police_status: Mapped[str] = mapped_column(String(10), default="none", server_default="none")
    police_requested_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    police_decided_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    police_note: Mapped[str | None] = mapped_column(String(300))
    refix_count: Mapped[int] = mapped_column(Integer, default=0, server_default="0")  # warranty re-fix visits owed
    refix_declines: Mapped[int] = mapped_column(Integer, default=0, server_default="0")  # re-fix requests he said "can't do" to / let lapse
    # Optional GSTIN: a GST-registered worker charges his own GST, so the platform adds no "Govt GST on work" for him
    gstin: Mapped[str | None] = mapped_column(String(15))

    user: Mapped[User] = relationship(back_populates="worker_profile")


class CustomerProfile(Base):
    __tablename__ = "customer_profiles"
    user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    type: Mapped[CustomerType] = mapped_column(_enum(CustomerType), default=CustomerType.homeowner)
    org_name: Mapped[str | None] = mapped_column(String(160))
    gstin: Mapped[str | None] = mapped_column(String(15))  # optional, printed on bills (format-validated)
    billing_address: Mapped[str | None] = mapped_column(String(300))
    overall_rating: Mapped[float] = mapped_column(Float, default=0.0)  # addition: two-way ratings
    rating_count: Mapped[int] = mapped_column(Integer, default=0)

    user: Mapped[User] = relationship(back_populates="customer_profile")


class Job(Base):
    __tablename__ = "jobs"
    id: Mapped[uuid.UUID] = _pk()
    customer_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"), index=True)
    location_lat: Mapped[float] = mapped_column(Float)
    location_lng: Mapped[float] = mapped_column(Float)
    address_text: Mapped[str] = mapped_column(String(300))
    city: Mapped[str] = mapped_column(String(60), index=True)
    locality: Mapped[str] = mapped_column(String(80), index=True)
    start_date: Mapped[date] = mapped_column(Date)
    # Scheduling with time: exact start (ISO datetime, UTC) and/or a slot: morning | afternoon | evening | exact
    scheduled_for: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    time_slot: Mapped[str | None] = mapped_column(String(12))
    # single = one worker quotes for the whole job; team = contractor hires N workers per trade at a daily wage
    kind: Mapped[str] = mapped_column(String(10), default="single", server_default="single")
    status: Mapped[JobStatus] = mapped_column(_enum(JobStatus), default=JobStatus.open, index=True)
    created_at: Mapped[datetime] = _created()
    nudged_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))  # customer reminded nearby workers
    # "Hire again": offered ONLY to this worker until direct_until (or until he declines); then it opens to everyone
    direct_worker_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("users.id"))
    direct_until: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    direct_declined: Mapped[bool] = mapped_column(Boolean, default=False, server_default="false")
    # Urgent / same-day: `urgent` jobs must be hired before `urgent_until`; after that the job falls back to a normal
    # one (`urgent_lapsed_at` set, urgent flag cleared) and the urgent fee is waived / refunded.
    urgent: Mapped[bool] = mapped_column(Boolean, default=False, server_default="false")
    urgent_until: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    urgent_lapsed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    # Set when the customer edits the job before a hire (domain/job_edit.py); quotes older than this show "Job changed after your quote".
    edited_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    # Team jobs only: escrow (wages paid via BuildCrew UPI) | cash (contractor pays wages himself; only fees go through
    # the prepaid fee wallet, see domain/cash.py). Homeowner jobs are always escrow.
    wage_mode: Mapped[str] = mapped_column(String(8), default="escrow", server_default="escrow")

    work_items: Mapped[list["WorkItem"]] = relationship(back_populates="job", order_by="WorkItem.sort_order",
                                                        cascade="all, delete-orphan")
    bids: Mapped[list["Bid"]] = relationship(back_populates="job")


class WorkItem(Base):
    __tablename__ = "work_items"
    id: Mapped[uuid.UUID] = _pk()
    job_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("jobs.id", ondelete="CASCADE"), index=True)
    sort_order: Mapped[int] = mapped_column(SmallInteger, default=0)  # "Work 1, Work 2…"
    trade: Mapped[Trade] = mapped_column(_enum(Trade))
    text_description: Mapped[str | None] = mapped_column(Text)
    transcript: Mapped[str | None] = mapped_column(Text)  # customer-reviewed STT output
    description_language: Mapped[str] = mapped_column(String(5), default="hi")
    # team jobs: `headcount` workers of this trade for `days` days at `daily_wage_paise` each
    headcount: Mapped[int] = mapped_column(SmallInteger, default=1, server_default="1")
    days: Mapped[int] = mapped_column(SmallInteger, default=1, server_default="1")
    daily_wage_paise: Mapped[int | None] = mapped_column(BigInteger)
    # cache of machine translations: {"ta": "...", "bn": "..."} keyed by language
    translations: Mapped[dict] = mapped_column(JSONB, default=dict)
    audio_url: Mapped[str | None] = mapped_column(String(500))  # storage KEY (signed on read)
    audio_duration_sec: Mapped[int | None] = mapped_column(SmallInteger)
    audio_size_bytes: Mapped[int | None] = mapped_column(Integer)  # addition: feed data-size hint
    audio_upload_state: Mapped[AudioUploadState | None] = mapped_column(_enum(AudioUploadState))
    audio_flagged: Mapped[bool] = mapped_column(Boolean, default=False)  # addition: moderation
    audio_muted: Mapped[bool] = mapped_column(Boolean, default=False)    # hidden from worker feed
    # AI job summary (services/ai.py): {"en","hi","en_IN": text (+ cached translations)}, structured details, who made it,
    # the customer's own correction ({"lang","text"}; wins everywhere) and a hash of the inputs (idempotent re-runs).
    ai_summary: Mapped[dict | None] = mapped_column(JSONB)
    ai_details: Mapped[dict | None] = mapped_column(JSONB)
    ai_source: Mapped[str | None] = mapped_column(String(10))  # claude | rules
    ai_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    ai_summary_override: Mapped[dict | None] = mapped_column(JSONB)
    ai_input_hash: Mapped[str | None] = mapped_column(String(64))

    job: Mapped[Job] = relationship(back_populates="work_items")
    photos: Mapped[list["WorkItemPhoto"]] = relationship(order_by="WorkItemPhoto.sort_order",
                                                         cascade="all, delete-orphan")


class WorkItemPhoto(Base):
    __tablename__ = "work_item_photos"
    id: Mapped[uuid.UUID] = _pk()
    work_item_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("work_items.id", ondelete="CASCADE"), index=True)
    photo_url: Mapped[str] = mapped_column(String(500))
    sort_order: Mapped[int] = mapped_column(SmallInteger, default=0)


class Bid(Base):
    __tablename__ = "bids"
    __table_args__ = (UniqueConstraint("job_id", "worker_id", name="uq_bid_job_worker"),)
    id: Mapped[uuid.UUID] = _pk()
    job_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("jobs.id"), index=True)
    worker_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"), index=True)
    quoted_price_paise: Mapped[int] = mapped_column(BigInteger)  # team jobs: the DAILY wage
    work_item_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("work_items.id"))  # team jobs: which trade line
    status: Mapped[BidStatus] = mapped_column(_enum(BidStatus), default=BidStatus.pending)
    client_ref: Mapped[str | None] = mapped_column(String(64), unique=True)  # addition: offline idempotency key
    created_at: Mapped[datetime] = _created()
    expires_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))  # urgent jobs: quote valid for 30 min
    edit_ack_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))  # worker re-confirmed the price after a job edit

    job: Mapped[Job] = relationship(back_populates="bids")
    worker: Mapped[User] = relationship()


class Assignment(Base):
    """One hire. A job has at most ONE ACTIVE assignment (`released_at IS NULL`); a released one
    (worker withdrew / no-show / customer changed worker) stays as history so money trails
    and strikes remain auditable, and the job can be hired out again."""
    __tablename__ = "assignments"
    __table_args__ = (Index("uq_assignment_active_job", "job_id", unique=True,
                            postgresql_where=text("released_at IS NULL AND work_item_id IS NULL")),)
    id: Mapped[uuid.UUID] = _pk()
    job_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("jobs.id"), index=True)  # team jobs: one per hired worker
    work_item_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("work_items.id"))  # team jobs: trade line
    days_planned: Mapped[int] = mapped_column(SmallInteger, default=1, server_default="1")
    worker_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"), index=True)
    accepted_bid_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("bids.id"))
    escrow_status: Mapped[EscrowState] = mapped_column(_enum(EscrowState), default=EscrowState.created)
    started_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    completed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    # Live tracking: worker taps "I'm on my way" → phone shares location → customer sees ETA.
    journey_started_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    worker_lat: Mapped[float | None] = mapped_column(Float)
    worker_lng: Mapped[float | None] = mapped_column(Float)
    worker_loc_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    expected_arrival_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))  # journey start + ETA
    worker_done_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))  # worker says "finished" (current round)
    # Completion disagreement flow (see domain/flows.py)
    proof_photos: Mapped[list[str]] = mapped_column(ARRAY(String(500)), default=list, server_default="{}")
    worker_done_note: Mapped[str | None] = mapped_column(Text)
    rework_count: Mapped[int] = mapped_column(SmallInteger, default=0, server_default="0")  # "send back" rounds used
    rework_open: Mapped[bool] = mapped_column(Boolean, default=False, server_default="false")  # sent back, worker yet to redo
    auto_confirmed: Mapped[bool] = mapped_column(Boolean, default=False, server_default="false")
    # Start-work code: the 4 digits are DERIVED (HMAC of server secret, assignment, nonce, day) - never stored.
    start_code_nonce: Mapped[str | None] = mapped_column(String(32))
    start_code_attempts: Mapped[int] = mapped_column(SmallInteger, default=0, server_default="0")
    start_code_attempts_day: Mapped[str | None] = mapped_column(String(10))
    start_code_locked_until: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    # Warranty re-fix visit: a free linked hire (no payment) for a job that came back
    kind: Mapped[str] = mapped_column(String(10), default="job", server_default="job")  # job | refix
    parent_assignment_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("assignments.id"))
    refix_reason: Mapped[str | None] = mapped_column(Text)
    # Warranty days this hire was SOLD with (frozen at hire; NULL = rows from before 0017 that were never frozen -> live value)
    warranty_days: Mapped[int | None] = mapped_column(SmallInteger)
    # Scheduled re-fix (domain/refix.py). refix_state: requested | proposed | scheduled | worker_declined | escalated | cancelled
    refix_state: Mapped[str | None] = mapped_column(String(16))
    refix_requested_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    refix_respond_by: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))     # worker's 24 h deadline
    refix_reminded_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))    # 12 h reminder sent
    refix_window_until: Mapped[date | None] = mapped_column(Date)                          # last IST date a visit may be on
    refix_slot: Mapped[str | None] = mapped_column(String(10))                             # morning | afternoon | evening | exact
    refix_slot_start: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))     # proposed / scheduled start
    refix_slot_end: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    refix_rounds: Mapped[int] = mapped_column(SmallInteger, default=0, server_default="0")      # times proposed
    refix_reschedules: Mapped[int] = mapped_column(SmallInteger, default=0, server_default="0")  # confirmed time moved
    refix_pref: Mapped[str | None] = mapped_column(String(40))          # customer's "another time" wish: "2027-01-02|evening"
    refix_decline_reason: Mapped[str | None] = mapped_column(String(20))  # busy | unwell | too_far | other
    refix_escalation: Mapped[str | None] = mapped_column(String(20))      # declined | no_response | too_many_rounds | no_show | window_passed
    refix_day_reminded: Mapped[bool] = mapped_column(Boolean, default=False, server_default="false")
    released_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))  # hire ended (not the escrow!)
    release_reason: Mapped[str | None] = mapped_column(String(30))  # customer_changed | worker_withdrew | no_show | cancelled | suspended

    job: Mapped[Job] = relationship()
    worker: Mapped[User] = relationship()


class AssignmentEvent(Base):
    """Append-only completion history shown as a timeline in both apps:
    worker_done · rework_requested · confirmed · auto_confirmed · auto_rated · disputed · released."""
    __tablename__ = "assignment_events"
    id: Mapped[uuid.UUID] = _pk()
    assignment_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("assignments.id", ondelete="CASCADE"), index=True)
    kind: Mapped[str] = mapped_column(String(30))
    actor_role: Mapped[str] = mapped_column(String(10))  # worker | customer | system | admin
    reasons: Mapped[list[str]] = mapped_column(ARRAY(String(30)), default=list, server_default="{}")
    note: Mapped[str | None] = mapped_column(Text)
    photos: Mapped[list[str]] = mapped_column(ARRAY(String(500)), default=list, server_default="{}")
    created_at: Mapped[datetime] = _created()


class Attendance(Base):
    __tablename__ = "attendance"
    id: Mapped[uuid.UUID] = _pk()
    assignment_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("assignments.id"), index=True)
    checkin_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    checkin_lat: Mapped[float] = mapped_column(Float)
    checkin_lng: Mapped[float] = mapped_column(Float)
    checkin_selfie_url: Mapped[str | None] = mapped_column(String(500))
    checkout_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    checkout_lat: Mapped[float | None] = mapped_column(Float)
    checkout_lng: Mapped[float | None] = mapped_column(Float)
    geofence_ok: Mapped[bool] = mapped_column(Boolean, default=True)  # within radius of the job site
    # start code: not_required | verified | pending (offline, nothing to check yet) | failed (wrong code on sync)
    code_status: Mapped[str] = mapped_column(String(12), default="not_required", server_default="not_required")
    offline_synced: Mapped[bool] = mapped_column(Boolean, default=False)  # True = captured offline, synced later
    client_ref: Mapped[str | None] = mapped_column(String(64), unique=True)  # idempotent offline replay


class Rating(Base):
    __tablename__ = "ratings"
    __table_args__ = (UniqueConstraint("assignment_id", "direction", name="uq_rating_once_per_direction"),)
    id: Mapped[uuid.UUID] = _pk()
    assignment_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("assignments.id"), index=True)
    direction: Mapped[RatingDirection] = mapped_column(_enum(RatingDirection))
    rater_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"))
    ratee_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"), index=True)
    # customer → worker
    quality: Mapped[int | None] = mapped_column(SmallInteger)
    timeliness: Mapped[int | None] = mapped_column(SmallInteger)
    behaviour: Mapped[int | None] = mapped_column(SmallInteger)
    value_for_money: Mapped[int | None] = mapped_column(SmallInteger)
    # worker → customer (addition per spec C5 two-way)
    clarity: Mapped[int | None] = mapped_column(SmallInteger)
    timely_payment: Mapped[int | None] = mapped_column(SmallInteger)
    overall: Mapped[float] = mapped_column(Float)  # computed server-side, never trusted from client
    is_auto: Mapped[bool] = mapped_column(Boolean, default=False, server_default="false")  # neutral auto-rating: excluded from averages
    comment: Mapped[str | None] = mapped_column(Text)
    created_at: Mapped[datetime] = _created()


class Payment(Base):
    __tablename__ = "payments"
    id: Mapped[uuid.UUID] = _pk()
    assignment_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("assignments.id"), unique=True)
    amount_paise: Mapped[int] = mapped_column(BigInteger)          # total charged to customer
    platform_fee_paise: Mapped[int] = mapped_column(BigInteger)    # flat fee + take-rate
    worker_payout_paise: Mapped[int] = mapped_column(BigInteger)
    escrow_state: Mapped[EscrowState] = mapped_column(_enum(EscrowState), default=EscrowState.created)
    razorpay_ref: Mapped[str | None] = mapped_column(String(80))       # order id
    transfer_ref: Mapped[str | None] = mapped_column(String(80))       # Route on-hold transfer id
    released_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    method: Mapped[str | None] = mapped_column(String(20))       # upi | card | netbanking
    paid_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    refund_paise: Mapped[int] = mapped_column(BigInteger, default=0)  # used by refund/split
    razorpay_payment_id: Mapped[str | None] = mapped_column(String(80))  # pay_xxx, set when Checkout is verified / webhook lands
    refund_ref: Mapped[str | None] = mapped_column(String(80))           # provider refund id (rfnd_xxx)
    urgent_fee_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")  # part of amount_paise
    created_at: Mapped[datetime] = _created()  # when the customer accepted the quote (pay-on-time score)
    # Referral discount: BuildCrew absorbs it. `amount_paise` is what the customer pays AFTER it; the worker payout is untouched.
    referral_discount_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")
    # Fee model v2 (domain/fees.py). amount = labour + labour_gst + (base_fee - offer) + fee_gst + urgent - referral + card.
    # platform_fee_paise = base_fee - offer (the fee actually earned, GST excluded).
    labour_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")      # worker's price (100% his)
    days: Mapped[int] = mapped_column(SmallInteger, default=1, server_default="1")
    base_fee_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")    # per worker + per extra day
    offer_code: Mapped[str | None] = mapped_column(String(20))   # first_booking | second_booking | contractor_trial
    offer_discount_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")
    fee_gst_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")     # 18% on the platform fee
    # "Govt GST on work": the trade's labour GST rate (trade_settings.labour_gst_bp, 5% default) on the labour of a
    # gst_on_labour trade, collected by BuildCrew as e-commerce operator (CGST s.9(5)) when the worker has no GSTIN.
    # A platform LIABILITY (remitted to govt), never revenue. labour_gst_bp = the rate used (rows before 0016: 1800).
    labour_gst_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")
    labour_gst_bp: Mapped[int] = mapped_column(Integer, default=0, server_default="0")
    card_charge_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")  # "Payment charges" (card only)
    # ---- Payment v3 ("25% advance", single/homeowner jobs; domain/fees.py + domain/balance.py). scheme = full (v2 escrow of
    # the whole price: team jobs + rows from before v3) | advance. For advance rows:
    #   amount = advance + labour_gst (on the FULL price) + (base_fee - offer) + visiting + fee_gst + urgent - referral + card
    #   labour_paise = the worker's FULL price; worker_payout_paise = advance (what BuildCrew holds + pays him);
    #   balance_paise = labour - advance: paid by the customer DIRECTLY to the worker, never through BuildCrew;
    #   platform_fee_paise = base_fee - offer + visiting (BuildCrew revenue, GST excluded); fee_gst on both fees.
    scheme: Mapped[str] = mapped_column(String(8), default="full", server_default="full")
    advance_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")
    balance_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")
    visiting_fee_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")
    # Direct balance payment: customer side ("I've paid") and worker side ("Paisa mila" / "Nahi mila")
    balance_marked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    balance_method: Mapped[str | None] = mapped_column(String(6))        # upi | cash
    balance_utr: Mapped[str | None] = mapped_column(String(40))
    balance_answer: Mapped[str | None] = mapped_column(String(8))        # paid | not_paid (the worker's answer)
    balance_answered_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    balance_reminded_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    balance_dispute_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("disputes.id", ondelete="SET NULL"))
    # how the held advance ended: confirmed | auto | admin_release | admin_refund | refund (cancel / dispute)
    advance_outcome: Mapped[str | None] = mapped_column(String(14))


class Payout(Base):  # addition: worker withdrawals of released earnings to UPI
    __tablename__ = "payouts"
    id: Mapped[uuid.UUID] = _pk()
    worker_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"), index=True)
    amount_paise: Mapped[int] = mapped_column(BigInteger)
    upi_masked: Mapped[str] = mapped_column(String(120))
    status: Mapped[str] = mapped_column(String(20), default="processed")  # processed (manual withdraw) | processing | paid | failed
    provider_ref: Mapped[str | None] = mapped_column(String(80))
    created_at: Mapped[datetime] = _created()
    # same-day pay: sent automatically when an escrow is released
    source: Mapped[str] = mapped_column(String(10), default="withdraw", server_default="withdraw")  # withdraw | auto
    assignment_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("assignments.id"))
    paid_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    notified_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))  # in-app "sent to your UPI" notice shown


class TripShare(Base):
    """A customer's shareable "live trip" link. The token is the only credential: unguessable, expires when
    the worker arrives, after `trip_share_ttl_hours`, or when the hire ends."""
    __tablename__ = "trip_shares"
    id: Mapped[uuid.UUID] = _pk()
    assignment_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("assignments.id", ondelete="CASCADE"), index=True)
    token: Mapped[str] = mapped_column(String(64), unique=True, index=True)
    created_at: Mapped[datetime] = _created()
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class Dispute(Base):
    __tablename__ = "disputes"
    id: Mapped[uuid.UUID] = _pk()
    assignment_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("assignments.id"), index=True)
    raised_by: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"))
    reason: Mapped[str] = mapped_column(Text)
    evidence_refs: Mapped[list[str]] = mapped_column(ARRAY(String(500)), default=list)
    status: Mapped[DisputeStatus] = mapped_column(_enum(DisputeStatus), default=DisputeStatus.open)
    kind: Mapped[str] = mapped_column(String(14), default="work", server_default="work")  # work | cash_unpaid | balance_unpaid ("Nahi mila")
    resolution: Mapped[str | None] = mapped_column(Text)
    resolved_by: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("users.id"))
    resolved_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    created_at: Mapped[datetime] = _created()


class ChatMessage(Base):  # addition: chat logs are dispute evidence (A4)
    __tablename__ = "chat_messages"
    id: Mapped[uuid.UUID] = _pk()
    job_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("jobs.id"), index=True)
    sender_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"))
    recipient_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"))
    body: Mapped[str] = mapped_column(Text)
    created_at: Mapped[datetime] = _created()
    read_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))  # set when the recipient opens the thread


class SupportTicket(Base):
    __tablename__ = "support_tickets"
    id: Mapped[uuid.UUID] = _pk()
    user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"), index=True)
    channel: Mapped[SupportChannel] = mapped_column(_enum(SupportChannel))
    subject: Mapped[str] = mapped_column(String(200))
    status: Mapped[TicketStatus] = mapped_column(_enum(TicketStatus), default=TicketStatus.open)
    transcript: Mapped[str | None] = mapped_column(Text)
    created_at: Mapped[datetime] = _created()


class PriceHistory(Base):  # addition: feeds the C2 Step 4 Fair Price Estimate
    __tablename__ = "price_history"
    __table_args__ = (Index("ix_price_trade_locality", "trade", "city", "locality"),)
    id: Mapped[uuid.UUID] = _pk()
    trade: Mapped[Trade] = mapped_column(_enum(Trade))
    city: Mapped[str] = mapped_column(String(60))
    locality: Mapped[str] = mapped_column(String(80))
    price_paise: Mapped[int] = mapped_column(BigInteger)
    work_summary: Mapped[str | None] = mapped_column(String(200))
    completed_on: Mapped[date] = mapped_column(Date)


class AuditLog(Base):
    __tablename__ = "audit_logs"
    id: Mapped[uuid.UUID] = _pk()
    actor_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("users.id"))  # None = system
    action: Mapped[str] = mapped_column(String(80), index=True)
    entity: Mapped[str] = mapped_column(String(40), index=True)
    entity_id: Mapped[str] = mapped_column(String(64), index=True)
    meta: Mapped[dict] = mapped_column("metadata", JSONB, default=dict)  # "metadata" is reserved on Base
    created_at: Mapped[datetime] = _created()


class Notification(Base):
    """In-app notification centre + source for push. Text is NOT stored: `kind` + `params` are rendered with the
    reader's language at list time (i18n keys `notif.<kind>.title` / `notif.<kind>.body`)."""
    __tablename__ = "notifications"
    __table_args__ = (Index("ix_notif_user_created", "user_id", "created_at"),)
    id: Mapped[uuid.UUID] = _pk()
    user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    kind: Mapped[str] = mapped_column(String(30))
    params: Mapped[dict] = mapped_column(JSONB, default=dict)
    job_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("jobs.id", ondelete="SET NULL"))
    assignment_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("assignments.id", ondelete="SET NULL"))
    other_user_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("users.id", ondelete="SET NULL"))  # chat peer
    read_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    created_at: Mapped[datetime] = _created()


class SyncEvent(Base):
    """Per-user change feed behind GET /sync. `seq` is the cursor. Rows are written automatically (domain/sync.py)
    whenever a job / bid / assignment / payment / chat message / payout / notification a user can see changes."""
    __tablename__ = "sync_events"
    __table_args__ = (Index("ix_sync_user_seq", "user_id", "seq"),)
    seq: Mapped[int] = mapped_column(BigInteger, primary_key=True, autoincrement=True)
    user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"))
    entity: Mapped[str] = mapped_column(String(12))  # job | assignment | chat | earnings | notification
    entity_id: Mapped[str | None] = mapped_column(String(64))
    created_at: Mapped[datetime] = _created()


class PushToken(Base):
    __tablename__ = "push_tokens"
    id: Mapped[uuid.UUID] = _pk()
    user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    token: Mapped[str] = mapped_column(String(300), unique=True)
    platform: Mapped[str] = mapped_column(String(10), default="android")
    created_at: Mapped[datetime] = _created()
    last_seen_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())


class WebhookEvent(Base):
    """Razorpay delivers webhooks at-least-once; the event id is the idempotency key."""
    __tablename__ = "webhook_events"
    id: Mapped[str] = mapped_column(String(80), primary_key=True)
    event: Mapped[str] = mapped_column(String(40))
    created_at: Mapped[datetime] = _created()


class WorkerAvailability(Base):
    """One row per worker-day that differs from the default (Mon-Sat available, Sunday rest).
    state: available | half_am | half_pm | busy.  source: manual (worker tapped it) | job (a hire booked it)."""
    __tablename__ = "worker_availability"
    __table_args__ = (UniqueConstraint("worker_id", "day", name="uq_worker_avail_day"),)
    id: Mapped[uuid.UUID] = _pk()
    worker_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    day: Mapped[date] = mapped_column(Date)
    state: Mapped[str] = mapped_column(String(10))
    source: Mapped[str] = mapped_column(String(10), default="manual", server_default="manual")
    assignment_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("assignments.id", ondelete="SET NULL"))
    updated_at: Mapped[datetime] = _created()


class Referral(Base):
    """referrer invited referee with `code`. status: joined -> first_job_done -> reward_paid."""
    __tablename__ = "referrals"
    id: Mapped[uuid.UUID] = _pk()
    referrer_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    referee_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), unique=True)  # referred once
    code: Mapped[str] = mapped_column(String(16))
    role: Mapped[str] = mapped_column(String(10))  # worker | customer (both sides share it)
    status: Mapped[str] = mapped_column(String(14), default="joined", server_default="joined")
    referee_device: Mapped[str | None] = mapped_column(String(64), index=True)
    referrer_reward_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")
    referee_reward_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")
    created_at: Mapped[datetime] = _created()
    first_job_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    rewarded_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class WalletCredit(Base):
    """Money BuildCrew owes a user because of a referral.
    worker_referral: counts as released earnings (withdrawable).  customer_referral / new_customer_discount:
    taken off ONE later payment (reserved on `payment_id` when the hire is made, freed again if the hire ends)."""
    __tablename__ = "wallet_credits"
    id: Mapped[uuid.UUID] = _pk()
    user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    kind: Mapped[str] = mapped_column(String(24))
    amount_paise: Mapped[int] = mapped_column(BigInteger)
    referral_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("referrals.id", ondelete="SET NULL"))
    payment_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("payments.id", ondelete="SET NULL"))
    created_at: Mapped[datetime] = _created()


class Bill(Base):
    """Issued bill number for a job (customer bill) or one worker's settlement. The CONTENT is rebuilt from the
    payment rows each time; only the number is stored, so a bill can be downloaded again and stays the same."""
    __tablename__ = "bills"
    __table_args__ = (UniqueConstraint("fy", "seq", name="uq_bill_fy_seq"),
                      UniqueConstraint("job_id", "assignment_id", name="uq_bill_scope"),
                      Index("uq_bill_job_scope", "job_id", unique=True, postgresql_where=text("assignment_id IS NULL")))
    id: Mapped[uuid.UUID] = _pk()
    bill_no: Mapped[str] = mapped_column(String(24), unique=True, index=True)  # BC-2627-000012
    fy: Mapped[str] = mapped_column(String(4))
    seq: Mapped[int] = mapped_column(Integer)
    job_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("jobs.id", ondelete="CASCADE"), index=True)
    assignment_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("assignments.id", ondelete="CASCADE"))
    issued_at: Mapped[datetime] = _created()


class WorkerJobMark(Base):
    """A worker's private mark on a job: `hidden` ("not interested", optional reason: too_far | low_pay | not_my_work;
    the job leaves his feed) or `saved` ("save for later", shown in his To-do). One row per (worker, job, kind)."""
    __tablename__ = "worker_job_marks"
    __table_args__ = (UniqueConstraint("worker_id", "job_id", "kind", name="uq_worker_job_mark"),)
    id: Mapped[uuid.UUID] = _pk()
    worker_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    job_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("jobs.id", ondelete="CASCADE"), index=True)
    kind: Mapped[str] = mapped_column(String(8))  # hidden | saved
    reason: Mapped[str | None] = mapped_column(String(16))
    created_at: Mapped[datetime] = _created()


class CityConfig(Base):
    """Per-city fees + minimum daily wages (Fair Wage Shield). Admin-editable; the `default` row covers every other city.
    Fees are PAISE, wages RUPEES per 8-hour day (they feed domain/pricing.py, which works in rupees)."""
    __tablename__ = "city_configs"
    key: Mapped[str] = mapped_column(String(40), primary_key=True)   # lower-case city key: delhi | gurgaon | default ...
    display_name: Mapped[str] = mapped_column(String(60))
    state_code: Mapped[str | None] = mapped_column(String(2))        # GST state code: DL=07, HR=06, UP=09, PB=03
    fee_per_worker_paise: Mapped[int] = mapped_column(BigInteger)
    fee_per_day_paise: Mapped[int] = mapped_column(BigInteger)
    visiting_fee_paise: Mapped[int] = mapped_column(BigInteger, default=2000, server_default="2000")  # payment v3: single jobs
    visit_bonus_paise: Mapped[int] = mapped_column(BigInteger, default=2000, server_default="2000")    # MAX worker bonus (x stars/5)
    min_wage_unskilled_inr: Mapped[int] = mapped_column(Integer)
    min_wage_semi_skilled_inr: Mapped[int] = mapped_column(Integer)
    min_wage_skilled_inr: Mapped[int] = mapped_column(Integer)
    note: Mapped[str | None] = mapped_column(String(200))            # e.g. "placeholder - confirm"
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())


class TradeSetting(Base):
    """Per-trade tax flags. gst_on_labour: the platform adds "Govt GST on work" at labour_gst_bp (default 500 = 5%:
    CGST s.9(5) house-keeping services such as plumbing/carpentry via an ECO) on this trade's labour (pending CA confirmation)."""
    __tablename__ = "trade_settings"
    trade: Mapped[str] = mapped_column(String(20), primary_key=True)
    gst_on_labour: Mapped[bool] = mapped_column(Boolean, default=False)
    labour_gst_bp: Mapped[int] = mapped_column(Integer, default=500, server_default="500")
    # Free re-fix guarantee for this trade (0 = none). Frozen on each hire (assignments.warranty_days) at hire time.
    warranty_days: Mapped[int] = mapped_column(SmallInteger, default=0, server_default="0")
    note: Mapped[str | None] = mapped_column(String(200))
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())


class FeeWallet(Base):
    """Contractor's prepaid fee wallet (cash-wage team jobs): platform fees are debited from it, wages never touch it."""
    __tablename__ = "fee_wallets"
    user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    balance_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())


class WalletTxn(Base):
    """Fee wallet ledger. amount_paise is SIGNED (top-up +, fee -). kind: topup | hire_fee | day_fee.
    For fees: fee_paise + gst_paise = -amount_paise (offer_paise = what a launch offer waived). status: pending (top-up
    awaiting Razorpay) | done. Day fees are unique per (assignment, day): a replayed check-in never charges twice."""
    __tablename__ = "wallet_txns"
    __table_args__ = (Index("uq_wallet_day_fee", "assignment_id", "kind", "day", unique=True,
                            postgresql_where=text("kind IN ('hire_fee', 'day_fee')")),)
    id: Mapped[uuid.UUID] = _pk()
    user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    kind: Mapped[str] = mapped_column(String(10))
    amount_paise: Mapped[int] = mapped_column(BigInteger)
    fee_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")
    gst_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")
    offer_code: Mapped[str | None] = mapped_column(String(20))
    offer_paise: Mapped[int] = mapped_column(BigInteger, default=0, server_default="0")
    job_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("jobs.id", ondelete="SET NULL"))
    assignment_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("assignments.id", ondelete="SET NULL"))
    day: Mapped[date | None] = mapped_column(Date)
    status: Mapped[str] = mapped_column(String(8), default="done", server_default="done")
    ref: Mapped[str | None] = mapped_column(String(80))           # Razorpay order id (top-ups)
    created_at: Mapped[datetime] = _created()


class WageConfirm(Base):
    """Cash-wage team jobs: the worker answers "Did you get paid Rs X?" per worked day. not_paid opens a cash_unpaid
    complaint (Dispute) that lowers the contractor's pays-on-time score."""
    __tablename__ = "wage_confirms"
    __table_args__ = (UniqueConstraint("assignment_id", "day", name="uq_wage_confirm_day"),)
    id: Mapped[uuid.UUID] = _pk()
    assignment_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("assignments.id", ondelete="CASCADE"), index=True)
    day: Mapped[date] = mapped_column(Date)
    amount_paise: Mapped[int] = mapped_column(BigInteger)
    status: Mapped[str] = mapped_column(String(8))   # paid | not_paid
    dispute_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("disputes.id", ondelete="SET NULL"))
    created_at: Mapped[datetime] = _created()
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())


class VisitBonus(Base):
    """Payment v3: the worker's share of a single job's visiting fee, paid MONTHLY. max_paise = city visit_bonus (default
    Rs 20, <= visiting fee); amount_paise = max x stars / 5 once the rating is final (until then = max, "up to").
    basis: None (pending rating) | rating (customer's stars) | auto (never rated: 48 h neutral auto-rating) |
    cancel (customer cancelled after arrival: full max) | legacy (earned before v1.1.1: flat amount).
    status: pending (job running) | earned (job done + balance confirmed, or customer cancelled after arrival) |
    forfeited (re-fix / dispute lost / no-show / worker cancelled; admin may restore) | paid (in a monthly payout)."""
    __tablename__ = "visit_bonuses"
    id: Mapped[uuid.UUID] = _pk()
    assignment_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("assignments.id", ondelete="CASCADE"), unique=True)
    worker_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"), index=True)
    amount_paise: Mapped[int] = mapped_column(BigInteger)
    max_paise: Mapped[int | None] = mapped_column(BigInteger)
    stars: Mapped[float | None] = mapped_column(Float)
    basis: Mapped[str | None] = mapped_column(String(8))
    status: Mapped[str] = mapped_column(String(10), default="pending")
    reason: Mapped[str | None] = mapped_column(String(20))      # forfeit reason: refix | dispute | no_show | worker_cancelled
    month: Mapped[str | None] = mapped_column(String(7), index=True)  # IST month it was earned: 2026-12
    earned_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    payout_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("payouts.id", ondelete="SET NULL"))
    created_at: Mapped[datetime] = _created()
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())
