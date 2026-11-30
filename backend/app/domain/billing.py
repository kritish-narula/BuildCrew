"""Bills (GST invoices) for customers and contractors.

Money rules (the bill is a view of what was ACTUALLY paid, never a new calculation of fees):
  * labour is paid to individual workers (not GST-registered): shown without GST;
  * GST (18%, inclusive) applies only to BuildCrew's own charges: platform fee (+ urgent fee when the payment has one);
  * referral discount is shown as a negative line (BuildCrew absorbs it; the fee GST is on the undiscounted fee);
  * total paid = labour + platform fee + urgent fee - discount = payment.amount - payment.refund.
Split 'inclusive 18%': taxable = round(gross / 1.18); GST = gross - taxable; CGST = GST // 2, SGST = rest (never off by a paisa).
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
from . import team

IST = timezone(timedelta(hours=5, minutes=30))
BILLABLE = (EscrowState.held, EscrowState.released, EscrowState.split)
GSTIN_RE = re.compile(r"^(0[1-9]|[1-2]\d|3[0-8])[A-Z]{5}\d{4}[A-Z][1-9A-Z]Z[0-9A-Z]$")
NOTE = ("Labour charges are paid directly to individual workers, who are not GST-registered; no GST is charged on them. "
        "GST is charged only on BuildCrew's platform fee (18%, included in the amount shown).")


def valid_gstin(g: str | None) -> bool:
    return bool(g and GSTIN_RE.match(g.strip().upper()))


def normalize_gstin(g: str | None) -> str | None:
    g = (g or "").strip().upper()
    if not g:
        return None
    if not valid_gstin(g):
        raise AppError("err.gstin_invalid", 422)
    return g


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
    """What the customer was charged for ONE hire, split into labour / platform fee / urgent fee / referral discount."""
    discount = int(getattr(p, "referral_discount_paise", 0) or 0)
    urgent = int(getattr(p, "urgent_fee_paise", 0) or 0)  # present when the urgent-job feature is merged
    total = int(p.amount_paise - p.refund_paise)
    bid = db.get(Bid, a.accepted_bid_id)
    wage_or_quote = bid.quoted_price_paise
    if a.work_item_id:  # team member: wage x days (days actually worked once he is settled)
        qty = team.days_worked(db, a) if p.escrow_state == EscrowState.released else a.days_planned
        unit, rate = "day", wage_or_quote
        labour = rate * qty
    else:
        qty, unit = 1, "job"
        labour = p.worker_payout_paise if p.escrow_state == EscrowState.split else wage_or_quote
        rate = labour
    fee = total + discount - labour - urgent
    return {"labour_paise": int(labour), "qty": int(qty), "unit": unit, "rate_paise": int(rate), "fee_paise": int(fee),
            "urgent_paise": urgent, "discount_paise": discount, "total_paise": total}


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
                                                        Assignment.released_at.is_(None)))] if a]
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
        lines.append({"kind": "labour", "worker": a.worker.name or "Worker", "trade": ", ".join(trades), "qty": x["qty"],
                      "unit": x["unit"], "rate_paise": x["rate_paise"], "amount_paise": x["labour_paise"]})
        parts.append((p, x))
    if not parts:
        raise AppError("err.bill_not_ready", 409)
    labour = sum(x["labour_paise"] for _, x in parts)
    fee = sum(x["fee_paise"] for _, x in parts)
    urgent = sum(x["urgent_paise"] for _, x in parts)
    discount = sum(x["discount_paise"] for _, x in parts)
    total = sum(x["total_paise"] for _, x in parts)
    assert labour + fee + urgent - discount == total, "bill does not add up"
    cp = customer.customer_profile
    gstin = cp.gstin if cp and valid_gstin(cp.gstin) else None
    cust_state = _state_code(gstin)
    igst = bool(cust_state and cust_state != s.platform_gst_state_code)
    gst = {**gst_split(fee + urgent, igst=igst), "type": "igst" if igst else "cgst_sgst", "inclusive": True,
           "base_paise": fee + urgent}
    lines.append({"kind": "platform_fee", "description": "BuildCrew platform fee (incl. GST)", "sac": s.platform_fee_sac,
                  "amount_paise": fee})
    if urgent:
        lines.append({"kind": "urgent_fee", "description": "Urgent booking fee (incl. GST)", "amount_paise": urgent})
    if discount:
        lines.append({"kind": "discount", "description": "Referral discount", "amount_paise": -discount})
    b = _issue(db, job.id, assignment.id if assignment else None)
    first = parts[0][0]
    paid_at = max((p.paid_at for p, _ in parts if p.paid_at), default=None)
    scope = "worker" if assignment else ("team_site" if job.kind == "team" else "job")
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
        "lines": lines, "labour_paise": labour, "platform_fee_paise": fee, "urgent_fee_paise": urgent,
        "discount_paise": discount, "gst": gst, "total_paise": total,
        "payment": {"ref": ref, "method": first.method, "paid_at": paid_at.isoformat() if paid_at else None},
        "note": NOTE,
    }


def public_check(db: Session, number: str) -> dict:
    b = db.scalar(select(Bill).where(Bill.bill_no == number.strip().upper()[:24]))
    if not b:
        raise AppError("err.not_found", 404)
    return {"valid": True, "bill_no": b.bill_no, "issued_on": b.issued_at.astimezone(IST).date().isoformat(), "issuer": "BuildCrew"}
