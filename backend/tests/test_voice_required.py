import uuid
from app.config import get_settings
from app.domain.flows import today_ist
from fastapi.testclient import TestClient

from app.main import app

c = TestClient(app)


def _login(phone):
    from sqlalchemy import select
    from app.db import SessionLocal
    from app.models import User
    from app.security import issue_token
    with SessionLocal() as db:
        user = db.scalar(select(User).where(User.phone == phone))
        return {"Authorization": f"Bearer {issue_token(user)}"}


def _photo(h):
    r = c.post("/media/upload", headers=h, data={"kind": "photo"}, files={"file": ("x.jpg", b"\xff\xd8fake" + uuid.uuid4().bytes)})
    assert r.status_code == 200, r.text
    return r.json()["key"]


def test_voice_note_required_when_enabled():
    s = get_settings()
    old = s.require_voice_note
    s.require_voice_note = True
    try:
        h = _login("9100000001")
        item = {"trade": "plumber", "text_description": "Kitchen tap leaking and the pipe under the sink drips all day long.",
                "description_language": "en", "photo_keys": [_photo(h), _photo(h)]}
        body = {"location_lat": 18.5, "location_lng": 73.8, "address_text": "Plot 4, Kothrud", "city": "Pune",
                "start_date": str(today_ist()), "work_items": [item]}
        r = c.post("/customer/jobs", headers=h, json=body)
        assert r.status_code == 422 and r.json()["error"]["code"] == "err.voice_required"
        item["audio_key"] = "audio/voice-note.m4a"
        item["audio_duration_sec"] = 20
        r = c.post("/customer/jobs", headers=h, json=body)
        assert r.status_code in (200, 201), r.text
    finally:
        s.require_voice_note = old
