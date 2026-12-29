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
Payment v3 ("25% advance", single / homeowner jobs - `advance_pct` given):
  * Upfront online = advance (advance_pct% of the worker's FULL price P, rounded half up to the rupee; held for the worker)
    + visiting fee (city config, BuildCrew's) + platform fee (BuildCrew's) + 18% GST on (visiting + platform fee - offer)
    + Govt GST on work on the FULL price P (flagged trades) + urgent - referral (capped at the advance) + card charge.
  * Balance = P - advance: paid by the customer DIRECTLY to the worker after the work (UPI / cash), never via BuildCrew.
  * Offers only reduce the platform fee, never the visiting fee.
  * Visit bonus: visit_bonus (city config, default Rs 30) of the visiting fee is earmarked for the worker and paid monthly
    (domain/bonus.py). The customer's bill is unchanged; for BuildCrew it is an incentive expense.
  Example: P = Rs 100, fee Rs 30: 25 + 50 + 30 + 14.40 = Rs 119.40 now, Rs 75 to the worker later.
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


def visiting_fee(city: str | None) -> int:
    return int(pricing.city_row(city).get("visiting_fee_paise", get_settings().visiting_fee_inr * 100))


def visit_bonus(city: str | None) -> int:
    """The worker's share of the visiting fee (never more than the visiting fee)."""
    r = pricing.city_row(city)
    return max(0, min(int(r.get("visit_bonus_paise", get_settings().visit_bonus_inr * 100)), visiting_fee(city)))


def advance_of(price_paise: int, pct: int) -> int:
    """pct% of the worker's price, rounded half up to the RUPEE (so the balance is whole rupees too)."""
    return (int(price_paise) * int(pct) + 5000) // 10000 * 100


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
    worker_payout_paise: int     # what BuildCrew pays the worker: labour (full scheme) | the advance (advance scheme)
    scheme: str = "full"         # full | advance (payment v3)
    advance_paise: int = 0       # held by BuildCrew for the worker (advance scheme)
    balance_paise: int = 0       # paid DIRECTLY by the customer to the worker after the work (advance scheme)
    visiting_fee_paise: int = 0  # BuildCrew's visiting fee (advance scheme)

    @property
    def platform_fee_paise(self) -> int:
        """The fees BuildCrew charges on this hire (GST excluded): platform fee after the offer + visiting fee."""
        return self.base_fee_paise - self.offer_paise + self.visiting_fee_paise

    @property
    def subtotal_paise(self) -> int:
        return self.customer_pays_paise - self.card_charge_paise


def compute_fees(labour_paise: int, *, days: int = 1, city: str | None = None, labour_gst: bool = False,
                 urgent_fee_paise: int = 0, offer_paise: int = 0, offer_code: str | None = None, referral_paise: int = 0,
                 method: str = "upi", base_fee_paise: int | None = None, advance_pct: int | None = None,
                 visiting_fee_paise: int | None = None) -> FeeBreakdown:
    """advance_pct=None: v2 "full" scheme (team escrow). advance_pct given: v3 advance scheme (single jobs)."""
    s = get_settings()
    if labour_paise <= 0:
        raise ValueError("labour must be positive")
    days = max(1, int(days))
    base = base_fee(days, city) if base_fee_paise is None else int(base_fee_paise)
    offer = max(0, min(int(offer_paise), base))
    fee = base - offer
    lab_gst = pct_of(labour_paise, s.gst_rate_pct) if labour_gst else 0  # always on the FULL price
    if advance_pct is None:
        visit, held, balance, scheme = 0, labour_paise, 0, "full"
    else:
        visit = visiting_fee(city) if visiting_fee_paise is None else max(0, int(visiting_fee_paise))
        held = advance_of(labour_paise, max(0, min(100, int(advance_pct))))
        balance, scheme = labour_paise - held, "advance"
    fee_gst = pct_of(fee + visit, s.gst_rate_pct)
    referral = max(0, min(int(referral_paise), held))
    subtotal = held + lab_gst + fee + visit + fee_gst + urgent_fee_paise - referral
    card = bp_of(subtotal, s.card_charge_bp) if method == "card" else 0
    return FeeBreakdown(labour_paise=labour_paise, days=days, base_fee_paise=base, offer_paise=offer,
                        offer_code=offer_code if offer else None, fee_gst_paise=fee_gst, labour_gst_paise=lab_gst,
                        urgent_fee_paise=urgent_fee_paise, referral_discount_paise=referral, card_charge_paise=card,
                        customer_pays_paise=subtotal + card, worker_payout_paise=held, scheme=scheme,
                        advance_paise=held if scheme == "advance" else 0, balance_paise=balance, visiting_fee_paise=visit)


def apply_to(p, f: FeeBreakdown) -> None:
    """Store a breakdown on a Payment row."""
    p.labour_paise, p.days, p.base_fee_paise = f.labour_paise, f.days, f.base_fee_paise
    p.offer_code, p.offer_discount_paise = f.offer_code, f.offer_paise
    p.fee_gst_paise, p.labour_gst_paise, p.card_charge_paise = f.fee_gst_paise, f.labour_gst_paise, f.card_charge_paise
    p.urgent_fee_paise, p.referral_discount_paise = f.urgent_fee_paise, f.referral_discount_paise
    p.amount_paise, p.platform_fee_paise, p.worker_payout_paise = f.customer_pays_paise, f.platform_fee_paise, f.worker_payout_paise
    p.scheme, p.advance_paise, p.balance_paise, p.visiting_fee_paise = f.scheme, f.advance_paise, f.balance_paise, f.visiting_fee_paise
