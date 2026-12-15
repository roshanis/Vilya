# SPDX-License-Identifier: MIT
"""Contract checks for PR 937: two-week Sleep balance & chronobiology engine,
SleepDebtDetailSheet UI/P4 defaults, and docs/SLEEP.md completeness."""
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
    for required_heading in (
        "## 1. Inputs and ring sensor limits",
        "## 2. Sleep score (version 2)",
        "## 3. Overnight heart rate nadir sentence",
        "## 4. Seven-night Sleep debt, regularity, and Tonight's bedtime",
        "## 5. Two-week Sleep balance and chronobiology",
        "### 5.1 Fourteen-night recency-weighted ledger and half-credit payback",
        "### 5.2 Drift-resistant 12-week personal sleep need and manual target",
        "### 5.3 Personal week comparison and 90-day recovery pattern",
        "### 5.4 Circadian phase, social jetlag, and Tonight's Sleep Gate",
        "### 5.5 Check-ins vs. overnight readings (Adaptation blindness)",
        "## 6. Other sleep summaries in Vilya",
        "## 7. Sleep balance promises (verified by tests)",
    ):
        assert required_heading in text, f"missing heading: {required_heading}"

    # Verify links from README, SCORES.md, and IPHONE.md
    assert "[docs/SLEEP.md](docs/SLEEP.md)" in (ROOT / "README.md").read_text(encoding="utf-8")
    assert "[SLEEP.md](SLEEP.md)" in (ROOT / "docs" / "SCORES.md").read_text(encoding="utf-8")
    assert "[docs/SLEEP.md](SLEEP.md)" in (ROOT / "docs" / "IPHONE.md").read_text(encoding="utf-8")


def test_sleep_debt_sheet_uses_calm_palette_p4_defaults_and_no_text_access():
    sheet = SHEET.read_text(encoding="utf-8")
    assert "\u2014" not in sheet, "SleepDebtDetailSheet.swift must not contain em-dashes"
    # No alarm or raw colours
    assert "Color.red" not in sheet
    assert "Status.low" not in sheet
    assert not re.search(r"0x[0-9A-Fa-f]{6}", sheet), "use DesignSystem tokens, not raw hex literals"
    # Never access .text property (enforced by tests/test_ios_project.py)
    assert ".text" not in sheet
    # P4: optional preferences default to automatic / off
    assert "@AppStorage(SleepDebtPreferences.customNeedKey) private var customNeedMinutes: Int = 0" in sheet
    assert "@AppStorage(SleepDebtPreferences.wordsOnlyKey) private var wordsOnly: Bool = false" in sheet
    # Keeps picker and persisted preference synchronized on sync busy
    assert "SleepNeedPickerState" in sheet
    assert "if isToday, let gate = profile.sleepGate" in sheet
    # Respects readsCheckIns gate before reading local check-ins
    assert "guard readsCheckIns, let log = MorningCheckInStore.read().shownLog" in sheet
    # Uses calm Sleep ink/mark tokens and honesty footer
    assert "Metric.sleepInk" in sheet
    assert "Metric.sleep" in sheet
    assert "SleepDebtWording.honestyFooter" in sheet


def test_sleep_debt_wiring_is_additive_and_outside_scores():
    assert "var sleepDebt: SleepDebtProfile? = nil" in (APP / "DashboardData.swift").read_text(encoding="utf-8")
    store_src = (APP / "PhoneRingStore.swift").read_text(encoding="utf-8")
    assert "store.sleepDebtProfile(for: day, customNeedMinutes:" in store_src
    assert "func sleepDebtProfile(for iso: String, customNeedMinutes: Int?)" in store_src

    dash_model = (APP / "DashboardModel.swift").read_text(encoding="utf-8")
    assert "func updateSleepDebt(for iso: String, customNeedMinutes: Int?, store: PhoneRingStore?)" in dash_model

    cards = (APP / "DashboardCards.swift").read_text(encoding="utf-8")
    assert "SleepDebtDetailSheet(" in cards
    assert "SleepDebtWording.buttonTitle" in cards

    today = (APP / "TodayView.swift").read_text(encoding="utf-8")
    assert "readsCheckIns: !ring.isDemo" in today
    assert "dash.updateSleepDebt(for: page.iso, customNeedMinutes: custom, store: ring.dashboardStore)" in today

    # SleepDebtModel and SleepDebtWording have no em-dashes
    assert "\u2014" not in MODEL.read_text(encoding="utf-8")
    assert "\u2014" not in WORDING.read_text(encoding="utf-8")
    # Scores.swift must never reference SleepDebtModel
    scores_swift = (ROOT / "ios" / "RingKit" / "Sources" / "RingScores" / "Scores.swift").read_text(encoding="utf-8")
    assert "SleepDebtModel" not in scores_swift
    assert "SleepDebtProfile" not in scores_swift
