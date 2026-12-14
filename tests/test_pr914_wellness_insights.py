"""Contract tests for PR 914: Data coverage calendar, time-of-day step pace, and weekend sleep comparison."""

from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
INSIGHTS = REPO / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "WellnessInsights.swift"
TRENDS = REPO / "ios" / "RingDiary" / "RingDiary" / "TrendsScreen.swift"
CARDS = REPO / "ios" / "RingDiary" / "RingDiary" / "ActivityAndDayCards.swift"
STORE = REPO / "ios" / "RingDiary" / "RingDiary" / "PhoneRingStore.swift"


def test_wellness_insights_engine_and_ui_wiring():
    engine = INSIGHTS.read_text(encoding="utf-8")
    trends = TRENDS.read_text(encoding="utf-8")
    cards = CARDS.read_text(encoding="utf-8")
    store = STORE.read_text(encoding="utf-8")

    assert "enum DataCoverageCalendar" in engine
    assert "enum StepPaceComparison" in engine
    assert "enum WeekendSleepComparison" in engine
    assert "\u2014" not in engine

    assert "WeekendSleepCard(" in trends
    assert "DataCoverageCard(" in trends
    assert "\u2014" not in trends

    assert "page.stepHistory" in cards and "stepsReadAt" in cards
    assert "StepPaceComparison.compute(" in cards and "page.stepHistory = history" in store
