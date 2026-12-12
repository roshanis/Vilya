"""Contract tests for PR 913: Personal wellness experiments."""

from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
EXPERIMENTS = REPO / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "PersonalExperiments.swift"
TRENDS = REPO / "ios" / "RingDiary" / "RingDiary" / "TrendsScreen.swift"


def test_personal_experiments_engine_and_ui_wiring():
    engine = EXPERIMENTS.read_text(encoding="utf-8")
    trends = TRENDS.read_text(encoding="utf-8")

    assert "enum ExperimentFile" in engine
    assert "enum ExperimentEvaluator" in engine
    assert "struct PersonalExperiment" in engine
    assert "Other factors may explain part of this difference." in engine
    assert "\u2014" not in engine

    assert "PersonalExperimentsCard(" in trends
    assert "ExperimentStore.read()" in trends
    assert "ExperimentFile.save(" in trends
    assert "\u2014" not in trends
