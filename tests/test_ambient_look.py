"""Plain or Ambient look (cleaner look, part 4): a faint backdrop behind the scores on Today. The rules are
RingDiaryCore's (AmbientLookTests); this file checks the screen: decoration only, never while the page is
covered, one slot for the day's sentence, and the docs."""
from test_folded_cards import APP, CORE, HERE, _body, _code

CARDS = _code(APP / "DashboardCards.swift")
HERO = _body(CARDS, "struct ScoreHero")
BACKDROP = _code(APP / "AmbientBackdrop.swift")


def test_the_backdrop_is_decoration_only():
    for line in [".allowsHitTesting(false)", ".accessibilityHidden(true)", "if contrast != .increased {"]:
        assert line in BACKDROP, line
    for word in ["withAnimation", ".animation(", "TimelineView", "Text("]:
        assert word not in BACKDROP, word
    # Over the card, clipped to it, and only when the Core rule gives a mood.
    assert "AmbientBackdrop(mood: mood, glow: isBest)" in HERO
    assert HERO.index(".dashCard()") < HERO.index("AmbientBackdrop(")
    assert HERO.count("AmbientLook.mood(") == 1


def test_no_tint_or_best_line_while_the_page_is_covered():
    mood = _body(HERO, "private var mood: AmbientLook.Mood?")
    best = _body(HERO, "private var isBest: Bool")
    for body in (mood, best):
        assert "guard !redactionReasons.contains(.placeholder)" in body
    # The tint reads the standing next to the person's usual, never the score.
    assert "usual(for: $0) }?.standing" in mood and "score" not in mood.replace("scores.first", "")
    assert "usualWindowLoaded" in best and "!lead.inProgress" in best


def test_the_day_sentence_keeps_one_slot_and_plain_is_one_choice_away():
    assert HERO.count("if let line = dayLine {") == 1 and "if let line = overnightLine {" not in HERO
    line = _body(HERO, "private var dayLine: String?")
    assert "mood == .evening" in line and "return overnightLine" in line
    ring = _code(APP / "RingScreen.swift")
    assert "Picker(AmbientLook.pickerTitle, selection: $lookRaw)" in ring
    assert "ForEach(AmbientLook.Look.allCases" in ring
    today = _code(APP / "TodayView.swift")
    assert "minuteOfDay: isToday ? DashboardDates.nowMinute(DashboardDates.fixedNow ?? Date()) : nil" in today
    core = _code(CORE / "AmbientLook.swift")
    for word in ["import SQLite", "RingKit", "FileManager", "URLSession", "SwiftUI"]:
        assert word not in core, word


def test_docs():
    for name in ["README.md", "CHANGELOG.md", "docs/IPHONE.md"]:
        text = (HERE / name).read_text()
        assert "Ambient" in text and "Plain" in text, name
