"""Regression tests for PR 912: smooth activity balance, overnight Readiness guard, and 0-asleep Sleep guard."""

from datetime import datetime

import scores as S


def test_activity_balance_is_continuous_at_both_edges():
    base = {"resting_hr": None, "hrv_night": None, "temp_night": None, "steps": 10_000}
    # Lower edge (0.60): 5,999 vs 6,000 steps must not drop by 24 points
    low_just_under = S.readiness_score({}, base, sleep=90, prev_steps=5_999)
    low_at_edge = S.readiness_score({}, base, sleep=90, prev_steps=6_000)
    assert low_at_edge["parts"]["activity_balance"] == 100
    assert low_just_under["parts"]["activity_balance"] == 100

    # Upper edge (1.50): 15,001 vs 15,000 steps must not drop by 30 points
    hi_at_edge = S.readiness_score({}, base, sleep=90, prev_steps=15_000)
    hi_just_over = S.readiness_score({}, base, sleep=90, prev_steps=15_001)
    assert hi_at_edge["parts"]["activity_balance"] == 100
    assert hi_just_over["parts"]["activity_balance"] == 100

    # Further outside the band decays smoothly at 60 points per ratio unit past the edge
    low_half = S.readiness_score({}, base, sleep=90, prev_steps=3_000)   # 0.30 -> 0.3 below 0.6 -> 82
    hi_double = S.readiness_score({}, base, sleep=90, prev_steps=20_000) # 2.00 -> 0.5 above 1.5 -> 70
    hi_triple = S.readiness_score({}, base, sleep=90, prev_steps=35_000) # 3.50 -> 2.0 above 1.5 -> clamped 0
    assert low_half["parts"]["activity_balance"] == 82
    assert hi_double["parts"]["activity_balance"] == 70
    assert hi_triple["parts"]["activity_balance"] == 0


def test_readiness_withheld_when_only_activity_balance_is_available():
    base = {"resting_hr": 55.0, "hrv_night": 50.0, "temp_night": 36.2, "steps": 10_000, "nights": 14}
    # No overnight vitals and no sleep record, only yesterday's steps
    r = S.readiness_score(
        {"resting_hr": None, "hrv_night": None, "temp_night": None},
        base,
        sleep=None,
        prev_steps=15_001,
    )
    assert r["score"] is None
    assert r["parts"] == {}

    # Once any overnight contributor is present (e.g., sleep or resting HR), Readiness computes normally
    with_sleep = S.readiness_score(
        {"resting_hr": None, "hrv_night": None, "temp_night": None},
        base,
        sleep=84,
        prev_steps=15_001,
    )
    assert with_sleep["score"] is not None
    assert "sleep" in with_sleep["parts"]
    assert "activity_balance" in with_sleep["parts"]


def test_sleep_score_returns_none_for_unrecognized_or_zero_asleep_stages():
    unknown_only = {
        "start": datetime(2026, 11, 12, 23, 0),
        "end": datetime(2026, 11, 13, 7, 0),
        "stages": [(datetime(2026, 11, 12, 23, 0), "stage_9", 480)],
    }
    assert S.sleep_score(unknown_only) == {"score": None, "parts": {}}

    awake_only = {
        "start": datetime(2026, 11, 12, 23, 0),
        "end": datetime(2026, 11, 13, 7, 0),
        "stages": [(datetime(2026, 11, 12, 23, 0), "awake", 480)],
    }
    assert S.sleep_score(awake_only) == {"score": None, "parts": {}}

    # Mixed unknown + valid sleep stages still scores normally
    mixed = {
        "start": datetime(2026, 11, 12, 23, 0),
        "end": datetime(2026, 11, 13, 7, 0),
        "stages": [
            (datetime(2026, 11, 12, 23, 0), "stage_9", 20),
            (datetime(2026, 11, 12, 23, 20), "light", 280),
            (datetime(2026, 11, 13, 4, 0), "deep", 90),
            (datetime(2026, 11, 13, 5, 30), "rem", 90),
        ],
    }
    assert S.sleep_score(mixed)["score"] is not None
