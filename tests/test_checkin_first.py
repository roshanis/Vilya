"""Check in before the score (cleaner look, part 3): with the switch on, today's page asks first and covers
its numbers until an answer or a skip. The rule is RingDiaryCore's (CheckInFirstTests); this file checks the
screen: nothing is dropped, the switch is off unless turned on, and the docs say what it does."""
from pathlib import Path

from test_folded_cards import APP, CORE, HERE, _body, _code

TODAY = _code(APP / "TodayView.swift")
CARDS = _body(TODAY, "func dayCards(")


def test_off_unless_turned_on_and_the_rule_is_the_core_one():
    assert "@AppStorage(CheckInFirst.enabledKey) private var checkInFirst = false" in TODAY
    ring = _code(APP / "RingScreen.swift")
    assert "@AppStorage(CheckInFirst.enabledKey) private var checkInFirst = false" in ring
    assert "Toggle(CheckInFirst.switchTitle, isOn: $checkInFirst)" in ring
    assert CARDS.count("CheckInFirst.waits(") == 1
    core = _code(CORE / "CheckInFirst.swift")
    for word in ["import SQLite", "RingKit", "FileManager", "URLSession"]:
        assert word not in core, word


def test_the_check_in_comes_first_and_everything_else_is_covered_not_removed():
    first = CARDS.index("if isToday, waiting {")
    hero = CARDS.index("ScoreHero(")
    assert first < CARDS.index("Group {") < hero
    # One card while waiting, one when not: never both, never neither.
    assert CARDS.count("MorningCheckInCard(") == 2 and "if isToday, !waiting {" in CARDS
    tail = CARDS[CARDS.index('.id("tags")'):]
    for line in [".redacted(reason: waiting ? .placeholder : [])", ".allowsHitTesting(!waiting)",
                 ".accessibilityHidden(waiting)"]:
        assert line in tail, line
    # Every card of the page is still built inside the covered group.
    group = CARDS[CARDS.index("Group {"):]
    for card in ["ScoreHero(", "BodyDriftCard(", "LastNightCard(", "VitalsCard(", "ActivityCard(",
                 "ThroughTheDayCard(", "DailyTimelineCard(", "DailyTagsCard("]:
        assert card in group, card


def test_skip_is_always_offered_while_waiting_and_counts_for_the_day():
    card = _body(TODAY, "struct MorningCheckInCard")
    waiting = card[card.index("if waiting {"):]
    assert "Button(CheckInFirst.skip) { onSkip() }" in waiting
    assert "onSkip: { checkInSkippedDay = page.iso }" in CARDS
    # Today learns the answer after each read and each pick, and an unreadable file reports as such.
    assert card.count("report()") >= 4
    assert "return onAnswer(.unreadable)" in card


def test_docs_and_the_screenshot():
    for name in ["README.md", "CHANGELOG.md", "docs/IPHONE.md", "docs/SCORES.md"]:
        assert "Check in before the score" in (HERE / name).read_text(), name
    assert 'shot "11b-checkin-first-$look" checkin-first' in (HERE / "tools" / "ios_screenshots.sh").read_text()
