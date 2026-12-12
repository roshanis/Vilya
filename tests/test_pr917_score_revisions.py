"""Contract tests for PR 917: Score revision history and smart evening/overdue nudges."""

from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
REV = REPO / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "ScoreRevisionHistory.swift"
MODEL = REPO / "ios" / "RingDiary" / "RingDiary" / "DashboardModel.swift"
TODAY = REPO / "ios" / "RingDiary" / "RingDiary" / "TodayView.swift"
PRIVACY = REPO / "docs" / "PRIVACY.md"


def test_score_revision_history_and_nudges_wiring():
    rev = REV.read_text(encoding="utf-8")
    model = MODEL.read_text(encoding="utf-8")
    today = TODAY.read_text(encoding="utf-8")
    privacy = PRIVACY.read_text(encoding="utf-8")

    assert "enum ScoreRevisionFile" in rev
    assert "enum SmartNudgePolicy" in rev
    assert "\u2014" not in rev

    assert "ScoreRevisionFile.save(" in model
    assert "ScoreRevisionNoticeCard(" in today
    assert "SmartNudgePolicy.evaluate(" in today
    assert "score-revisions.json" in privacy
