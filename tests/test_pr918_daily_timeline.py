"""Contract tests for PR 918: Interactive daily timeline."""

from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
TIMELINE = REPO / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "DailyTimeline.swift"
APP = REPO / "ios" / "RingDiary" / "RingDiary"
TODAY = APP / "TodayView.swift"


def test_daily_timeline_engine_and_ui_wiring():
    engine = TIMELINE.read_text(encoding="utf-8")
    today = TODAY.read_text(encoding="utf-8")
    card_files = [
        p for p in sorted(APP.glob("*.swift"))
        if "struct DailyTimelineCard" in p.read_text(encoding="utf-8")
    ]
    assert [p.name for p in card_files] == ["TodaySubcards.swift"]
    card = card_files[0].read_text(encoding="utf-8")

    assert "enum DailyTimelineBuilder" in engine
    assert "func reading(at minuteOfDay: Int)" in engine
    assert "\u2014" not in engine

    assert "DailyTimelineCard(" in today
    assert "DragGesture(" in today
    assert "\u2014" not in today
    assert "\u2014" not in card
