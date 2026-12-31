"""Central configuration. Every business knob lives here and is overridable via env vars.

Money is stored in PAISE (integer) everywhere to avoid float rounding; config is in rupees
for readability and converted at the edge.
"""
from functools import lru_cache

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", extra="ignore")

    env: str = "dev"  # dev | staging | prod
    database_url: str = "postgresql+psycopg://postgres:postgres@localhost:5432/buildcrew"
    jwt_secret: str = "dev-only-change-me-0123456789abcdef0123"
    # Fernet key for field-level encryption of PII (UPI ID, eShram ID). Generate with:
    #   python -c "from cryptography.fernet import Fernet;print(Fernet.generate_key().decode())"
    data_encryption_key: str = "xY3v0J6m1dU6Qm0uVZr1o7mJ0pS9x3c2HkzPqM8nE1Q="  # dev only
    otp_requests_per_hour: int = 5
    support_phone: str = "+917973493558"  # SUPPORT_PHONE; shown in policy boxes, dispute messages, /meta/config
    jwt_ttl_hours: int = 24 * 30  # workers on shared phones shouldn't re-login often
    public_base_url: str = "http://localhost:8000"
    cors_origins: str = "http://localhost:5173,http://localhost:3000"

    # --- Auth / OTP -------------------------------------------------------------------
    otp_ttl_seconds: int = 300
    otp_resend_after_seconds: int = 30
    otp_max_attempts: int = 5
    dev_fixed_otp: str = "123456"  # only honoured when env == "dev"

    # --- Fees (owner spec v2, see domain/fees.py) ------------------------------------------
    # Worker keeps 100% of his price: there is NO take rate. The customer pays a platform fee PER WORKER
    # (= per assignment) + a per-day fee for every day after the first, GST-EXCLUSIVE (18% added on top).
    # These are the DEFAULT-city values; each city row in `city_configs` (admin-editable) overrides them.
    fee_per_worker_inr: int = 30
    fee_per_day_inr: int = 5
    # Card payments: a separate "Payment charges" line (% of the amount); UPI has no extra charge.
    card_charge_pct: float = 2.0
    # --- Payment v3 (homeowner / single jobs, domain/fees.py + domain/balance.py) -----------------
    # Upfront online: advance_pct% of the worker's price (HELD for the worker) + visiting fee (city config) + platform fee
    # + GST on both fees (+ Govt GST on work on the FULL price). The rest is paid by the customer DIRECTLY to the worker.
    advance_pct: int = 25
    visiting_fee_inr: int = 20                # default for new city rows; each city row has its own visiting fee
    visit_bonus_inr: int = 20                 # MAX visit bonus per job (<= visiting fee); the worker gets max x stars/5, monthly
    visit_bonus_auto_stars: float = 5.0       # stars used for the bonus when the customer never rates (48 h neutral auto-rating)
    balance_auto_release_hours: int = 48      # customer said "paid", worker silent this long -> advance released to him
    balance_reminder_hours: int = 24          # work done, customer has not said "paid" this long -> reminder
    balance_unpaid_block_open: int = 2        # this many OPEN "Nahi mila" balance disputes block new job posts
    # --- Launch offers (domain/offers.py): one per phone number AND per device id; never stacked with a referral discount
    offer_first_booking_cap_inr: int = 50     # first booking: platform fee waived up to this much (whole booking)
    offer_second_booking_inr: int = 25        # second booking paid within N days of the first: this much off the fee
    offer_second_booking_days: int = 30
    contractor_trial_days: int = 7            # contractors: no platform fees for N days from their first team hire
    # --- Contractor cash wages + prepaid fee wallet (domain/wallet.py, domain/cash.py)
    wallet_topup_min_inr: int = 100
    wallet_topup_max_inr: int = 50_000
    cash_unpaid_block_open: int = 3           # this many OPEN "Nahi mila" reports block new cash hires
    # --- Insurance (partner not signed yet: product side only)
    insurance_enabled: bool = True
    insurance_partner_live: bool = False      # false: app shows "Cover starts when our insurance partner goes live"
    insurance_cover_inr: int = 200_000
    pmsby_premium_inr: int = 20               # govt PMSBY accident cover tip (Rs 20 / year)

    # --- Urgent / same-day jobs -----------------------------------------------------------
    urgent_fee_inr: int = 49                # URGENT_FEE: added to the customer's total at payment
    urgent_window_minutes: int = 120        # must be hired within this long, else the job falls back to normal
    urgent_quote_ttl_minutes: int = 30      # an urgent quote expires after this
    urgent_radius_km: float = 5.0           # only online workers this close are alerted
    # --- Customer reliability score (shown to workers) -------------------------------------
    pay_on_time_hours: int = 3              # paid within this long after accepting a quote = "on time"

    # --- Progressive KYC ----------------------------------------------------------------
    # Level 2 (Aadhaar/PAN) is demanded only when lifetime earnings approach this cap.
    kyc_l2_earnings_cap_inr: int = 50_000
    kyc_l2_prompt_ratio: float = 0.8  # start nudging at 80% of the cap
    # Progressive KYC: a phone-verified (L0) worker can browse, listen and BID. Level 1
    # (name+selfie+UPI) is asked only once a customer accepts his bid — i.e. when there is money
    # to send him. Level 2 only near the earnings cap.
    kyc_l1_required_before_assignment: bool = True

    # --- Trust & worker growth -------------------------------------------------------------
    start_code_max_attempts: int = 5
    start_code_lock_minutes: int = 10
    trip_share_ttl_hours: int = 6
    direct_request_hours: int = 2
    max_refix_per_job: int = 2
    # Scheduled re-fix (see domain/refix.py): the worker proposes a day + slot, the customer confirms.
    refix_schedule_days: int = 3            # a re-fix can be scheduled up to this many days after the request (IST dates)
    refix_response_hours: int = 24          # the worker must answer (choose a time / can't do it) within this long
    refix_reminder_hours: int = 12          # ... with a reminder at this point
    refix_max_rounds: int = 3               # time proposals before support takes over
    refix_max_reschedules: int = 1          # the worker may move a confirmed time once (before the slot starts)
    refix_start_early_hours: int = 2        # "Start journey" opens this long before the slot starts
    refix_noshow_grace_min: int = 60        # "Report not arrived" after the slot end + this
    public_trip_base_url: str = "https://buildcrew.app/t"
    # Same-day pay: payouts go to UPI as soon as the escrow is released. "mock" settles after a few seconds;
    # a real RazorpayX adapter replaces it (see services/payout.py).
    payout_provider: str = "auto"          # auto (razorpayx if RAZORPAYX_ACCOUNT_NUMBER + keys set, else mock) | mock | razorpayx
    payout_mock_settle_seconds: int = 5
    # Skill ladder (ordered). A worker is at the HIGHEST level whose rules all hold. `max_refix_rate` is
    # re-fixes / completed jobs. `fair_multiplier` scales the fair-wage band suggested to that worker (never the legal minimum).
    skill_levels: list[dict] = [
        {"code": "helper", "min_jobs": 0, "min_rating": 0.0, "max_refix_rate": None, "fair_multiplier": 1.0},
        {"code": "semi_skilled", "min_jobs": 5, "min_rating": 4.0, "max_refix_rate": None, "fair_multiplier": 1.0},
        {"code": "skilled", "min_jobs": 20, "min_rating": 4.3, "max_refix_rate": None, "fair_multiplier": 1.1},
        {"code": "master", "min_jobs": 60, "min_rating": 4.6, "max_refix_rate": 0.05, "fair_multiplier": 1.25},
    ]

    # --- Referrals, availability, bills (feat2) ----------------------------------------------
    referral_link_base: str = "https://buildcrew.app/r"
    referral_worker_reward_inr: int = 50       # worker refers worker: BOTH get this, after the new worker's first completed job
    referral_customer_discount_inr: int = 100  # new customer: off the first job (BuildCrew absorbs it)
    referral_customer_credit_inr: int = 100    # referring customer: off their next job, after the new customer's first completed job
    referral_max_rewards: int = 20             # paid referrals per referrer
    availability_horizon_days: int = 14
    platform_legal_name: str = "BuildCrew"
    platform_gstin: str = ""                   # printed on bills when set
    platform_address: str = ""
    platform_gst_state_code: str = "27"        # IGST instead of CGST+SGST when the customer's GSTIN is from another state
    platform_fee_sac: str = "998599"           # service accounting code printed beside the platform fee (confirm with your CA)
    gst_rate_pct: int = 18                     # GST on BuildCrew's own fees (platform fee + visiting fee)
    labour_gst_bp: int = 500                   # default "Govt GST on work" rate (5% = 500 bp) for a newly flagged trade
    bill_verify_base_url: str = "https://buildcrew.app/b"

    # --- Audio ------------------------------------------------------------------------
    audio_max_seconds: int = 120
    # Most workers can't read, so every work card needs a voice note (REQUIRE_VOICE_NOTE=false to relax, e.g. in tests)
    require_voice_note: bool = True
    audio_soft_prompt_seconds: int = 60
    audio_target_kbps: int = 20  # Opus voice profile, 16–24 kbps band
    signed_url_ttl_seconds: int = 600
    worker_feed_radius_km: float = 15.0

    # --- AI job summaries (services/ai.py) --------------------------------------------------
    ai_summary_enabled: bool = True        # AI_SUMMARY_ENABLED: false = no summaries at all
    ai_provider: str = "auto"              # AI_PROVIDER: auto (claude when ANTHROPIC_API_KEY is set, else rules) | rules | claude
    anthropic_api_key: str = ""            # ANTHROPIC_API_KEY
    ai_model: str = "claude-sonnet-5-5"    # AI_MODEL: any Anthropic Messages API model id that accepts images
    ai_base_url: str = "https://api.anthropic.com"
    ai_timeout_seconds: float = 20.0
    ai_max_tokens: int = 700               # output cap per summary
    ai_max_photos: int = 3                 # photos sent per work item (base64)

    # --- Adapters (swap "mock" for real providers; see README) -------------------------
    payment_provider: str = "auto"        # auto (razorpay if RAZORPAY_KEY_ID+SECRET set, else mock) | mock | razorpay
    translation_provider: str = "mock"    # mock | bhashini | google
    speech_provider: str = "mock"         # mock | bhashini | google
    storage_provider: str = "local"       # local | s3 (MinIO / AWS / GCS-interop)
    sms_provider: str = "dev"             # dev | msg91
    maps_provider: str = "mock"           # mock | google

    # Push: set to the Firebase service-account JSON (text or file path) to enable FCM; empty = mock (logs only).
    fcm_service_account_json: str = ""
    # Razorpay checkout (customer pays). Keys present + payment_provider "auto" -> live; "mock" forces the demo flow.
    razorpay_route_enabled: bool = False   # Route linked-account transfers (needs business KYC per worker); off = plain Orders
    # RazorpayX payouts to worker UPI (same API key pair unless overridden). PAYOUT_PROVIDER auto|mock|razorpayx.
    razorpayx_key_id: str = ""
    razorpayx_key_secret: str = ""
    razorpayx_account_number: str = ""
    razorpay_key_id: str = ""
    razorpay_key_secret: str = ""
    razorpay_webhook_secret: str = ""
    bhashini_user_id: str = ""
    bhashini_api_key: str = ""
    bhashini_pipeline_id: str = ""
    google_api_key: str = ""
    google_maps_api_key: str = ""
    msg91_auth_key: str = ""

    local_storage_dir: str = "./var/storage"
    s3_endpoint: str = "http://minio:9000"
    s3_bucket: str = "buildcrew-media"
    s3_access_key: str = "minioadmin"
    s3_secret_key: str = "minioadmin"

    @property
    def is_dev(self) -> bool:
        return self.env == "dev"

    @property
    def fee_per_worker_paise(self) -> int:
        return self.fee_per_worker_inr * 100

    @property
    def fee_per_day_paise(self) -> int:
        return self.fee_per_day_inr * 100

    @property
    def card_charge_bp(self) -> int:
        """Card charge in basis points (2.0% -> 200): integer math only."""
        return int(round(self.card_charge_pct * 100))

    @property
    def urgent_fee_paise(self) -> int:
        return self.urgent_fee_inr * 100

    @property
    def kyc_l2_cap_paise(self) -> int:
        return self.kyc_l2_earnings_cap_inr * 100


@lru_cache
def get_settings() -> Settings:
    return Settings()
