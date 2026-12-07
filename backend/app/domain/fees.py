"""Fee math (owner spec v2). Server-side only: the single source of truth for every rupee that moves. PAISE integers.

  * The WORKER keeps 100% of his price. No commission / take rate, ever.
  * Platform fee per assignment (= per worker) = fee_per_worker + fee_per_day x max(days - 1, 0), from the job's CITY row
    (domain/pricing.CITY_ROWS; admin-editable). GST-EXCLUSIVE: 18% GST is added on top (CGST+SGST / IGST, billing.py).
  * A launch offer (domain/offers.py) reduces the fee before GST; it never stacks with a referral discount (the caller
    passes whichever is larger, the other as 0).
  * "Govt GST on work": for a trade flagged gst_on_labour (admin), BuildCrew as e-commerce operator (CGST s.9(5)) adds 18%
    on the worker's charge, unless the worker has a valid GSTIN. A liability, not revenue; the worker still gets 100%.
  * Card payments add `card_charge_pct` of the amount as "Payment charges" (UPI: none).
  * Urgent fee (Rs 49) stays as before: a GST-inclusive flat add-on.
Mirrored 1:1 in `mobile/lib/core/money.dart` (MoneyRules) - keep both in sync.
"""
from dataclasses import dataclass

from ..config import get_settings
from . import pricing

# Per-trade "GST on labour" flags; the live values come from the `trade_settings` table (domain/cities.py loads them).
TRADE_GST_SEED = {"plumber": True, "carpenter": True, "mason": False, "electrician": False, "painter": False, "helper": False}
TRADE_GST: dict[str, bool] = dict(TRADE_GST_SEED)

OFFER_CODES = ("first_booking", "second_booking", "contractor_trial")


def set_trade_flags(flags: dict[str, bool]) -> None:
    TRADE_GST.clear()
    TRADE_GST.update({**TRADE_GST_SEED, **flags})


def gst_on_labour(trades, worker_gstin_valid: bool) -> bool:
    """True when the platform must add "Govt GST on work": any of the trades is flagged and the worker has no GSTIN."""
    if worker_gstin_valid:
        return False
    return any(TRADE_GST.get(getattr(t, "value", t), False) for t in trades)


def pct_of(amount_paise: int, rate_pct: int) -> int:
    """rate% of an amount, rounded half up (integer math)."""
    return (amount_paise * rate_pct + 50) // 100


def bp_of(amount_paise: int, bp: int) -> int:
    """basis points of an amount, rounded half up (2% = 200 bp)."""
    return (amount_paise * bp + 5000) // 10000


def base_fee(days: int, city: str | None) -> int:
    """Platform fee for ONE worker for `days` days in `city` (before offers / GST)."""
    r = pricing.city_row(city)
    return int(r["fee_per_worker_paise"]) + int(r["fee_per_day_paise"]) * max(int(days) - 1, 0)


def day_fee(city: str | None) -> int:
    return int(pricing.city_row(city)["fee_per_day_paise"])


def hire_fee(city: str | None) -> int:
    return int(pricing.city_row(city)["fee_per_worker_paise"])


@dataclass(frozen=True)
class FeeBreakdown:
    labour_paise: int            # the worker's price (quote, or wage x days) - 100% his
    days: int
    base_fee_paise: int          # per worker + per extra day
    offer_paise: int             # launch offer, taken off the fee (<= base fee)
    offer_code: str | None
    fee_gst_paise: int           # 18% on (base fee - offer)
    labour_gst_paise: int        # "Govt GST on work" (flagged trades, worker without GSTIN)
    urgent_fee_paise: int        # GST-inclusive add-on for urgent jobs
    referral_discount_paise: int  # BuildCrew absorbs it (never stacked with an offer)
    card_charge_paise: int       # "Payment charges" (card only)
    customer_pays_paise: int
    worker_payout_paise: int     # == labour: the worker keeps 100%

    @property
    def platform_fee_paise(self) -> int:
        """The fee BuildCrew earns on this hire (GST excluded)."""
        return self.base_fee_paise - self.offer_paise

    @property
    def subtotal_paise(self) -> int:
        return self.customer_pays_paise - self.card_charge_paise


def compute_fees(labour_paise: int, *, days: int = 1, city: str | None = None, labour_gst: bool = False,
                 urgent_fee_paise: int = 0, offer_paise: int = 0, offer_code: str | None = None, referral_paise: int = 0,
                 method: str = "upi", base_fee_paise: int | None = None) -> FeeBreakdown:
    s = get_settings()
    if labour_paise <= 0:
        raise ValueError("labour must be positive")
    days = max(1, int(days))
    base = base_fee(days, city) if base_fee_paise is None else int(base_fee_paise)
    offer = max(0, min(int(offer_paise), base))
    fee = base - offer
    fee_gst = pct_of(fee, s.gst_rate_pct)
    lab_gst = pct_of(labour_paise, s.gst_rate_pct) if labour_gst else 0
    referral = max(0, min(int(referral_paise), labour_paise))
    subtotal = labour_paise + lab_gst + fee + fee_gst + urgent_fee_paise - referral
    card = bp_of(subtotal, s.card_charge_bp) if method == "card" else 0
    return FeeBreakdown(labour_paise=labour_paise, days=days, base_fee_paise=base, offer_paise=offer,
                        offer_code=offer_code if offer else None, fee_gst_paise=fee_gst, labour_gst_paise=lab_gst,
                        urgent_fee_paise=urgent_fee_paise, referral_discount_paise=referral, card_charge_paise=card,
                        customer_pays_paise=subtotal + card, worker_payout_paise=labour_paise)


def apply_to(p, f: FeeBreakdown) -> None:
    """Store a breakdown on a Payment row."""
    p.labour_paise, p.days, p.base_fee_paise = f.labour_paise, f.days, f.base_fee_paise
    p.offer_code, p.offer_discount_paise = f.offer_code, f.offer_paise
    p.fee_gst_paise, p.labour_gst_paise, p.card_charge_paise = f.fee_gst_paise, f.labour_gst_paise, f.card_charge_paise
    p.urgent_fee_paise, p.referral_discount_paise = f.urgent_fee_paise, f.referral_discount_paise
    p.amount_paise, p.platform_fee_paise, p.worker_payout_paise = f.customer_pays_paise, f.platform_fee_paise, f.worker_payout_paise
