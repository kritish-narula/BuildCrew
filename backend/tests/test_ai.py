"""AI job summaries: rule extraction (en / hi / Hinglish), quantities -> price model, Claude provider request + parsing (mock
transport, no network), failure fallback, customer override, PII stripping, background-task idempotency."""
import json
import uuid
from types import SimpleNamespace as NS

import httpx
import pytest
from fastapi.testclient import TestClient

from app.config import get_settings
from app.domain import pricing
from app.domain.flows import today_ist
from app.main import app
from app.services import ai

c = TestClient(app)
RULES = ai.RuleBasedProvider()


def _login(phone):
    from sqlalchemy import select
    from app.db import SessionLocal
    from app.models import User
    from app.security import issue_token
    with SessionLocal() as db:
        return {"Authorization": f"Bearer {issue_token(db.scalar(select(User).where(User.phone == phone)))}"}


def _photo(h):
    r = c.post("/media/upload", headers=h, data={"kind": "photo"}, files={"file": ("x.jpg", b"\xff\xd8fake" + uuid.uuid4().bytes)})
    assert r.status_code == 200, r.text
    return r.json()["key"]


_made: list[tuple[dict, str]] = []


@pytest.fixture(autouse=True)
def _cancel_jobs_after():
    """Jobs posted here must not stay open: other suites pick "the first open job" and expect one with a voice note."""
    yield
    while _made:
        h, jid = _made.pop()
        c.post(f"/customer/jobs/{jid}/cancel", headers=h)


def _post(h, text, trade="plumber", lang="en", **extra):
    body = {"location_lat": 18.5, "location_lng": 73.8, "address_text": "Flat 12, Green Park Society, Kothrud", "city": "Pune",
            "start_date": str(today_ist()),
            "work_items": [{"trade": trade, "text_description": text, "description_language": lang,
                            "photo_keys": [_photo(h), _photo(h)], **extra}]}
    r = c.post("/customer/jobs", headers=h, json=body)
    assert r.status_code == 200, r.text
    _made.append((h, r.json()["id"]))
    return r.json()["id"]


def _item(job_id):
    from sqlalchemy import select
    from app.db import SessionLocal
    from app.models import WorkItem
    with SessionLocal() as db:
        wi = db.scalar(select(WorkItem).where(WorkItem.job_id == uuid.UUID(job_id)))
        db.expunge(wi)
        return wi


class Counting:
    name, uses_images = "rules", False

    def __init__(self):
        self.calls = 0

    def summarize(self, req):
        self.calls += 1
        return RULES.summarize(req)


@pytest.fixture
def counting():
    p = Counting()
    ai.set_provider(p)
    yield p
    ai.set_provider(None)


# ------------------------------------------------------------------ rules
def test_rules_hinglish_plumber_example():
    r = RULES.summarize(ai.AiRequest(trade="plumber", text="bathroom ka nal tapak raha hai, neeche wala pipe bhi badalna hai"))
    assert r["source"] == "rules"
    assert r["summary"]["en"] == "Bathroom: tap leaking; replace pipe. 1 point."
    assert r["summary"]["hi"] == "बाथरूम: नल टपक रहा है, पाइप बदलनी है। 1 पॉइंट।"
    assert "nal tapak raha hai" in r["summary"]["en_IN"]
    d = r["details"]
    assert d["trade"] == "plumber" and d["quantities"]["points"] == 1 and d["urgency"] == "normal"
    assert set(d["tasks"]) == {"tap leaking", "replace pipe"} and 0 < d["confidence"] <= 1


def test_rules_hindi_devanagari_quantities_and_urgency():
    r = RULES.summarize(ai.AiRequest(trade="electrician", text="रसोई में ३ सॉकेट और दो पंखे लगाने हैं, 2 दिन का काम, जल्दी"))
    d = r["details"]
    assert d["quantities"]["points"] == 3 and d["quantities"]["days"] == 2   # Devanagari digit + first match
    assert d["urgency"] == "soon" and "Switch off the main power before starting" in d["safety"]
    assert r["summary"]["hi"].startswith("रसोई:") and "3 पॉइंट" in r["summary"]["hi"]


def test_rules_english_painter_and_mason_units():
    p = RULES.summarize(ai.AiRequest(trade="painter", text="Paint 2 rooms, about 900 sq ft in total, 4 days. Urgent please"))["details"]
    assert p["quantities"] == {"points": None, "sqft": 900, "ft": None, "days": 4, "rooms": 2} and p["urgency"] == "urgent"
    m = RULES.summarize(ai.AiRequest(trade="mason", text="Compound wall 40 ft, 5 ft height"))["details"]
    assert m["quantities"]["ft"] == 40 and m["quantities"]["sqft"] is None and "bricks" in m["materials_hint"]
    assert "Work at height" not in " ".join(m["safety"])      # "5 ft height" is not "work at height"


def test_whole_flat_pipeline_is_not_one_point():
    d = RULES.summarize(ai.AiRequest(trade="plumber", text="Full flat pipeline replacement, old pipes"))["details"]
    assert d["quantities"]["points"] is None
    assert pricing.estimate_item("plumber", "Full flat pipeline replacement, old pipes", "Pune", d)["basis"] == "3 day"


def test_rules_unknown_text_still_gives_a_summary():
    r = RULES.summarize(ai.AiRequest(trade="helper", text="kuch kaam hai"))
    assert r["summary"]["en"].startswith("Helper:") and r["details"]["confidence"] <= 0.3


def test_localised_details_in_view():
    wi = NS(trade="plumber", ai_summary=RULES.summarize(ai.AiRequest(trade="plumber", text="pipe badalna hai"))["summary"],
            ai_details={"trade": "plumber", "tasks": ["replace pipe"], "quantities": {"points": 1}, "materials_hint": ["pipe", "fittings"],
                        "urgency": "normal", "safety": ["Gas nearby - keep flames away"], "confidence": 0.7},
            ai_summary_override=None, ai_source="rules", ai_at=None)
    hi = ai.view(wi, "hi")
    assert hi["details"]["materials_hint"] == ["पाइप", "फिटिंग"] and hi["details"]["safety"][0].startswith("पास में गैस")
    assert hi["lang"] == "hi" and set(hi["langs"]) == {"en", "hi", "en_IN"} and hi["edited"] is False
    assert ai.view(wi, "en")["details"]["materials_hint"] == ["pipe", "fittings"]
    assert ai.view(wi, "ta")["lang"] == "en"                 # Dravidian language without a translator -> English
    assert ai.view(wi, "mr")["lang"] == "hi"                 # near-Hindi language -> Hindi
    assert ai.view(NS(ai_summary=None, ai_summary_override=None), "hi") is None


# ------------------------------------------------------------------ quantities -> price model
def test_ai_quantities_feed_the_estimate():
    plain = pricing.estimate_item("painter", "दीवारों पर रंग करवाना है, पूरा घर", "Pune")
    with_q = pricing.estimate_item("painter", "दीवारों पर रंग करवाना है, पूरा घर", "Pune", {"quantities": {"sqft": 900}, "tasks": ["wall painting"]})
    assert plain["basis"] == "750 sq ft" and with_q["basis"] == "900 sq ft" and with_q["median_inr"] > plain["median_inr"]
    rooms = pricing.estimate_item("painter", "paint", "Pune", {"quantities": {"rooms": 2}})
    assert rooms["basis"] == "700 sq ft"
    wall = pricing.estimate_item("mason", "chardiwari banani hai deewar", "Pune", {"quantities": {"ft": 40}})
    assert wall["basis"] == "40 ft wall" and wall["est_days"] == 5
    pts = pricing.estimate_item("electrician", "teen socket lagane hain", "Pune", {"quantities": {"points": 3}})
    assert pts["basis"] == "3 points"
    # junk quantities are ignored, regex still works
    assert pricing.estimate_item("painter", "repaint 900 sq ft", "Pune", {"quantities": {"sqft": "x"}})["basis"] == "900 sq ft"


def test_hindi_tap_leak_is_a_small_fix_even_with_one_inferred_point():
    q = RULES.summarize(ai.AiRequest(trade="plumber", text="नल टपक रहा है"))["details"]
    est = pricing.estimate_item("plumber", "नल टपक रहा है", "Pune", q)
    assert est["basis"] == "small fix"


def test_fair_range_uses_work_item_details():
    base = NS(city="Pune", work_items=[NS(trade="painter", text_description="paint the house", transcript=None, ai_details=None)])
    big = NS(city="Pune", work_items=[NS(trade="painter", text_description="paint the house", transcript=None,
                                         ai_details={"quantities": {"sqft": 1800}})])
    assert pricing.fair_range(big)["median"] > pricing.fair_range(base)["median"] * 1.8


# ------------------------------------------------------------------ PII
def test_redact_strips_phone_numbers_and_address():
    t = ai.redact("call 98765 43210 or +91-98765-43210 or 9876543210, 350 sq ft, pin 411038, Flat 12 Green Park Society",
                  ("Flat 12 Green Park Society",))
    assert "9876" not in t and "98765" not in t and "411038" not in t and "Green Park" not in t
    assert "350 sq ft" in t
    assert ai.redact("mail me at a.b@x.com, ९८७६५४३२१०") == "mail me at [hidden], [hidden]"


# ------------------------------------------------------------------ Claude provider
GOOD = {"summary": {"en": "Bathroom tap leaking; replace the pipe under the sink. 1 point.",
                    "hi": "बाथरूम का नल टपक रहा है, सिंक के नीचे की पाइप बदलनी है। 1 पॉइंट।",
                    "en_IN": "Bathroom ka nal tapak raha hai, sink ke neeche ki pipe badalni hai. 1 point."},
        "details": {"trade": "plumber", "tasks": ["fix leaking tap", "replace pipe"], "quantities": {"points": 1, "sqft": None, "ft": None, "days": None},
                    "materials_hint": ["pipe"], "urgency": "bogus", "safety": [], "confidence": 1.7}}


def _claude(handler, **kw):
    return ai.ClaudeProvider("sk-test", "claude-sonnet-5-5", transport=httpx.MockTransport(handler), **kw)


def test_claude_request_shape_and_parsing():
    seen = {}

    def handler(request: httpx.Request):
        seen["url"], seen["headers"], seen["body"] = str(request.url), request.headers, json.loads(request.content)
        return httpx.Response(200, json={"content": [{"type": "text", "text": "Here you go:\n```json\n" + json.dumps(GOOD) + "\n```"}]})

    req = ai.AiRequest(trade="plumber", text="Nal tapak raha hai. Call me on 98765 43210", transcript="neeche wala pipe bhi badalna hai",
                       lang="hi", photos=[("image/jpeg", b"\xff\xd8a"), ("image/png", b"\x89PNG"), ("image/jpeg", b"c"), ("image/jpeg", b"d")],
                       redact_extra=("Flat 12 Green Park",))
    out = _claude(handler).summarize(req)
    assert seen["url"] == "https://api.anthropic.com/v1/messages"
    assert seen["headers"]["x-api-key"] == "sk-test" and seen["headers"]["anthropic-version"] == "2023-06-01"
    b = seen["body"]
    assert b["model"] == "claude-sonnet-5-5" and b["max_tokens"] == 700 and b["system"].startswith("You write job summaries")
    content = b["messages"][0]["content"]
    images = [x for x in content if x["type"] == "image"]
    assert len(images) == 3 and images[0]["source"]["type"] == "base64" and images[1]["source"]["media_type"] == "image/png"
    text = content[-1]["text"]
    assert content[-1]["type"] == "text" and "neeche wala pipe" in text and "98765" not in text and "[hidden]" in text
    assert out["source"] == "claude"
    assert out["summary"]["hi"].startswith("बाथरूम") and out["details"]["quantities"]["points"] == 1
    assert out["details"]["urgency"] == "normal" and out["details"]["confidence"] == 1.0   # enum + range enforced
    assert out["details"]["tasks"] == ["fix leaking tap", "replace pipe"]


def test_claude_partial_reply_is_completed_from_rules():
    reply = {"summary": {"en": "Tap leaking. 1 point."}, "details": {"quantities": {"points": "2"}}}
    p = _claude(lambda r: httpx.Response(200, json={"content": [{"type": "text", "text": json.dumps(reply)}]}))
    out = p.summarize(ai.AiRequest(trade="plumber", text="nal tapak raha hai"))
    assert out["summary"]["en"] == "Tap leaking. 1 point." and out["summary"]["hi"]            # hi came from the rules
    assert out["details"]["quantities"]["points"] == 2 and out["details"]["trade"] == "plumber"


@pytest.mark.parametrize("handler", [
    lambda r: httpx.Response(500, json={"error": "boom"}),
    lambda r: httpx.Response(200, json={"content": [{"type": "text", "text": "sorry, I cannot do that"}]}),
    lambda r: httpx.Response(200, json={"content": [{"type": "text", "text": '{"summary": {}}'}]}),
    lambda r: (_ for _ in ()).throw(httpx.ConnectTimeout("slow")),
])
def test_failure_falls_back_to_rules(handler):
    out = ai.summarize(ai.AiRequest(trade="plumber", text="nal tapak raha hai"), _claude(handler))
    assert out["source"] == "rules" and "tap leaking" in out["summary"]["en"].lower()


def test_provider_selection():
    s = get_settings().model_copy(update={"anthropic_api_key": "", "ai_provider": "auto"})
    assert isinstance(ai.build_provider(s), ai.RuleBasedProvider)
    assert isinstance(ai.build_provider(s.model_copy(update={"anthropic_api_key": "k"})), ai.ClaudeProvider)
    assert isinstance(ai.build_provider(s.model_copy(update={"anthropic_api_key": "k", "ai_provider": "rules"})), ai.RuleBasedProvider)
    assert isinstance(ai.build_provider(s.model_copy(update={"ai_provider": "claude"})), ai.RuleBasedProvider)  # no key -> rules
    assert get_settings().ai_model == "claude-sonnet-5-5"


# ------------------------------------------------------------------ API: background task, idempotency, override, worker view
def test_job_gets_summary_in_background_and_it_is_idempotent(counting):
    h = _login("9100000001")
    jid = _post(h, "bathroom ka nal tapak raha hai, neeche wala pipe bhi badalna hai. Phone 98765 43210 par call karo.", lang="hi")
    wi = _item(jid)
    assert counting.calls == 1 and wi.ai_source == "rules" and wi.ai_at is not None and wi.ai_details["quantities"]["points"] == 1
    assert "98765" not in json.dumps(wi.ai_summary, ensure_ascii=False)
    from app.db import SessionLocal
    from app.models import WorkItem
    with SessionLocal() as db:
        w = db.get(WorkItem, wi.id)
        assert ai.process(db, w) is False and counting.calls == 1            # same inputs -> nothing to do
        assert ai.process(db, w, force=True) is True and counting.calls == 2
    ai.run_for_items([wi.id])
    assert counting.calls == 2                                                 # the background runner is idempotent too
    # worker sees it in his language, in the feed card and in the detail
    w = _login("9200000003")
    detail = c.get(f"/worker/jobs/{jid}", headers=w).json()
    a = detail["work_items"][0]["ai"]
    assert a["lang"] in ("hi", "en") and a["details"]["quantities"]["points"] == 1 and a["source"] == "rules" and not a["edited"]
    feed = {r["id"]: r for r in c.get("/worker/feed", headers=w).json()}
    if jid in feed:
        assert feed[jid]["ai"]["text"]


def test_edit_regenerates_and_clears_override(counting):
    h = _login("9100000001")
    jid = _post(h, "bathroom ka nal tapak raha hai, neeche wala pipe bhi badalna hai.", lang="hi")
    wi = _item(jid)
    r = c.put(f"/customer/jobs/{jid}/work-items/{wi.id}/summary", headers=h, json={"text": "Sirf tap theek karna hai", "lang": "hi"})
    assert r.status_code == 200 and r.json()["ai"]["edited"] and r.json()["ai"]["text"] == "Sirf tap theek karna hai"
    calls = counting.calls
    # a photo-only edit re-summarises (new inputs) but keeps the customer's wording
    r = c.patch(f"/customer/jobs/{jid}", headers=h, json={"work_items": [{"id": str(wi.id), "add_photo_keys": [_photo(h)]}]})
    assert r.status_code == 200 and counting.calls == calls + 1
    assert _item(jid).ai_summary_override["text"] == "Sirf tap theek karna hai"
    # a text edit changes the work: summary regenerated, old correction dropped
    r = c.patch(f"/customer/jobs/{jid}", headers=h, json={"work_items": [{"id": str(wi.id), "description_language": "en",
                "text_description": "Replace the kitchen tap and fix 3 sockets near the sink, about 2 days of work."}]})
    assert r.status_code == 200 and counting.calls == calls + 2
    again = _item(jid)
    assert again.ai_summary_override is None and again.ai_summary["en"] != wi.ai_summary["en"]
    assert "tap" in " ".join(again.ai_details["tasks"])


def test_override_wins_for_workers_and_can_be_cleared(counting):
    h = _login("9100000001")
    jid = _post(h, "Replace the bathroom tap and the pipe under the sink, about 1 point of work.", lang="en")
    wi = _item(jid)
    r = c.put(f"/customer/jobs/{jid}/work-items/{wi.id}/summary", headers=h, json={"text": "  Tap badalna hai, 98765 43210  ", "lang": "en_IN"})
    assert r.status_code == 200
    w = _login("9200000003")
    a = c.get(f"/worker/jobs/{jid}", headers=w).json()["work_items"][0]["ai"]
    assert a["edited"] and a["source"] == "customer" and a["text"] == "Tap badalna hai, [hidden]" and a["details"]["quantities"]["points"] == 1
    assert c.put(f"/customer/jobs/{jid}/work-items/{wi.id}/summary", headers=_login("9100000003"), json={"text": "x"}).status_code == 404
    r = c.put(f"/customer/jobs/{jid}/work-items/{wi.id}/summary", headers=h, json={"text": ""})
    assert r.json()["ai"]["edited"] is False
    b = c.get(f"/customer/jobs/{jid}", headers=h).json()["work_items"][0]["ai"]
    assert b["source"] == "rules"


def test_customer_correction_at_posting_time(counting):
    h = _login("9100000001")
    jid = _post(h, "Replace the bathroom tap and the pipe under the sink, about 1 point of work.", lang="en",
                ai_summary_text="Bathroom tap + pipe, 1 point", ai_summary_lang="en")
    a = c.get(f"/customer/jobs/{jid}", headers=h).json()["work_items"][0]["ai"]
    assert a["edited"] and a["text"] == "Bathroom tap + pipe, 1 point"


def test_ai_estimate_uses_stored_quantities(counting):
    h = _login("9100000001")
    jid = _post(h, "Paint the whole flat, three bedrooms and a hall. Please finish in 2 days with good finish.", trade="painter", lang="en")
    wi = _item(jid)
    assert wi.ai_details["quantities"]["days"] == 2
    from app.db import SessionLocal
    from app.models import WorkItem
    with SessionLocal() as db:
        w = db.get(WorkItem, wi.id)
        w.ai_details = {**w.ai_details, "quantities": {"points": None, "sqft": 1500, "ft": None, "days": None, "rooms": None}}
        db.commit()
    est = c.get("/customer/price-estimate", headers=h, params={"job_id": jid}).json()
    assert est["items"][0]["basis"] == "1500 sq ft"


# ------------------------------------------------------------------ preview endpoint + flag
def test_preview_endpoint(counting):
    h = _login("9100000001")
    r = c.post("/customer/ai/summarize", headers=h, json={"text": "Fix the tap, 1 point. Call 9876543210", "trade": "plumber", "lang": "hi",
                                                          "photo_keys": [_photo(h)]})
    assert r.status_code == 200, r.text
    j = r.json()
    assert j["available"] and j["text"] and j["lang"] == "hi" and j["details"]["quantities"]["points"] == 1 and "9876543210" not in json.dumps(j)
    # somebody else's key is refused
    other = _photo(_login("9100000003"))
    assert c.post("/customer/ai/summarize", headers=h, json={"text": "x", "trade": "plumber", "photo_keys": [other]}).status_code == 403
    assert c.post("/customer/ai/summarize", json={"text": "x", "trade": "plumber"}).status_code in (401, 403)


def test_seeded_jobs_have_summaries():
    w = _login("9200000003")
    feed = c.get("/worker/feed", headers=w).json()
    assert feed and all(r["ai"] and r["ai"]["text"] for r in feed if r["kind"] == "single")


def test_feature_flag_off():
    s = get_settings()
    s.ai_summary_enabled = False
    try:
        h = _login("9100000001")
        assert c.post("/customer/ai/summarize", headers=h, json={"text": "tap", "trade": "plumber"}).json() == {"available": False}
        jid = _post(h, "bathroom ka nal tapak raha hai, neeche wala pipe bhi badalna hai.", lang="hi")
        assert _item(jid).ai_summary is None
        w = _login("9200000003")
        assert c.get(f"/worker/jobs/{jid}", headers=w).json()["work_items"][0]["ai"] is None
    finally:
        s.ai_summary_enabled = True


def test_amp_ratings_not_counted_as_points():
    assert ai.extract_quantities("add 4 new 16A sockets")["points"] == 4
    assert ai.extract_quantities("4 नए 16A सॉकेट")["points"] == 4
    assert ai.extract_quantities("one 32 amp MCB")["points"] is None
