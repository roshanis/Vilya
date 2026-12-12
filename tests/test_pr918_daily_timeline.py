"""Contract tests for PR 918: Interactive daily timeline."""

from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
TIMELINE = REPO / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "DailyTimeline.swift"
TODAY = REPO / "ios" / "RingDiary" / "RingDiary" / "TodayView.swift"


def test_daily_timeline_engine_and_ui_wiring():
    engine = TIMELINE.read_text(encoding="utf-8")
    today = TODAY.read_text(encoding="utf-8")

    assert "enum DailyTimelineBuilder" in engine
    assert "func reading(at minuteOfDay: Int)" in engine
    assert "\u2014" not in engine

    assert "DailyTimelineCard(" in today
    assert "DragGesture(" in today
    assert "\u2014" not in today
