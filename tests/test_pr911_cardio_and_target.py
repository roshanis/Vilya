"""Contract tests for PR 911: unified Activity recommendations and sparse cardio cadence."""

from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
CARDS = REPO / "ios" / "RingDiary" / "RingDiary" / "DashboardCards.swift"
CARDIO = REPO / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "CardioStrain.swift"
SCORES_DOC = REPO / "docs" / "SCORES.md"


def test_activity_card_passes_body_signals_and_unifies_step_bar():
    src = CARDS.read_text(encoding="utf-8")
    assert "flagged: page.bodySignals || !page.readiness.flagged.isEmpty" in src
    assert "let target = dailyTarget" in src
    assert "let goalSteps = max(1, target.stepGoal)" in src
    assert "PercentBar(value: min(steps * 100 / goalSteps, 100)" in src
    assert "CardioStrainWording.targetOnlyLine(target: target)" in src


def test_cardio_strain_tracks_cadence_and_docs_match():
    src = CARDIO.read_text(encoding="utf-8")
    assert "enum CardioSamplingCadence" in src
    assert "func inferCadence" in src
    assert "elevatedReadingCount" in src
    assert "\u2014" not in src

    doc = SCORES_DOC.read_text(encoding="utf-8")
    assert "body-signals rule fires (D9)" in doc
    assert "targets this same daily step goal" in doc
