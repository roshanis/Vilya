"""Contract tests for 90-day and 1-year Trends (7d / 30d / 90d / 1y)."""
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "ios" / "RingDiary" / "RingDiary"
CORE = ROOT / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore"


def test_trends_screen_wiring_privacy_cover_and_no_dishonest_fallback():
    trends = (APP / "TrendsScreen.swift").read_text(encoding="utf-8")
    dash = (APP / "DashboardModel.swift").read_text(encoding="utf-8")
    store = (APP / "PhoneRingStore.swift").read_text(encoding="utf-8")
    cards = (APP / "DashboardCards.swift").read_text(encoding="utf-8")
    core = (CORE / "TrendsRange.swift").read_text(encoding="utf-8")

    # Segmented range picker offers 7d / 30d / 90d / 1y.
    for label, tag in (("7d", 7), ("30d", 30), ("90d", 90), ("1y", 365)):
        assert f'Text("{label}").tag({tag})' in trends

    # Promise P2 (#109): Privacy mode cover wraps both Last week and content(index).
    assert trends.count(".privacyCover(privacyMode)") == 2
    assert "content(index)\n                                .privacyCover(privacyMode)" in trends

    # Never fall back to showing 30-day index.trends under a 90d/1y selection.
    assert "dash.extendedTrends[range] ?? index.trends" not in trends
    assert "dash.trendsStore.shownDays(for: range, defaultTrends: index.trends)" in trends

    # Equatable TrendsLoadKey covers range, phoneDataVersion, today, reloadToken, active, and isSyncing.
    for field in (
        "range: range",
        "version: ring.phoneDataVersion",
        "today: dash.index?.today",
        "reloadToken: dash.reloadToken",
        "active: scenePhase == .active",
        "isSyncing: ring.isSyncing",
    ):
        assert field in trends
    assert ".task(id: trendsLoadKey)" in trends

    # DashboardModel.reload synchronously cancels trendsTask and calls trendsStore.beginReload() before dashboardIndex.
    reload_body = dash[dash.index("func reload(store: PhoneRingStore?)"):dash.index("func loadWeek(")]
    assert (
        reload_body.index("trendsTask?.cancel()")
        < reload_body.index("trendsStore.beginReload()")
        < reload_body.index("store.dashboardIndex(")
    )

    # PhoneRingStore caches extended trends per (today, generation, count) and clears cache on dataChanged.
    changed_body = store[store.index("private func dataChanged()"):store.index("func dashboardIndex(")]
    assert "trendsCache = [:]" in changed_body
    assert "func extendedTrends(now: Date, count: Int) throws -> [TrendDay]" in store

    # Multi-year 1y charts key categorical X domains on unique ISO dates rather than short month-day labels.
    assert r".chartXScale(domain: days.map(\.label))" not in cards
    assert cards.count(r".chartXScale(domain: days.map(\.iso))") == 3
    assert "public struct TrendsRangeStore" in core


def test_docs_and_changelog_describe_extended_trends():
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    iphone = (ROOT / "docs" / "IPHONE.md").read_text(encoding="utf-8")
    design = (ROOT / "docs" / "APP-DESIGN.md").read_text(encoding="utf-8")
    changelog = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")

    assert "Trends (7d / 30d / 90d / 1y)" in readme
    assert "The last 7, 30 or 90 days or 1 year with data" in iphone
    assert "7d / 30d / 90d / 1y segmented `Picker`" in design

    unreleased = changelog[changelog.index("## Unreleased"):changelog.index("## 0.3.0 - 2026-12-15")]
    assert "7d / 30d / 90d / 1y" in unreleased
