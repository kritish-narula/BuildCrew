"""v1.1.1: Govt GST on work at the trade's rate (5%, CGST s.9(5)), visiting fee Rs 20, visit bonus by rating (max Rs 20).
Requires the seed. Reuses the payment v3 helpers."""
import uuid
from datetime import datetime, timedelta, timezone

import pytest
from sqlalchemy import select

from app.db import SessionLocal
from app.domain import billing, bonus, fees
from app.models import Assignment, Payment, TradeSetting

from app.security import _hits
from tests.test_payment_v3 import ADMIN, Job, client, tok, worker


@pytest.fixture(autouse=True)
def _clear():
    _hits.clear()


# ------------------------------------------------------------------ labour GST 5%
def test_labour_gst_is_5_pct_split_2_5_plus_2_5_or_igst_5():
    assert fees.labour_gst_bp(["plumber"], False) == 500 and fees.labour_gst_bp(["carpenter"], False) == 500
    f = fees.compute_fees(150000, city="Pune", advance_pct=25, labour_gst_bp=500)
    assert f.labour_gst_paise == 7500  # 5% of the FULL Rs 1,500
    assert billing.gst_lines(7500, igst=False) == {"cgst_paise": 3750, "sgst_paise": 3750, "igst_paise": 0}  # 2.5% + 2.5%
    assert billing.gst_lines(7500, igst=True) == {"cgst_paise": 0, "sgst_paise": 0, "igst_paise": 7500}     # 5% IGST
    # GST on BuildCrew's own fees stays 18%
    assert f.fee_gst_paise == fees.pct_of(3000 + 2000, 18) == 900
    # the owner's examples (Jalandhar, fee Rs 30): Rs 84 now (non-flagged) / Rs 89 now (flagged), Rs 75 later
    assert fees.compute_fees(10000, city="Jalandhar", advance_pct=25).customer_pays_paise == 8400
    assert fees.compute_fees(10000, city="Jalandhar", advance_pct=25, labour_gst_bp=500).customer_pays_paise == 8900
    with SessionLocal() as db:  # migration 0016: every trade row at 500 bp
        assert {t.labour_gst_bp for t in db.scalars(select(TradeSetting))} <= {500}


def test_bill_says_5_pct_and_a_rate_change_applies_only_to_new_payments():
    admin = tok(ADMIN)
    j = Job(price=1000, trade="carpenter")  # Pune (state 27 = platform state) -> CGST + SGST
    b = client.get(f"/customer/jobs/{j.jid}/bill", headers=j.c).json()
    lab = next(l for l in b["lines"] if l["kind"] == "labour_gst")
    assert lab["description"] == "Govt GST on work (5%)" and lab["amount_paise"] == 5000 and lab["rate_bp"] == 500
    assert b["gst"]["labour_gst"]["cgst_paise"] == 2500 and b["gst"]["labour_gst"]["sgst_paise"] == 2500
    assert "18%" not in lab["description"] and next(l for l in b["lines"] if l["kind"] == "fee_gst")["description"] == "GST 18% on fees"
    try:
        r = client.put("/admin/trades/carpenter", headers=admin, json={"labour_gst_bp": 1200})
        assert r.status_code == 200 and r.json()["labour_gst_pct"] == 12
        k = Job(price=1000, trade="carpenter")
        assert k.accepted["labour_gst_inr"] == 120 and k.accepted["labour_gst_pct"] == 12
        kb = client.get(f"/customer/jobs/{k.jid}/bill", headers=k.c).json()
        assert next(l for l in kb["lines"] if l["kind"] == "labour_gst")["description"] == "Govt GST on work (12%)"
        # the earlier payment keeps its stored amount and rate
        b2 = client.get(f"/customer/jobs/{j.jid}/bill", headers=j.c).json()
        assert b2["labour_gst_paise"] == 5000 and b2["gst"]["labour_gst"]["rate_bp"] == 500
    finally:
        client.put("/admin/trades/carpenter", headers=admin, json={"labour_gst_bp": 500})
    with SessionLocal() as db:
        p = db.scalar(select(Payment).where(Payment.assignment_id == uuid.UUID(j.asg)))
        assert p.labour_gst_bp == 500 and p.labour_gst_paise == 5000
    # flag off -> no labour GST at all; rate stays stored for when it is switched back on
    assert client.put("/admin/trades/carpenter", headers=admin, json={"gst_on_labour": False}).json()["labour_gst_bp"] == 500
    try:
        assert Job(price=1000, trade="carpenter", pay=False).accepted["labour_gst_inr"] == 0
    finally:
        client.put("/admin/trades/carpenter", headers=admin, json={"gst_on_labour": True})


# ------------------------------------------------------------------ visit bonus by rating
def test_bonus_share_of_the_rating_rounded_to_the_paisa():
    assert [bonus.by_stars(2000, s) for s in (5, 4.5, 4, 3, 2, 1, 0)] == [2000, 1800, 1600, 1200, 800, 400, 0]
    assert bonus.by_stars(2000, 4.25) == 1700 and bonus.by_stars(2000, 4.75) == 1900
    assert bonus.by_stars(1999, 3) == 1199  # 1199.4 -> 1199 (half up)
    assert bonus.by_stars(2001, 2.5) == 1001  # 1000.5 -> 1001 (half up)
    assert bonus.by_stars(2000, 7) == 2000 and bonus.by_stars(2000, -1) == 0  # clamped


def _done(j: Job):
    j.complete()
    j.paid("cash")
    assert j.answer(True).json()["state"] == "confirmed"


def test_bonus_5_4_3_and_mixed_stars():
    for stars, want in ((5, 2000), (4, 1600), (3, 1200)):
        j = Job(price=300)
        _done(j)
        j.rate(stars)
        assert j.vb() == {"status": "earned", "amount": want, "max": 2000, "stars": stars, "basis": "rating"}
    j = Job(price=300)
    _done(j)
    j.rate(quality=5, timeliness=4, behaviour=5, value_for_money=4)  # overall 4.5 -> Rs 18
    assert j.vb()["amount"] == 1800 and j.vb()["stars"] == 4.5
    e = client.get("/worker/earnings", headers=j.w).json()["visit_bonus"]
    row = next(r for r in e["jobs"] if r["job_id"] == j.jid)
    assert row["stars"] == 4.5 and row["amount_inr"] == 18 and row["max_inr"] == 20 and row["rated"] and row["basis"] == "rating"
    assert e["max_per_job_inr"] == 20 and e["rating_based"] is True
    admin_rows = client.get("/admin/visit-bonuses", headers=tok(ADMIN)).json()["rows"]
    a = next(r for r in admin_rows if r["job_id"] == j.jid)
    assert a["stars"] == 4.5 and a["amount_inr"] == 18 and a["max_inr"] == 20


def test_rating_before_the_balance_is_confirmed_fixes_the_amount_too():
    j = Job(price=300)
    j.complete()
    j.rate(4)
    assert j.vb() == {"status": "pending", "amount": 1600, "max": 2000, "stars": 4, "basis": "rating"}
    j.paid("upi", "412345678901")
    j.answer(True)
    assert j.vb()["status"] == "earned" and j.vb()["amount"] == 1600


def test_unrated_is_pending_up_to_max_then_auto_rated_after_48h_and_not_paid_before():
    w, _ = worker()
    j = Job(price=300, w=w)
    _done(j)
    assert j.vb() == {"status": "earned", "amount": 2000, "max": 2000, "stars": None, "basis": None}  # "up to Rs 20"
    with SessionLocal() as db:  # unrated rows are never paid, even from an earlier month
        vb = bonus.of(db, db.get(Assignment, uuid.UUID(j.asg)))
        vb.month = "2000-01"
        db.commit()
        assert vb.id not in {r.id for r in bonus.due_rows(db)}
    e = client.get("/worker/earnings", headers=w).json()["visit_bonus"]
    assert e["awaiting_rating_jobs"] == 1 and e["awaiting_rating_up_to_inr"] == 20
    assert next(r for r in e["jobs"] if r["job_id"] == j.jid)["rated"] is False
    # 48 h without a rating: the neutral auto-rating counts as visit_bonus_auto_stars (5) -> the full Rs 20
    j.db(lambda db, a, p: setattr(a, "completed_at", datetime.now(timezone.utc) - timedelta(hours=49)))
    e = client.get("/worker/earnings", headers=w).json()["visit_bonus"]
    assert e["awaiting_rating_jobs"] == 0
    assert j.vb()["basis"] == "auto" and j.vb()["amount"] == 2000 and j.vb()["stars"] == 5
    # a real rating given later (still unpaid) replaces the auto one
    j.rate(2)
    assert j.vb()["basis"] == "rating" and j.vb()["amount"] == 800


def test_escrow_auto_confirm_auto_rating_sets_the_bonus():
    j = Job(price=300)
    j.start()
    assert client.post(f"/worker/assignments/{j.asg}/done", headers=j.w, json={"photos": ["https://picsum.photos/seed/v3a/800/600"]}).status_code == 200
    j.db(lambda db, a, p: setattr(a, "worker_done_at", datetime.now(timezone.utc) - timedelta(hours=49)))
    client.get("/worker/assignments", headers=j.w)  # the sweep: auto-confirm + neutral auto-rating
    assert j.vb()["basis"] == "auto" and j.vb()["amount"] == 2000 and j.vb()["status"] == "pending"  # balance not confirmed yet


def test_cancel_after_arrival_full_bonus_and_forfeits_stay_zero():
    b = Job(price=600)
    b.start()
    client.post(f"/customer/jobs/{b.jid}/cancel", headers=b.c)
    assert b.vb() == {"status": "earned", "amount": 2000, "max": 2000, "stars": None, "basis": "cancel"}
    # dispute lost after a rating: forfeited, nothing paid
    f = Job(price=500, trade="plumber")
    _done(f)
    f.rate(5)
    r = client.post(f"/customer/jobs/{f.jid}/refix", headers=f.c, json={"reason": "Leaking again after a day",
                                                                       "photos": ["https://picsum.photos/seed/v3a/800/600"]})
    assert r.status_code == 200, r.text
    assert f.vb()["status"] == "forfeited"
    with SessionLocal() as db:
        assert all(x.status != "forfeited" for x in bonus.due_rows(db))
    # admin restore -> earned with the amount from its rating (Rs 20 at 5*)
    rows = client.get("/admin/visit-bonuses?status=forfeited", headers=tok(ADMIN)).json()["rows"]
    mine = next(x for x in rows if x["job_id"] == f.jid)
    out = client.post(f"/admin/visit-bonuses/{mine['id']}/restore", headers=tok(ADMIN)).json()
    assert out["status"] == "earned" and out["amount_inr"] == 20 and out["stars"] == 5
