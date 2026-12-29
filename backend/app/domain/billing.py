"""Bills (GST invoices) for customers and contractors.

Money rules (the bill is a view of what was ACTUALLY paid, never a new calculation of fees):
  * labour is paid to the worker in full (100% his);
  * "Govt GST on work" (the trade's rate, 5% by default; the rate stored on the payment - old payments 18%): only for
    gst_on_labour trades when the worker has no GSTIN - collected by BuildCrew as e-commerce operator (CGST s.9(5)), its
    own line "Govt GST on work (5%)";
  * BuildCrew's platform fee is GST-EXCLUSIVE: fee line, launch-offer line (negative), then 18% GST (CGST+SGST in the
    platform's state, IGST otherwise); the urgent fee keeps its old GST-inclusive split;
  * referral discount: negative line (BuildCrew absorbs it); card payments: "Payment charges" line (no GST added);
  * total paid = labour + labour GST + fee - offer + fee GST + urgent - referral + card = payment.amount - payment.refund.
Payment v3 (scheme "advance", single jobs): the bill covers ONLY what BuildCrew collected - the advance (a line "Advance held
for <worker>", 25% of his price, passed on to him), Govt GST on work (on his FULL price), platform fee, visiting fee and 18%
GST on both fees. The balance the customer pays the worker directly is NOT on the bill's total: it is a separate
non-tax note ("Paid directly to worker: Rs 75 (outside BuildCrew)") with its confirmation status (`direct_payment`).
Place of supply: the customer's GSTIN state when given, else the job city's state (city_configs), else the platform's.
The mobile app renders the PDF from this JSON (mirrored in DemoApi for demo mode). Amounts are PAISE integers.
"""
from __future__ import annotations

import re
from datetime import datetime, timedelta, timezone

from sqlalchemy import func, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from ..config import get_settings
from ..enums import EscrowState
from ..errors import AppError
from ..models import Assignment, Bid, Bill, Job, Payment, User, WorkItem
from . import fees, team

IST = timezone(timedelta(hours=5, minutes=30))
OFFER_LABEL = {"first_booking": "First booking offer", "second_booking": "Second booking offer",
               "contractor_trial": "Contractor 7-day trial"}
BILLABLE = (EscrowState.held, EscrowState.released, EscrowState.split)
GSTIN_RE = re.compile(r"^(0[1-9]|[1-2]\d|3[0-8])[A-Z]{5}\d{4}[A-Z][1-9A-Z]Z[0-9A-Z]$")
NOTE = ("Labour charges are paid in full to the worker. 'Govt GST on work' is charged only for trades notified for it when the "
        "worker is not GST-registered (5% for plumbing / carpentry); BuildCrew collects and pays it to the government. BuildCrew's platform fee is shown "
        "before GST; 18% GST on it is shown separately.")


NOTE_V3 = ("The advance is held by BuildCrew and passed on to the worker after the balance is confirmed. The balance is paid by "
           "the customer directly to the worker and is outside this bill. 'Govt GST on work' (on the worker's full price) is "
           "charged only for trades notified for it (5% for plumbing / carpentry) when the worker is not GST-registered. BuildCrew's visiting fee and "
           "platform fee are shown before GST; 18% GST on them is shown separately.")


def valid_gstin(g: str | None) -> bool:
    return bool(g and GSTIN_RE.match(g.strip().upper()))


def normalize_gstin(g: str | None) -> str | None:
    g = (g or "").strip().upper()
    if not g:
        return None
    if not valid_gstin(g):
        raise AppError("err.gstin_invalid", 422)
    return g


def gst_lines(tax_paise: int, *, igst: bool) -> dict:
    """Exclusive GST amount -> CGST+SGST (halves, never off by a paisa) or IGST."""
    if igst:
        return {"cgst_paise": 0, "sgst_paise": 0, "igst_paise": tax_paise}
    cgst = tax_paise // 2
    return {"cgst_paise": cgst, "sgst_paise": tax_paise - cgst, "igst_paise": 0}


def gst_split(gross_paise: int, *, rate_pct: int | None = None, igst: bool = False) -> dict:
    """GST-inclusive amount -> taxable value + tax lines. Exact: taxable + cgst + sgst (or igst) == gross."""
    rate = rate_pct if rate_pct is not None else get_settings().gst_rate_pct
    taxable = (gross_paise * 100 * 2 + (100 + rate)) // (2 * (100 + rate))  # round half up of gross*100/(100+rate)
    tax = gross_paise - taxable
    if igst:
        return {"rate_pct": rate, "taxable_paise": taxable, "cgst_paise": 0, "sgst_paise": 0, "igst_paise": tax}
    cgst = tax // 2
    return {"rate_pct": rate, "taxable_paise": taxable, "cgst_paise": cgst, "sgst_paise": tax - cgst, "igst_paise": 0}


def fiscal_year(d: datetime) -> str:
    """Indian FY (Apr-Mar): Nov 2026 -> '2627'."""
    y = d.year if d.month >= 4 else d.year - 1
    return f"{y % 100:02d}{(y + 1) % 100:02d}"


def bill_no(fy: str, seq: int) -> str:
    return f"BC-{fy}-{seq:06d}"


def _issue(db: Session, job_id, assignment_id) -> Bill:
    q = select(Bill).where(Bill.job_id == job_id, Bill.assignment_id == assignment_id) if assignment_id else \
        select(Bill).where(Bill.job_id == job_id, Bill.assignment_id.is_(None))
    got = db.scalar(q)
    if got:
        return got
    fy = fiscal_year(datetime.now(IST))
    for _ in range(5):  # sequence per financial year; unique constraint settles a race
        seq = (db.scalar(select(func.coalesce(func.max(Bill.seq), 0)).where(Bill.fy == fy)) or 0) + 1
        try:
            with db.begin_nested():
                b = Bill(bill_no=bill_no(fy, seq), fy=fy, seq=seq, job_id=job_id, assignment_id=assignment_id)
                db.add(b)
                db.flush()
            return b
        except IntegrityError:
            continue
    raise AppError("err.internal", 500)


def payment_parts(db: Session, a: Assignment, p: Payment) -> dict:
    """What the customer was charged for ONE hire, from the stored breakdown (domain/fees.py)."""
    total = int(p.amount_paise - p.refund_paise)
    bid = db.get(Bid, a.accepted_bid_id)
    labour = int(p.labour_paise or p.worker_payout_paise)
    if p.scheme == "advance":  # what went to the worker THROUGH BuildCrew = the advance (less anything refunded)
        visit = int(p.visiting_fee_paise or 0)
        fee = int(p.platform_fee_paise) - visit
        rest = (int(p.labour_gst_paise or 0) + int(p.base_fee_paise or 0) - int(p.offer_discount_paise or 0) + visit
                + int(p.fee_gst_paise or 0) + int(p.urgent_fee_paise or 0) - int(p.referral_discount_paise or 0)
                + int(p.card_charge_paise or 0))
        held = total - rest
        return {"labour_paise": held, "qty": 1, "unit": "advance", "rate_paise": held, "price_paise": labour,
                "advance_paise": int(p.advance_paise or 0), "visiting_paise": visit, "scheme": "advance",
                "labour_gst_paise": int(p.labour_gst_paise or 0), "base_fee_paise": int(p.base_fee_paise or 0),
                "offer_paise": int(p.offer_discount_paise or 0), "offer_code": p.offer_code, "fee_paise": fee,
                "fee_gst_paise": int(p.fee_gst_paise or 0), "urgent_paise": int(p.urgent_fee_paise or 0),
                "discount_paise": int(p.referral_discount_paise or 0), "card_paise": int(p.card_charge_paise or 0),
                "total_paise": total, "balance_paise": int(p.balance_paise or 0), "labour_gst_bp": _lab_bp(p)}
    if a.work_item_id:  # team member: wage x days (days actually worked once he is settled)
        rate, unit = bid.quoted_price_paise, "day"
        qty = max(1, labour // rate) if rate else int(p.days or 1)
    else:
        qty, unit, rate = 1, "job", labour
    x = {"labour_paise": labour, "qty": int(qty), "unit": unit, "rate_paise": int(rate),
         "labour_gst_paise": int(p.labour_gst_paise or 0), "base_fee_paise": int(p.base_fee_paise or 0),
         "offer_paise": int(p.offer_discount_paise or 0), "offer_code": p.offer_code, "fee_paise": int(p.platform_fee_paise),
         "fee_gst_paise": int(p.fee_gst_paise or 0), "urgent_paise": int(p.urgent_fee_paise or 0),
         "discount_paise": int(p.referral_discount_paise or 0), "card_paise": int(p.card_charge_paise or 0), "total_paise": total,
         "visiting_paise": 0, "scheme": "full", "labour_gst_bp": _lab_bp(p)}
    if x["base_fee_paise"] == 0 and x["fee_paise"] and not x["offer_paise"]:
        x["base_fee_paise"] = x["fee_paise"]  # rows from before the v2 fee model
    return x


def _lab_bp(p: Payment) -> int:
    """The labour GST rate a payment was charged at (bp). Rows from before 0016 were backfilled with 1800."""
    if not p.labour_gst_paise:
        return 0
    return int(p.labour_gst_bp or get_settings().labour_gst_bp)


def _state_code(gstin: str | None) -> str | None:
    return gstin[:2] if gstin and valid_gstin(gstin) else None


def build_bill(db: Session, customer: User, job: Job, assignment: Assignment | None = None) -> dict:
    s = get_settings()
    if job.customer_id != customer.id:
        raise AppError("err.not_your_job", 403)
    if assignment is not None and assignment.job_id != job.id:
        raise AppError("err.not_found", 404)
    if assignment is not None and job.kind != "team":
        assignment = None
    asgs = [assignment] if assignment else team._assignments(db, job) if job.kind == "team" else \
        [a for a in [db.scalar(select(Assignment).where(Assignment.job_id == job.id, Assignment.kind == "job",
                                                        Assignment.released_at.is_(None)))
                     or db.scalar(select(Assignment).where(  # v3: cancelled after arrival - BuildCrew kept its fees
                         Assignment.job_id == job.id, Assignment.kind == "job",
                         Assignment.release_reason == "cancelled_after_arrival"))] if a]
    lines, parts = [], []
    for a in asgs:
        p = db.scalar(select(Payment).where(Payment.assignment_id == a.id))
        if not p or p.escrow_state not in BILLABLE:
            continue
        x = payment_parts(db, a, p)
        if x["total_paise"] <= 0:
            continue
        item = db.get(WorkItem, a.work_item_id) if a.work_item_id else (job.work_items[0] if job.work_items else None)
        trades = sorted({wi.trade.value for wi in job.work_items}) if not a.work_item_id else [item.trade.value] if item else []
        if x["scheme"] == "advance":
            lines.append({"kind": "advance", "worker": a.worker.name or "Worker", "trade": ", ".join(trades), "qty": 1,
                          "unit": "advance", "rate_paise": x["labour_paise"], "amount_paise": x["labour_paise"],
                          "price_paise": x["price_paise"], "advance_pct": s.advance_pct,
                          "description": f"Advance held for {a.worker.name or 'the worker'} ({s.advance_pct}% of Rs {x['price_paise'] / 100:g}), passed on to the worker"})
        else:
            lines.append({"kind": "labour", "worker": a.worker.name or "Worker", "trade": ", ".join(trades), "qty": x["qty"],
                          "unit": x["unit"], "rate_paise": x["rate_paise"], "amount_paise": x["labour_paise"]})
        parts.append((p, x))
    if not parts:
        raise AppError("err.bill_not_ready", 409)
    tot = lambda k: sum(x[k] for _, x in parts)  # noqa: E731
    labour, lab_gst, base, offer, fee = tot("labour_paise"), tot("labour_gst_paise"), tot("base_fee_paise"), tot("offer_paise"), tot("fee_paise")
    visit = tot("visiting_paise")
    fee_gst, urgent, discount, card, total = tot("fee_gst_paise"), tot("urgent_paise"), tot("discount_paise"), tot("card_paise"), tot("total_paise")
    legacy = fee_gst == 0 and fee > 0  # payments made under the old GST-inclusive flat fee
    if legacy:
        fee = total + discount - labour - lab_gst - urgent - card
        base, offer = fee, 0
    assert labour + lab_gst + base - offer + visit + fee_gst + urgent - discount + card == total, "bill does not add up"
    cp = customer.customer_profile
    gstin = cp.gstin if cp and valid_gstin(cp.gstin) else None
    cust_state = _state_code(gstin)
    from . import pricing
    supply_state = cust_state or pricing.city_row(job.city).get("state_code") or s.platform_gst_state_code
    igst = supply_state != s.platform_gst_state_code
    urgent_split = gst_split(urgent, igst=igst)
    inc = gst_split(fee + urgent, igst=igst) if legacy else None
    tax_fee = gst_lines(fee_gst, igst=igst)
    gst = ({**inc, "type": "igst" if igst else "cgst_sgst", "inclusive": True, "base_paise": fee + urgent} if legacy else {
        "rate_pct": s.gst_rate_pct, "type": "igst" if igst else "cgst_sgst", "inclusive": False,
        "taxable_paise": fee + visit + urgent_split["taxable_paise"], "fee_taxable_paise": fee + visit, "fee_gst_paise": fee_gst,
        "cgst_paise": tax_fee["cgst_paise"] + urgent_split["cgst_paise"], "sgst_paise": tax_fee["sgst_paise"] + urgent_split["sgst_paise"],
        "igst_paise": tax_fee["igst_paise"] + urgent_split["igst_paise"], "base_paise": fee + visit + urgent,
        "place_of_supply": supply_state})
    gst["labour_gst_paise"] = lab_gst
    lab_bp = max((x["labour_gst_bp"] for _, x in parts if x["labour_gst_paise"]), default=0)
    gst["labour_gst"] = {**gst_lines(lab_gst, igst=igst), "rate_pct": lab_bp / 100, "rate_bp": lab_bp, "taxable_paise": sum(
        x.get("price_paise", x["labour_paise"]) for _, x in parts if x["labour_gst_paise"])} if lab_gst else None
    if lab_gst:
        lines.append({"kind": "labour_gst", "description": f"Govt GST on work ({fees.rate_label(lab_bp)}%)", "amount_paise": lab_gst,
                      "rate_bp": lab_bp})
    lines.append({"kind": "platform_fee", "description": "BuildCrew platform fee (incl. GST)" if legacy else "BuildCrew platform fee",
                  "sac": s.platform_fee_sac, "amount_paise": base})
    if offer:
        codes = sorted({x["offer_code"] for _, x in parts if x["offer_code"]})
        lines.append({"kind": "offer", "code": codes[0] if codes else None, "description": OFFER_LABEL.get(codes[0] if codes else "", "Offer"),
                      "amount_paise": -offer})
    if visit:
        lines.append({"kind": "visiting_fee", "description": "Visiting fee", "sac": s.platform_fee_sac, "amount_paise": visit})
    if fee_gst:
        lines.append({"kind": "fee_gst", "description": f"GST {s.gst_rate_pct}% on {'fees' if visit else 'platform fee'}",
                      "amount_paise": fee_gst})
    if urgent:
        lines.append({"kind": "urgent_fee", "description": "Urgent booking fee (incl. GST)", "amount_paise": urgent})
    if discount:
        lines.append({"kind": "discount", "description": "Referral discount", "amount_paise": -discount})
    if card:
        lines.append({"kind": "card_charge", "description": "Payment charges (card)", "amount_paise": card})
    b = _issue(db, job.id, assignment.id if assignment else None)
    first = parts[0][0]
    paid_at = max((p.paid_at for p, _ in parts if p.paid_at), default=None)
    scope = "worker" if assignment else ("team_site" if job.kind == "team" else "job")
    from . import balance as bal
    direct = None
    if parts and parts[0][1]["scheme"] == "advance" and parts[0][1]["balance_paise"] > 0:
        p0 = parts[0][0]
        direct = {"amount_paise": parts[0][1]["balance_paise"], "worker": asgs[0].worker.name or "Worker",
                  "state": bal.state(p0), "method": p0.balance_method, "utr": p0.balance_utr,
                  "marked_at": p0.balance_marked_at.isoformat() if p0.balance_marked_at else None,
                  "note": f"Paid directly to worker: Rs {parts[0][1]['balance_paise'] / 100:g} (outside BuildCrew, not part of this bill)"}
    ref = (first.razorpay_payment_id or first.razorpay_ref or "") if len(parts) == 1 else f"BC-TEAM-{job.id.hex[:8].upper()}"
    return {
        "bill_no": b.bill_no, "date": b.issued_at.astimezone(IST).date().isoformat(), "fy": b.fy, "scope": scope,
        "job_id": str(job.id), "assignment_id": str(assignment.id) if assignment else None,
        "verify_url": f"{s.bill_verify_base_url}/{b.bill_no}",
        "seller": {"name": s.platform_legal_name, "gstin": s.platform_gstin or None, "address": s.platform_address or None,
                   "state_code": s.platform_gst_state_code, "sac": s.platform_fee_sac},
        "customer": {"name": customer.name or "Customer", "business": cp.org_name if cp else None, "gstin": gstin,
                     "billing_address": cp.billing_address if cp else None, "state_code": cust_state},
        "site_address": job.address_text, "locality": job.locality,
        "lines": lines, "labour_paise": labour, "labour_gst_paise": lab_gst, "platform_fee_paise": fee, "base_fee_paise": base,
        "offer_paise": offer, "fee_gst_paise": fee_gst, "card_charge_paise": card, "urgent_fee_paise": urgent,
        "discount_paise": discount, "gst": gst, "total_paise": total, "visiting_fee_paise": visit, "direct_payment": direct,
        "price_paise": sum(x.get("price_paise", x["labour_paise"]) for _, x in parts),
        "payment": {"ref": ref, "method": first.method, "paid_at": paid_at.isoformat() if paid_at else None},
        "note": NOTE_V3 if direct else NOTE,
    }


def public_check(db: Session, number: str) -> dict:
    b = db.scalar(select(Bill).where(Bill.bill_no == number.strip().upper()[:24]))
    if not b:
        raise AppError("err.not_found", 404)
    return {"valid": True, "bill_no": b.bill_no, "issued_on": b.issued_at.astimezone(IST).date().isoformat(), "issuer": "BuildCrew"}
