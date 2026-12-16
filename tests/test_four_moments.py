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
    for name in ["morning=8:15", "day=14:10", "evening=20:30", "night=3:00", 'shot "15-moment-${pair%%=*}-$1"',
                 'moment_shots "$look"', "--sync 14:02", "--sync 20:18 --night-end 07:42"]:
        assert name in shots, name
    # The afternoon and evening pictures have their own sample sync, the same in the app and the data.
    sync = _code(APP / "RingSyncModel.swift")
    assert 'screen == "moment-day" ? (14, 2) : screen == "moment-evening" ? (20, 18) : (7, 42)' in sync
    # The evening picture's 06:30 wake-up is set for that launch only: nothing is written to the settings.
    demo = _body(sync, "private func loadDemo(")
    assert 'if screen == "moment-evening" { wakeMinute = 6 * 60 + 30 }' in demo
    assert "defaults.set" not in demo
    model = _code(APP / "SummaryModel.swift")
    for line in ['case "moment-day": (14, 10)', 'case "moment-evening": (20, 30)', 'case "moment-night": (3, 0)']:
        assert line in model, line
    for name in ["README.md", "CHANGELOG.md", "docs/IPHONE.md", "docs/SCORES.md"]:
        text = (HERE / name).read_text()
        assert "Same order all day" in text, name
    assert "## Four moments on Today" in (HERE / "docs" / "SCORES.md").read_text()


def test_V3_grey_text_keeps_its_contrast_over_the_moment_tint_in_both_modes():
    from test_ambient_look import _over
    from test_app_colours import contrast
    wash = _body(_code(APP / "MomentCards.swift"), "struct MomentWash")
    pattern = (r"case \.(\w+): return Color\(light: 0x(\w{6}), dark: 0x(\w{6}), "
               r"lightAlpha: ([\d.]+), darkAlpha: ([\d.]+)\)")
    tints = re.findall(pattern, _body(wash, "static func tint("))
    assert [t[0] for t in tints] == ["morning", "day", "evening"]
    # The stronger band at the top: the same colours, stronger than the tint, and back to the tint within
    # the first 18% of the wash's 620 points (about 112), which is above the grey date line under the title.
    crowns = re.findall(pattern, _body(wash, "static func crown("))
    assert [(c[0], c[1], c[2]) for c in crowns] == [(t[0], t[1], t[2]) for t in tints]
    for crown, tint in zip(crowns, tints):
        assert float(crown[3]) >= 0.25 and float(crown[3]) > float(tint[3]) and float(crown[4]) > float(tint[4])
    assert "static let crownEnd = 0.18" in wash and ".frame(height: 620)" in wash
    assert (".init(color: Self.crown(moment), location: 0),\n"
            "                                   .init(color: tint, location: Self.crownEnd),") in wash
    assert "case .night: return NightPageCard.ground" in wash
    palette = (HERE / "ios" / "RingDiary" / "Shared" / "Palette.swift").read_text()
    page = re.search(r"static let page = Color\(light: 0x(\w{6}), dark: 0x(\w{6})\)", palette).groups()
    grey = re.search(r"static let secondary = Color\(light: 0x(\w{6}), dark: 0x(\w{6})\)", palette).groups()
    for name, light, dark, la, da in tints:
        for mode, (tint, alpha) in enumerate(((light, float(la)), (dark, float(da)))):
            ratio = contrast(grey[mode], _over(tint, alpha, page[mode]))
            assert ratio >= 4.5, (name, mode, round(ratio, 2))
    # Decoration only, left out with Increase Contrast, and only in the Ambient look on an uncovered page.
    for line in [".allowsHitTesting(false)", ".accessibilityHidden(true)", "if contrast != .increased"]:
        assert line in wash, line
    shown = _body(TODAY, "func shownMoment(")
    assert "AmbientLook.look(stored: lookRaw) == .ambient && !privacyMode && moment != .night" in shown
    assert "tinted: ambient ? moment : nil" in shown
    assert "} else if let tinted = shown.tinted {\n                        MomentWash(moment: tinted)" in TODAY
    assert ".environment(\\.colorScheme, shown.nightPage ? .dark : colorScheme)" in TODAY
    # The bar is clear at the top only while a colour or the night page is behind it.
    assert ".dashPage(barAlwaysShown: shown.tinted == nil && !shown.nightPage)" in TODAY
    assert "momentTitle: shown.title" in TODAY and "if !shown.nightPage {" in TODAY
