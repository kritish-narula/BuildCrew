"""Most suites post jobs without recording a voice note; the rule itself is tested in test_voice_required.py."""
import os

os.environ.setdefault("REQUIRE_VOICE_NOTE", "false")
