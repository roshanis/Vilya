# SPDX-License-Identifier: MIT
"""Checks promise P2 (Privacy mode hides readings everywhere: VoiceOver labels, charts,
bars, rings, colours, animations, sheets, context menus, and Trends week-seen state)."""
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
APP = HERE / "ios" / "RingDiary" / "RingDiary"


def _read(name: str) -> str:
    return (APP / name).read_text(encoding="utf-8")


def test_design_system_masks_charts_bars_and_rings_when_redacted():
    ds = _read("DesignSystem.swift")
    assert "struct PrivacyChartCover: ViewModifier" in ds
    assert "func privacyCoveredChart(" in ds
    assert ds.count("redactionReasons.contains(.placeholder)") >= 3  # PercentBar, PrivacyChartCover, ScoreRing


def test_score_hero_hides_voiceover_sheets_and_context_menu():
    cards = _read("DashboardCards.swift")
    assert 'guard !isHidden else { return "\\(heading). Scores hidden." }' in cards
    assert '.accessibilityLabel("Morning note hidden")' in cards
    assert "guard !isHidden, let e = Explainer(score: s.title) else { return }" in cards
    assert "explainer = nil" in cards
    assert cards.count(".privacyCoveredChart(") >= 8


def test_vitals_and_week_review_hide_voiceover_when_redacted():
    cards = _read("DashboardCards.swift")
    assert 'isHidden ? "\\(k.label), hidden" : vital.spoken' in cards
    assert 'isHidden ? "Hidden"' in cards
    week = _read("WeekReviewCard.swift")
    assert 'isHidden ? "\\(row.title), hidden" : row.spoken' in week


def test_today_and_trends_guard_sheets_charts_and_shown_week():
    today = _read("TodayView.swift")
    assert "if hidden { shownRevision = nil }" in today
    assert "guard !privacyMode else { return }" in today
    assert today.count(".privacyCoveredChart(") >= 2
    trends = _read("TrendsScreen.swift")
    assert "guard !privacyMode, let week = dash.week" in trends
    assert "isHidden ? Surface.track : dotColor(cell.state)" in trends
    assert '\\(cell.metric.fullLabel), \\(cell.weekdayShort), hidden' in trends
    assert "if hidden { selectedCell = nil }" in trends
