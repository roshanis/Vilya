"""Four moments on Today: what comes first follows the time of day. The rules (which moment, the order, the
wording) are RingDiaryCore's TodayMoment, run by TodayMomentTests and PromiseDisplayTests; this file checks
that the screen uses them, that the switch and the screenshots exist, and the docs."""
import re

from test_folded_cards import APP, CORE, HERE, _body, _code

TODAY = _code(APP / "TodayView.swift")
CARDS = _body(TODAY, "func dayCards(")
MOMENT = _code(CORE / "TodayMoment.swift")


def _slots():
    enum = _body(MOMENT, "public enum Slot")
    return re.findall(r"\b(\w+)(?: = \"\w+\")?(?=[,\n])", enum.split("{", 1)[1].replace("case ", ""))


def test_every_slot_is_drawn_once_and_the_order_comes_from_core():
    assert "ForEach(TodayMoment.order(moment), id: \\.self) { slot in" in CARDS
    cases = re.findall(r"case \.(\w+):", CARDS)
    assert sorted(cases) == sorted(set(cases))
    assert set(cases) == {s for s in _slots() if s}


def test_the_moment_is_never_used_for_a_past_or_covered_day_and_the_switch_turns_it_off():
    pick = _body(TODAY, "func todayMoment(")
    assert "guard isToday, live, !waiting else { return nil }" in pick
    assert "sameOrderAllDay: sameOrderAllDay" in pick
    assert "@AppStorage(TodayMoment.sameOrderKey) private var sameOrderAllDay = false" in TODAY
    ring = _code(APP / "RingScreen.swift")
    assert "Toggle(TodayMoment.switchTitle, isOn: $sameOrderAllDay)" in ring
    assert "@AppStorage(TodayMoment.sameOrderKey) private var sameOrderAllDay = false" in ring
    assert "TodayMoment.switchNote" in ring


def test_the_moment_cards_read_no_store_and_write_nothing():
    cards = _code(APP / "MomentCards.swift")
    for word in ["UserDefaults", "AppStorage", "FileManager", "PhoneRingStore", "sqlite", "URLSession", ".write("]:
        assert word not in cards, word
    for word in ["import SQLite", "RingKit", "FileManager", "URLSession", "SwiftUI"]:
        assert word not in MOMENT, word


def test_the_night_page_shows_no_scores():
    night = _body(_code(APP / "MomentCards.swift"), "struct NightPageCard")
    for word in ["score", "Score", "Chart", "readiness", "sleep", "steps"]:
        assert word not in night, word


def test_screenshots_and_docs():
    shots = (HERE / "tools" / "ios_screenshots.sh").read_text()
    for name in ["morning=8:15", "day=14:10", "evening=20:30", "night=23:40", 'shot "15-moment-${pair%%=*}-$look"']:
        assert name in shots, name
    model = _code(APP / "SummaryModel.swift")
    for line in ['case "moment-day": (14, 10)', 'case "moment-evening": (20, 30)', 'case "moment-night": (23, 40)']:
        assert line in model, line
    for name in ["README.md", "CHANGELOG.md", "docs/IPHONE.md", "docs/SCORES.md"]:
        text = (HERE / name).read_text()
        assert "Same order all day" in text, name
    assert "## Four moments on Today" in (HERE / "docs" / "SCORES.md").read_text()
