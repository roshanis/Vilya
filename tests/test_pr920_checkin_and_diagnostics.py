"""Contract tests for PR 920: 5-second morning check-in and sanitized diagnostics."""

from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
CHECKIN = REPO / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "MorningCheckIn.swift"
TODAY = REPO / "ios" / "RingDiary" / "RingDiary" / "TodayView.swift"
RING = REPO / "ios" / "RingDiary" / "RingDiary" / "RingScreen.swift"
PRIVACY = REPO / "docs" / "PRIVACY.md"


def test_morning_checkin_and_diagnostics_wiring():
    core = CHECKIN.read_text(encoding="utf-8")
    today = TODAY.read_text(encoding="utf-8")
    ring = RING.read_text(encoding="utf-8")
    privacy = PRIVACY.read_text(encoding="utf-8")

    assert "enum MorningCheckInFile" in core
    assert "struct CheckInAgreement" in core
    assert "enum SupportSanitizer" in core
    assert "\u2014" not in core

    assert "MorningCheckInCard(" in today
    assert "PrivacyStatusSummary.statement(" in ring
    assert "SupportSnapshot(" in ring
    assert "morning-checkins.json" in privacy
