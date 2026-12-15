# SPDX-License-Identifier: MIT
"""Contract checks for PR 122: two-week Sleep balance & body-clock engine,
SleepDebtDetailSheet P2 privacy cover, unified bedtime, P4 defaults, and docs/SLEEP.md."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "ios" / "RingDiary" / "RingDiary"
SLEEP_DOC = ROOT / "docs" / "SLEEP.md"
MODEL = ROOT / "ios" / "RingKit" / "Sources" / "RingScores" / "SleepDebtModel.swift"
WORDING = ROOT / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "SleepDebtWording.swift"
SHEET = APP / "SleepDebtDetailSheet.swift"


def test_sleep_doc_exists_covers_all_sleep_calculations_and_is_linked():
    assert SLEEP_DOC.exists(), "docs/SLEEP.md must exist"
    text = SLEEP_DOC.read_text(encoding="utf-8")
    assert "\u2014" not in text, "docs/SLEEP.md must not contain em-dashes"
    assert "`120` to `300 m` = Moderate shortfall, `> 300 m` = Larger shortfall" in text
    for required_heading in (
        "## 1. Inputs and ring sensor limits",
        "## 2. Sleep score (version 2)",
        "## 3. Overnight heart rate nadir sentence",
        "## 4. Seven-night Sleep debt, regularity, and Tonight's bedtime",
        "## 5. Two-week Sleep balance and chronobiology",
        "### 5.1 Fourteen-night recency-weighted ledger and half-credit payback",
        "### 5.2 Drift-resistant 12-week personal sleep need and manual target",
        "### 5.3 Personal week comparison and 90-day recovery pattern",
        "### 5.4 Body-clock rhythm, social jetlag, and unified Tonight's bedtime",
        "### 5.5 Check-ins vs. overnight readings",
        "### 5.6 Privacy mode and calm display controls",
        "## 6. Other sleep summaries in Raavu",
        "## 7. Sleep balance checks and invariants",
    ):
        assert required_heading in text, f"missing heading: {required_heading}"

    # Verify links from README, SCORES.md, and IPHONE.md
    assert "[docs/SLEEP.md](docs/SLEEP.md)" in (ROOT / "README.md").read_text(encoding="utf-8")
    assert "[SLEEP.md](SLEEP.md)" in (ROOT / "docs" / "SCORES.md").read_text(encoding="utf-8")
    assert "[docs/SLEEP.md](SLEEP.md)" in (ROOT / "docs" / "IPHONE.md").read_text(encoding="utf-8")


def test_sleep_debt_sheet_enforces_p2_privacy_unified_bedtime_and_p4_defaults():
    sheet = SHEET.read_text(encoding="utf-8")
    assert "\u2014" not in sheet, "SleepDebtDetailSheet.swift must not contain em-dashes"
    # No alarm or raw colours
    assert "Color.red" not in sheet
    assert "Status.low" not in sheet
    assert not re.search(r"0x[0-9A-Fa-f]{6}", sheet), "use DesignSystem tokens, not raw hex literals"
    # Never access .text property (enforced by tests/test_ios_project.py)
    assert ".text" not in sheet
    # P2: sheet covers all content in Privacy mode and skips reading check-ins
    assert "@AppStorage(DisplayPreferences.privacyModeKey) private var privacyMode = false" in sheet
    assert ".privacyCover(privacyMode)" in sheet
    assert "guard !privacyMode, readsCheckIns, let log = MorningCheckInStore.read().shownLog" in sheet
    # P4: optional preferences default to automatic / off
    assert "@AppStorage(SleepDebtPreferences.customNeedKey) private var customNeedMinutes: Int = 0" in sheet
    assert "@AppStorage(SleepDebtPreferences.wordsOnlyKey) private var wordsOnly: Bool = false" in sheet
    # Sequenced picker state, typed error notice, and retry on isSyncing true -> false
    assert "SleepNeedPickerState" in sheet
    assert ".onChange(of: isSyncing)" in sheet
    assert "retryTargetOnSyncChange" in sheet
    assert "SleepDebtWording.updateFailedLine" in sheet
    # Unified Tonight's bedtime from LastNightCard (no second sleep-gate UI)
    assert "if isToday, let bedtime = tonightBedtime" in sheet
    assert "profile.sleepGate" not in sheet
    # Uses calm Sleep ink/mark tokens and honesty footer
    assert "Metric.sleepInk" in sheet
    assert "Metric.sleep" in sheet
    assert "SleepDebtWording.honestyFooter" in sheet


def test_sleep_debt_wiring_is_additive_privacy_guarded_and_outside_scores():
    assert "var sleepDebt: SleepDebtProfile? = nil" in (APP / "DashboardData.swift").read_text(encoding="utf-8")
    store_src = (APP / "PhoneRingStore.swift").read_text(encoding="utf-8")
    assert "store.sleepDebtProfile(for: day, customNeedMinutes:" in store_src
    assert "func sleepDebtProfile(for iso: String, customNeedMinutes: Int?)" in store_src
    # Preference is persisted before pageCache is cleared
    fn_body = store_src[store_src.index("func sleepDebtProfile(for iso: String, customNeedMinutes: Int?)"):]
    assert fn_body.index("UserDefaults.standard.set(") < fn_body.index("pageCache = [:]")

    dash_model = (APP / "DashboardModel.swift").read_text(encoding="utf-8")
    assert "enum SleepDebtUpdateResult: Equatable, Sendable" in dash_model
    assert "func updateSleepDebt(for iso: String, customNeedMinutes: Int?, store: PhoneRingStore?) async -> SleepDebtUpdateResult" in dash_model

    cards = (APP / "DashboardCards.swift").read_text(encoding="utf-8")
    assert "if !privacyMode, !redactionReasons.contains(.placeholder), let profile = page.sleepDebt" in cards
    assert "SleepDebtDetailSheet(" in cards
    assert "tonightBedtime: isToday ? tonightBedtime : nil" in cards
    assert "SleepDebtWording.trailingSummary(" in cards

    today = (APP / "TodayView.swift").read_text(encoding="utf-8")
    assert "isSyncing: ring.isSyncing" in today
    assert "readsCheckIns: !ring.isDemo" in today
    assert "dash.updateSleepDebt(for: page.iso, customNeedMinutes: custom, store: ring.dashboardStore)" in today

    # SleepDebtModel and SleepDebtWording have no em-dashes
    assert "\u2014" not in MODEL.read_text(encoding="utf-8")
    assert "\u2014" not in WORDING.read_text(encoding="utf-8")
    # Scores.swift must never reference SleepDebtModel
    scores_swift = (ROOT / "ios" / "RingKit" / "Sources" / "RingScores" / "Scores.swift").read_text(encoding="utf-8")
    assert "SleepDebtModel" not in scores_swift
    assert "SleepDebtProfile" not in scores_swift
