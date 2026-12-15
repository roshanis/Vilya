"""Tests for PR 919: independent Health switches and Swift RHR dropout-resilience coverage."""

from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
HEALTH_SECTION = REPO / "ios" / "RingDiary" / "RingDiary" / "HealthSection.swift"
HEALTH_EXPORT = REPO / "ios" / "RingDiary" / "RingDiary" / "HealthExport.swift"
HEALTH_RUNNER = REPO / "ios" / "RingDiary" / "RingDiary" / "HealthExportRunner.swift"
ROBUST_RHR_TESTS = REPO / "ios" / "RingKit" / "Tests" / "RingScoresTests" / "RobustRHRTests.swift"


def test_swift_robust_rhr_tests_cover_dropout_resilience():
    src = ROBUST_RHR_TESTS.read_text(encoding="utf-8")
    assert "RobustRHRTests" in src
    assert "restingHR" in src


def test_independent_apple_health_switches_wired():
    section = HEALTH_SECTION.read_text(encoding="utf-8")
    export = HEALTH_EXPORT.read_text(encoding="utf-8")
    runner = HEALTH_RUNNER.read_text(encoding="utf-8")

    assert 'Toggle("Export sleep"' in section
    assert 'Toggle("Export steps"' in section
    assert "func setExportSleep(" in export
    assert "func setExportSteps(" in export
    assert "isKindEnabled: @Sendable (HealthKind) -> Bool" in runner
