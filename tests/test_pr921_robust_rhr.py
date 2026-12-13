"""Regression tests for PR 921: robust median-of-lowest-3 RHR & 5-tier personalized RHR range."""

from datetime import date, datetime

import scores as S
import store


def test_robust_overnight_rhr_ignores_single_loose_fit_dropout():
    db = store.connect(":memory:")
    d = date(2026, 11, 13)
    # Normal overnight HR 54-62 bpm plus one 36 bpm loose-fit dropout spike
    samples = [
        (datetime(2026, 11, 13, 1, 0), 60),
        (datetime(2026, 11, 13, 2, 0), 56),
        (datetime(2026, 11, 13, 3, 0), 36),  # single loose-fit dropout
        (datetime(2026, 11, 13, 4, 0), 54),
        (datetime(2026, 11, 13, 5, 0), 55),
        (datetime(2026, 11, 13, 6, 0), 58),
    ]
    store.upsert_series(db, "hr", samples)
    m = store.day_metrics(db, d)
    # Lowest 3 are [36, 54, 55] -> median = 54.0 (immune to the 36 bpm glitch!)
    assert m["resting_hr"] == 54.0


def test_five_tier_personalized_rhr_ranges_and_low_taper():
    # Baseline of 60 bpm -> half-width floor 1.0 -> normal range 59..61
    base = [60.0] * 28

    within = S.normal_range("resting_hr", [60.0] * 7 + base)
    assert within["points"] == 100.0
    assert S.range_text("resting_hr", within).startswith("Within your normal range")

    slight_low = S.normal_range("resting_hr", [57.5] * 7 + base)  # 1.5 halves below 59 -> still 100
    assert slight_low["points"] == 100.0
    t_slight = S.range_text("resting_hr", slight_low)
    assert t_slight.startswith("Slightly below your normal range")
    assert "Check ring fit" not in t_slight

    deep_low = S.normal_range("resting_hr", [55.0] * 7 + base)    # 4 halves below 59 -> 2 past grace -> 80
    assert deep_low["points"] == 80.0
    t_deep = S.range_text("resting_hr", deep_low)
    assert t_deep.startswith("Lower than your normal range")
    assert "Check ring fit if unexpected." in t_deep

    slight_high = S.normal_range("resting_hr", [62.5] * 7 + base)  # 1.5 halves above 61 -> 70
    assert slight_high["points"] == 70.0
    assert S.range_text("resting_hr", slight_high).startswith("Slightly above your normal range")

    higher = S.normal_range("resting_hr", [64.0] * 7 + base)       # 3 halves above 61 -> 40
    assert higher["points"] == 40.0
    assert S.range_text("resting_hr", higher).startswith("Higher than your normal range")
