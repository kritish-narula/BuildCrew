"""Edit a posted job before a hire, notification preferences (categories + quiet hours). Requires the seed."""
import uuid
from datetime import datetime, timedelta, timezone

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import select

from app import services
from app.db import SessionLocal
from app.domain import notify as nf
from app.domain.flows import today_ist
from app.main import app
from app.models import AuditLog, Job, User
from app.security import _hits, issue_token

client = TestClient(app)
CUST, PLUMBER, MASON = "9100000003", "9200000003", "9200000001"
TEXT = "Kitchen sink is leaking under the counter, please fix the pipe and the tap."
TEXT2 = "Kitchen sink AND the bathroom basin are leaking under the counter, please fix both pipes and the taps."


@pytest.fixture(autouse=True)
def _clean():
    _hits.clear()


def tok(phone):
    with SessionLocal() as db:
        return {"Authorization": f"Bearer {issue_token(db.scalar(select(User).where(User.phone == phone)))}"}


def photo(h):
    return client.post("/media/upload", headers=h, data={"kind": "photo"},
                       files={"file": ("x.jpg", b"\xff\xd8fake" + uuid.uuid4().bytes)}).json()["key"]


def post(c, n_photos=2, urgent=False, extra=None):
    body = {"location_lat": 18.5986, "location_lng": 73.7604, "address_text": "B-402 Wakad",
            "start_date": str(today_ist() + timedelta(days=1)), "urgent": urgent,
            "work_items": [{"trade": "plumber", "text_description": TEXT, "description_language": "en",
                            "audio_key": "audio/v1.m4a", "audio_duration_sec": 12,
                            "photo_keys": [photo(c) for _ in range(n_photos)]}]}
    body.update(extra or {})
    r = client.post("/customer/jobs", headers=c, json=body)
    assert r.status_code == 200, r.text
    return r.json()["id"]


def item(c, jid):
    return client.get(f"/customer/jobs/{jid}", headers=c).json()["work_items"][0]


def test_edit_description_photos_voice_schedule_and_quoted_workers_are_told():
    c, w = tok(CUST), tok(PLUMBER)
    jid = post(c)
    bid = client.post("/worker/bids", headers=w, json={"job_id": jid, "price_inr": 1500}).json()["id"]
    it = item(c, jid)
    assert len(it["photo_ids"]) == 2 and client.get(f"/customer/jobs/{jid}", headers=c).json()["can_edit"] is True
    day = str(today_ist() + timedelta(days=3))
    r = client.patch(f"/customer/jobs/{jid}", headers=c, json={
        "work_items": [{"id": it["id"], "text_description": TEXT2, "audio_key": "audio/v2.m4a", "audio_duration_sec": 20,
                        "audio_size_bytes": 9000, "remove_photo_ids": [it["photo_ids"][0]], "add_photo_keys": [photo(c), photo(c)]}],
        "start_date": day, "time_slot": "afternoon", "scheduled_for": f"{day}T13:00:00+05:30"})
    assert r.status_code == 200, r.text
    out = r.json()
    assert out["changed"] == ["photos", "voice", "description", "schedule"] and out["notified_workers"] == 1
    d = client.get(f"/customer/jobs/{jid}", headers=c).json()
    wi = d["work_items"][0]
    assert wi["text"] == TEXT2 and len(wi["photo_ids"]) == 3 and wi["audio"]["duration_sec"] == 20
    assert d["start_date"] == day and d["time_slot"] == "afternoon" and d["edited_at"]
    # the quoting worker is notified and sees "job changed" until he re-quotes
    n = [x for x in client.get("/notifications", headers=w).json()["items"] if x["kind"] == "job_edited"]
    assert n and n[0]["job_id"] == jid and "Neha" in n[0]["body"] and n[0]["link"] == f"/job/{jid}"
    assert client.get(f"/worker/jobs/{jid}", headers=w).json()["my_bid"]["job_changed"] is True
    assert [b for b in client.get("/worker/bids", headers=w).json() if b["id"] == bid][0]["job_changed"] is True
    # re-quote (same price) confirms it
    client.post("/worker/bids", headers=w, json={"job_id": jid, "price_inr": 1500})
    assert client.get(f"/worker/jobs/{jid}", headers=w).json()["my_bid"]["job_changed"] is False
    with SessionLocal() as db:
        assert db.scalar(select(AuditLog).where(AuditLog.action == "job.edited", AuditLog.entity_id == jid))
    # a worker who quotes AFTER the edit has nothing to re-check
    m = tok(MASON)
    jid2 = post(c)
    it2 = item(c, jid2)
    client.patch(f"/customer/jobs/{jid2}", headers=c, json={"work_items": [{"id": it2["id"], "text_description": TEXT2}]})
    client.post("/worker/bids", headers=w, json={"job_id": jid2, "price_inr": 900})
    assert client.get(f"/worker/jobs/{jid2}", headers=w).json()["my_bid"]["job_changed"] is False
    del m


def test_edit_validations_match_posting_and_noop_does_not_notify():
    c, w = tok(CUST), tok(PLUMBER)
    jid = post(c)
    it = item(c, jid)
    base = f"/customer/jobs/{jid}"
    # < 2 photos left
    r = client.patch(base, headers=c, json={"work_items": [{"id": it["id"], "remove_photo_ids": [it["photo_ids"][0]]}]})
    assert r.status_code == 422 and r.json()["error"]["code"] == "err.photos_required"
    # > 5 photos
    r = client.patch(base, headers=c, json={"work_items": [{"id": it["id"], "add_photo_keys": [photo(c) for _ in range(4)]}]})
    assert r.status_code == 422 and r.json()["error"]["code"] == "err.too_many_photos"
    # description < 50
    r = client.patch(base, headers=c, json={"work_items": [{"id": it["id"], "text_description": "too short"}]})
    assert r.status_code == 422 and r.json()["error"]["code"] == "err.description_short"
    # date in the past
    r = client.patch(base, headers=c, json={"start_date": str(today_ist() - timedelta(days=1))})
    assert r.status_code == 422 and r.json()["error"]["code"] == "err.date_in_past"
    # a work item of another job
    other = item(c, post(c))
    r = client.patch(base, headers=c, json={"work_items": [{"id": other["id"], "text_description": TEXT2}]})
    assert r.status_code == 404
    # nothing was written by the failures; a no-change edit notifies nobody
    client.post("/worker/bids", headers=w, json={"job_id": jid, "price_inr": 1500})
    r = client.patch(base, headers=c, json={"work_items": [{"id": it["id"], "text_description": TEXT}]})
    assert r.status_code == 200 and r.json()["changed"] == [] and r.json()["notified_workers"] == 0
    assert client.get(f"/customer/jobs/{jid}", headers=c).json()["edited_at"] is None
    # voice note required when the rule is on and the job has none (posted before the rule)
    from app.config import get_settings
    s = get_settings()
    no_voice = post(c, extra={"work_items": [{"trade": "plumber", "text_description": TEXT, "description_language": "en",
                                              "photo_keys": [photo(c), photo(c)]}]})
    nv = item(c, no_voice)
    old, s.require_voice_note = s.require_voice_note, True
    try:
        r = client.patch(f"/customer/jobs/{no_voice}", headers=c, json={"work_items": [{"id": nv["id"], "text_description": TEXT2}]})
        assert r.status_code == 422 and r.json()["error"]["code"] == "err.voice_required"
        r = client.patch(f"/customer/jobs/{no_voice}", headers=c, json={"work_items": [{"id": nv["id"], "text_description": TEXT2, "audio_key": "audio/new.m4a", "audio_duration_sec": 9}]})
        assert r.status_code == 200 and r.json()["changed"] == ["voice", "description"]
    finally:
        s.require_voice_note = old


def test_only_the_owner_before_a_hire_can_edit():
    c, w = tok(CUST), tok(PLUMBER)
    jid = post(c)
    it = item(c, jid)
    assert client.patch(f"/customer/jobs/{jid}", headers=w, json={}).status_code == 403
    assert client.patch(f"/customer/jobs/{jid}", headers=tok("9100000001"), json={}).status_code == 404
    bid = client.post("/worker/bids", headers=w, json={"job_id": jid, "price_inr": 1500}).json()["id"]
    assert client.post(f"/customer/jobs/{jid}/bids/{bid}/accept", headers=c).status_code == 200
    r = client.patch(f"/customer/jobs/{jid}", headers=c, json={"work_items": [{"id": it["id"], "text_description": TEXT2}]})
    assert r.status_code == 409 and r.json()["error"]["code"] == "err.job_not_editable"
    assert client.get(f"/customer/jobs/{jid}", headers=c).json()["can_edit"] is False
    # cancelled jobs cannot be edited either, but can be posted again (prefill with photo keys)
    j2 = post(c)
    client.post(f"/customer/jobs/{j2}/cancel", headers=c)
    assert client.patch(f"/customer/jobs/{j2}", headers=c, json={}).status_code == 409
    d = client.get(f"/customer/jobs/{j2}/repost", headers=c).json()
    assert d["items"][0]["trade"] == "plumber" and len(d["items"][0]["photos"]) == 2 and d["items"][0]["photos"][0]["key"]
    assert d["items"][0]["audio"]["key"] == "audio/v1.m4a" and d["address_text"] == "B-402 Wakad"


def test_urgent_toggle_rules():
    c = tok(CUST)
    jid = post(c)
    r = client.patch(f"/customer/jobs/{jid}", headers=c, json={"urgent": True})
    assert r.status_code == 200 and r.json()["changed"] == ["urgent"]
    d = client.get(f"/customer/jobs/{jid}", headers=c).json()
    assert d["urgent"] is True and d["time_slot"] == "exact"
    r = client.patch(f"/customer/jobs/{jid}", headers=c, json={"urgent": False})
    assert r.json()["changed"] == ["urgent"] and client.get(f"/customer/jobs/{jid}", headers=c).json()["urgent"] is False
    # a "send to one worker first" request cannot become urgent
    with SessionLocal() as db:
        wid = str(db.scalar(select(User.id).where(User.phone == PLUMBER)))
    j3 = post(c, extra={"direct_worker_id": wid})
    r = client.patch(f"/customer/jobs/{j3}", headers=c, json={"urgent": True})
    assert r.status_code == 422 and r.json()["error"]["code"] == "err.urgent_not_allowed"


# ------------------------------------------------------------------ notification preferences
def test_prefs_defaults_roundtrip_and_validation():
    w = tok(PLUMBER)
    p = client.get("/me/notification-prefs", headers=w).json()
    assert p == {"categories": {"quotes": True, "work": True, "payments": True, "messages": True, "offers": True},
                 "quiet": {"enabled": False, "start": "22:00", "end": "07:00"}}
    r = client.put("/me/notification-prefs", headers=w, json={"categories": {"messages": False}, "quiet": {"enabled": True, "start": "21:30", "end": "06:00"}})
    assert r.status_code == 200
    p = client.get("/me/notification-prefs", headers=w).json()
    assert p["categories"]["messages"] is False and p["categories"]["work"] is True and p["quiet"] == {"enabled": True, "start": "21:30", "end": "06:00"}
    assert client.put("/me/notification-prefs", headers=w, json={"categories": {"nonsense": False}}).status_code == 422
    assert client.put("/me/notification-prefs", headers=w, json={"quiet": {"enabled": True, "start": "25:00", "end": "07:00"}}).status_code == 422
    assert client.put("/me/notification-prefs", headers=w, json={"categories": {"messages": True}, "quiet": {"enabled": False}}).status_code == 200


def test_quiet_hours_window_math_in_ist():
    q = {"enabled": True, "start": "22:00", "end": "07:00"}
    ist = timezone(timedelta(hours=5, minutes=30))
    at = lambda h, m=0: datetime(2026, 6, 1, h, m, tzinfo=ist)  # noqa: E731
    assert nf.in_quiet_hours(q, at(23)) and nf.in_quiet_hours(q, at(2)) and nf.in_quiet_hours(q, at(6, 59))
    assert not nf.in_quiet_hours(q, at(7)) and not nf.in_quiet_hours(q, at(12)) and not nf.in_quiet_hours(q, at(21, 59))
    assert not nf.in_quiet_hours({**q, "enabled": False}, at(23))
    day = {"enabled": True, "start": "13:00", "end": "15:00"}
    assert nf.in_quiet_hours(day, at(14)) and not nf.in_quiet_hours(day, at(16))
    assert nf.category_of("new_quote") == "quotes" and nf.category_of("chat_message") == "messages" \
        and nf.category_of("payment_held") == "payments" and nf.category_of("work_finished") == "work" \
        and nf.category_of("referral_reward") == "offers" and nf.category_of("job_edited") == "quotes"


def _push_for(token, since):
    return [m for m in services.push().sent[since:] if m["token"] == token]


def test_push_respects_categories_and_quiet_hours_but_inbox_still_records(monkeypatch):
    c, w = tok(CUST), tok(PLUMBER)
    token = "fcm-" + uuid.uuid4().hex
    assert client.post("/me/push-token", headers=w, json={"token": token}).status_code == 200
    push = services.push()
    n0 = len(push.sent)
    jid = post(c)  # new_job -> "work" category: delivered, with sound
    got = _push_for(token, n0)
    assert got and got[0]["data"]["kind"] == "new_job" and "silent" not in got[0]["data"]
    # work category off: inbox row yes, push no
    client.put("/me/notification-prefs", headers=w, json={"categories": {"work": False}})
    n1 = len(push.sent)
    jid2 = post(c)
    assert not _push_for(token, n1)
    assert any(x["job_id"] == jid2 for x in client.get("/notifications", headers=w).json()["items"])
    client.put("/me/notification-prefs", headers=w, json={"categories": {"work": True}})
    # quiet hours around "now": delivered but silent; the window is forced by faking the clock
    n2 = len(push.sent)
    now_ist = datetime.now(timezone.utc).astimezone(nf.IST)
    start = (now_ist - timedelta(minutes=30)).strftime("%H:%M")
    end = (now_ist + timedelta(minutes=30)).strftime("%H:%M")
    client.put("/me/notification-prefs", headers=w, json={"quiet": {"enabled": True, "start": start, "end": end}})
    post(c)
    got = _push_for(token, n2)
    assert got and got[0]["data"].get("silent") == "1"
    client.put("/me/notification-prefs", headers=w, json={"quiet": {"enabled": False}})
    client.delete("/me/push-token", headers=w, params={"token": token})
    del jid
