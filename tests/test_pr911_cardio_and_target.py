"""Contract tests for PR 911: unified Activity recommendations and sparse cardio cadence."""

from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
CARDS = REPO / "ios" / "RingDiary" / "RingDiary" / "DashboardCards.swift"
CARDIO = REPO / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "CardioStrain.swift"
SCORES_DOC = REPO / "docs" / "SCORES.md"


def test_activity_card_passes_body_signals_and_its_bar_uses_the_days_target():
    src = CARDS.read_text(encoding="utf-8")
    assert "flagged: page.bodySignals || !page.readiness.flagged.isEmpty" in src
    assert "earlyWarning: page.drift != nil" in src  # promise S12
    assert "let target = dailyTarget" in src
    # One goal for the count, the bar and the line: the day's target, not a fixed 10,000 (issue 23).
    assert "PercentBar(value: target.barPercent(steps: steps)" in src
    assert 'Text("of \\(Wording.steps(target.stepGoal)' in src
    assert "steps * 100 / DashboardWording.stepGoal" not in src
    assert "CardioStrainWording.targetOnlyLine(target: target)" in src


def test_cardio_strain_tracks_cadence_and_docs_match():
    src = CARDIO.read_text(encoding="utf-8")
    assert "enum CardioSamplingCadence" in src
    assert "func inferCadence" in src
    assert "elevatedReadingCount" in src
    assert "\u2014" not in src

    doc = SCORES_DOC.read_text(encoding="utf-8")
    assert "body-signals rule fires (D9)" in doc
    assert "The steps bar above the line and its \"of 9,000 steps\" use the same target" in doc
