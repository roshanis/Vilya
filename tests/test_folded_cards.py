"""Folded cards on Today (cleaner look, part 2b): every card under the scores is one line until tapped, and
none is dropped. The rules are RingDiaryCore's (CardFoldingTests); this file checks the screen."""
import re
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
APP = HERE / "ios" / "RingDiary" / "RingDiary"
CORE = HERE / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore"


def _code(path):
    return "\n".join(line.split("//", 1)[0] for line in path.read_text().splitlines())


def _body(code, head):
    at = code.index(head)
    start = code.index("{", at + len(head) - 1)
    depth = 0
    for i in range(start, len(code)):
        depth += {"{": 1, "}": -1}.get(code[i], 0)
        if depth == 0:
            return code[start:i + 1]
    raise AssertionError(head)


CARDS = _body(_code(APP / "TodayView.swift"), "func dayCards(")
KEYS = ["Readiness", "Sleep", "Activity", "night", "vitals", "activity", "day", "timeline", "tags"]


def test_all_nine_cards_are_wrapped_and_keep_the_place_today_scrolls_to():
    assert re.findall(r'FoldCard\(key: "(\w+)"', CARDS) == KEYS
    core = _code(CORE / "CardFolding.swift")
    assert re.findall(r'\("(\w+)", "[^"]+"\)', core) == KEYS
    for key in KEYS:
        assert f'.id("{key}")' in CARDS, key
    for card in ['ScoreDetailCard(title: "Readiness"', 'ScoreDetailCard(title: "Sleep"',
                 'ScoreDetailCard(title: "Activity"', "LastNightCard(", "VitalsCard(", "ActivityCard(",
                 "ThroughTheDayCard(", "DailyTimelineCard(", "DailyTagsCard("]:
        assert CARDS.count(card) == 1, card
    # What is above the fold line never folds: the scores, the check-in, nudges and the early-warning card.
    top = CARDS[:CARDS.index("FoldCard(")]
    for card in ["ScoreHero(", "MorningCheckInCard(", "SmartNudgeRow(", "BodyDriftCard(", "ScoreRevisionNoticeCard("]:
        assert card in top, card


def test_a_folded_card_opens_in_place_and_folding_can_be_turned_off():
    fold = _code(APP / "FoldCard.swift")
    assert "if alwaysOpen || !folding {\n            content()" in fold
    assert "@AppStorage(CardFolding.enabledKey) private var folding = true" in fold
    assert "CardFolding.toggled(key, stored: stored)" in fold and "CardFolding.isOpen(key, stored: stored)" in fold
    assert ".accessibilityLabel(CardFolding.spoken(key: key, summary: spokenSummary))" in fold
    assert "reduceMotion" in fold
    ring = _code(APP / "RingScreen.swift")
    assert 'Toggle("Fold cards on Today", isOn: $foldCards)' in ring
    assert "@AppStorage(CardFolding.enabledKey) private var foldCards = true" in ring
    # Sample mode shows every card, so the other screenshots are unchanged; one screen shows the folds.
    assert 'let open = ring.isDemo && model.demoScreen != "folded"' in CARDS
    assert 'shot "11-folded-cards-$look" folded' in (HERE / "tools" / "ios_screenshots.sh").read_text()


def test_only_card_names_are_remembered_and_the_docs_say_so():
    core = _code(CORE / "CardFolding.swift")
    for word in ["import SQLite", "RingKit", "FileManager", "URLSession"]:
        assert word not in core, word
    for name in ["README.md", "CHANGELOG.md", "docs/IPHONE.md"]:
        assert "fold" in (HERE / name).read_text().lower(), name
    assert "Fold cards on Today" in (HERE / "docs" / "IPHONE.md").read_text()


def test_privacy_mode_keeps_the_folded_value_from_voiceover_and_large_text_stacks_it():
    fold = _code(APP / "FoldCard.swift")
    assert "redactionReasons.contains(.placeholder) ? nil : summary" in fold
    assert ".accessibilityLabel(CardFolding.spoken(key: key, summary: spokenSummary))" in fold
    assert "summary: summary))" not in fold
    assert "typeSize.isAccessibilitySize" in fold


def test_whole_folded_card_and_show_less_are_at_least_44pt_touch_targets():
    fold = _code(APP / "FoldCard.swift")
    assert "minHeight: 44" in fold and "minHeight: 32" not in fold
    # .dashCard() sits inside the Button label so tapping the padded card area toggles the fold.
    assert fold.index(".dashCard()") < fold.index(".buttonStyle(.plain)\n            .sensoryFeedback")
    assert ".sensoryFeedback(.impact(" in fold


def test_trends_shows_loading_cards_while_reading_existing_phone_data():
    trends = _code(APP / "TrendsScreen.swift")
    assert 'LoadingCards(text: dash.busy ? "Your ring is syncing…" : "Reading your ring data…")' in trends
    assert "else if dash.failed {" in trends
