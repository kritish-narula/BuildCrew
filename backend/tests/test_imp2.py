"""imp2: worker feed hide / save marks, "best for you" score fields, earnings insights. Requires the seed."""
from datetime import timedelta

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import select

from app.db import SessionLocal
from app.domain import worker_extras
from app.domain.flows import today_ist
from app.main import app
from app.models import User, WorkerJobMark
from app.security import _hits, issue_token

client = TestClient(app)
RAMESH, IMRAN, NEW = "9200000001", "9200000003", "9200000008"


@pytest.fixture(autouse=True)
def _clear():
    _hits.clear()


def tok(phone: str) -> dict:
    with SessionLocal() as db:
        return {"Authorization": f"Bearer {issue_token(db.scalar(select(User).where(User.phone == phone)))}"}


def fresh_job() -> str:
    """A new open job for Priya with a mason and a plumber line (visible to Ramesh and Imran)."""
    item = lambda tr: {"trade": tr, "text_description": "Kitchen sink leaks under the basin and the wall behind it needs repair work.",  # noqa: E731
                       "description_language": "en", "photo_keys": ["https://picsum.photos/seed/t1/800/600", "https://picsum.photos/seed/t2/800/600"]}
    r = client.post("/customer/jobs", headers=tok("9100000001"), json={
        "location_lat": 18.5986, "location_lng": 73.7604, "address_text": "B-402 Wakad, Pune", "city": "Pune",
        "start_date": str(today_ist() + timedelta(days=1)), "work_items": [item("mason"), item("plumber")]})
    assert r.status_code == 200, r.text
    return r.json()["id"]


def _feed(h):
    r = client.get("/worker/feed", headers=h)
    assert r.status_code == 200, r.text
    return r.json()


def _reset(h):
    for j in _feed(h) + client.get("/worker/saved", headers=h).json():
        client.delete(f"/worker/jobs/{j['id']}/hide", headers=h)
        client.delete(f"/worker/jobs/{j['id']}/save", headers=h)


def test_feed_cards_carry_score_pay_and_saved():
    h = tok(RAMESH)
    rows = _feed(h)
    assert rows
    for r in rows:
        assert 0 <= r["match_score"] <= 100
        assert r["est_pay_inr"] > 0
        assert r["saved"] is False


def test_hide_with_reason_removes_from_feed_and_undo_restores():
    h = tok(RAMESH)
    _reset(h)
    rows = _feed(h)
    jid = fresh_job()
    assert jid in [r["id"] for r in rows + _feed(h)]
    assert client.post(f"/worker/jobs/{jid}/hide", headers=h, json={"reason": "low_pay"}).json() == {"ok": True}
    assert jid not in [r["id"] for r in _feed(h)]
    with SessionLocal() as db:
        m = db.scalar(select(WorkerJobMark).where(WorkerJobMark.kind == "hidden"))
        assert m.reason == "low_pay"
        assert worker_extras.hidden_reason_counts(db).get("low_pay", 0) >= 1
    assert client.get(f"/worker/jobs/{jid}", headers=h).json()["hidden"] is True
    assert client.delete(f"/worker/jobs/{jid}/hide", headers=h).status_code == 200
    assert jid in [r["id"] for r in _feed(h)]
    # idempotent, reason optional, bad reason rejected
    assert client.post(f"/worker/jobs/{jid}/hide", headers=h).status_code == 200
    assert client.post(f"/worker/jobs/{jid}/hide", headers=h, json={"reason": "too_far"}).status_code == 200
    assert client.post(f"/worker/jobs/{jid}/hide", headers=h, json={"reason": "nope"}).status_code == 422
    _reset(h)


def test_hiding_is_per_worker():
    a, b = tok(RAMESH), tok(IMRAN)
    jid = fresh_job()
    assert jid in [r["id"] for r in _feed(a)] and jid in [r["id"] for r in _feed(b)]
    client.post(f"/worker/jobs/{jid}/hide", headers=a, json={"reason": "not_my_work"})
    assert jid not in [r["id"] for r in _feed(a)]
    assert jid in [r["id"] for r in _feed(b)]
    _reset(a)


def test_save_for_later_and_interplay_with_hide():
    h = tok(RAMESH)
    _reset(h)
    jid = fresh_job()
    assert client.get("/worker/saved", headers=h).json() == []
    client.post(f"/worker/jobs/{jid}/save", headers=h)
    client.post(f"/worker/jobs/{jid}/save", headers=h)  # idempotent
    saved = client.get("/worker/saved", headers=h).json()
    assert [r["id"] for r in saved] == [jid] and saved[0]["saved"] is True
    assert next(r for r in _feed(h) if r["id"] == jid)["saved"] is True
    assert client.get(f"/worker/jobs/{jid}", headers=h).json()["saved"] is True
    # not interested beats the bookmark
    client.post(f"/worker/jobs/{jid}/hide", headers=h)
    assert client.get("/worker/saved", headers=h).json() == []
    # and saving brings a hidden job back
    client.post(f"/worker/jobs/{jid}/save", headers=h)
    assert jid in [r["id"] for r in _feed(h)]
    client.delete(f"/worker/jobs/{jid}/save", headers=h)
    assert client.get("/worker/saved", headers=h).json() == []
    _reset(h)


def test_marks_need_a_worker_and_a_real_job():
    h = tok(RAMESH)
    assert client.post("/worker/jobs/00000000-0000-0000-0000-000000000000/hide", headers=h).status_code == 404
    assert client.post("/worker/jobs/00000000-0000-0000-0000-000000000000/save", headers=h).status_code == 404
    assert client.get("/worker/saved").status_code in (401, 403)


def test_match_score_orders_near_urgent_good_customers_first():
    kw = dict(radius_km=15.0, min_wage_inr=1000.0)
    near = worker_extras.match_score(distance_km=1, urgent=False, est_pay_inr=2500, cust={"rating": 4.8, "pay": "on_time", "risk": None}, **kw)
    far = worker_extras.match_score(distance_km=14, urgent=False, est_pay_inr=2500, cust={"rating": 4.8, "pay": "on_time", "risk": None}, **kw)
    urgent = worker_extras.match_score(distance_km=14, urgent=True, est_pay_inr=2500, cust={"rating": 4.8, "pay": "on_time", "risk": None}, **kw)
    risky = worker_extras.match_score(distance_km=1, urgent=False, est_pay_inr=2500, cust={"rating": 4.8, "pay": "late", "risk": "late_pay"}, **kw)
    poor = worker_extras.match_score(distance_km=1, urgent=False, est_pay_inr=1000, cust={"rating": 4.8, "pay": "on_time", "risk": None}, **kw)
    assert near > far and urgent > far and near > risky and near > poor
    assert 0 <= worker_extras.match_score(distance_km=None, urgent=False, est_pay_inr=None, min_wage_inr=None, cust=None, radius_km=15.0) <= 100


def test_earnings_insights_shape_and_consistency():
    h = tok(RAMESH)
    r = client.get("/worker/earnings/insights", headers=h)
    assert r.status_code == 200, r.text
    d = r.json()
    assert len(d["weeks"]) == 8
    starts = [w["start"] for w in d["weeks"]]
    assert starts == sorted(starts)
    assert d["this_week_inr"] == d["weeks"][-1]["total_inr"] and d["last_week_inr"] == d["weeks"][-2]["total_inr"]
    assert d["history"], "seed gives Ramesh paid jobs"
    assert [x["date"] for x in d["history"]] == sorted((x["date"] for x in d["history"]), reverse=True)
    for x in d["history"]:
        assert x["month"] == x["date"][:7] and x["amount_inr"] > 0 and x["customer_name"]
    in8 = sum(w["total_inr"] for w in d["weeks"])
    assert abs(in8 - d["total_8w_inr"]) < 0.01
    if d["days_worked"]:
        assert d["avg_per_day_inr"] == round(in8 / d["days_worked"])
        assert d["best_trade"]["code"] and d["best_locality"]["name"]
    # the total in the history never exceeds what the earnings tab calls released money
    earned = client.get("/worker/earnings", headers=h).json()["total_earned_inr"]
    assert sum(x["amount_inr"] for x in d["history"]) <= earned + 0.01


def test_earnings_insights_empty_for_a_new_worker():
    d = client.get("/worker/earnings/insights", headers=tok(NEW)).json()
    assert len(d["weeks"]) == 8 and d["total_8w_inr"] == 0 and d["avg_per_day_inr"] == 0
    assert d["best_trade"] is None and d["best_locality"] is None and d["change_pct"] is None and d["history"] == []


def test_customers_cannot_use_worker_marks():
    with SessionLocal() as db:
        c = {"Authorization": f"Bearer {issue_token(db.scalar(select(User).where(User.phone == '9100000001')))}"}
    assert client.get("/worker/saved", headers=c).status_code == 403
    assert client.get("/worker/earnings/insights", headers=c).status_code == 403
