"""Tests for PR 923: personal sleep timing (circular midpoint) and personal skin-temperature variability."""
from datetime import date, datetime, timedelta

import pytest

import scores as S


def _night(d: date, bed_h: int, bed_m: int = 0, asleep: int = 460, awake: int = 15) -> dict:
    bed = datetime(d.year, d.month, d.day, bed_h, bed_m)
    if bed_h >= 18:
        bed -= timedelta(days=1)
    deep = int(asleep * 0.18)
    rem = int(asleep * 0.22)
    light = asleep - deep - rem
    end = bed + timedelta(minutes=asleep + awake)
    return {
        "start": bed,
        "end": end,
        "stages": [
            (bed, "light", light),
            (bed + timedelta(minutes=light), "deep", deep),
            (bed + timedelta(minutes=light + deep), "rem", rem),
            (bed + timedelta(minutes=light + deep + rem), "awake", awake),
        ],
    }


def test_personal_sleep_timing_fair_for_night_owls_and_shift_workers():
    start = date(2026, 1, 1)
    # Night owl sleeping 02:30 -> ~10:25 (midpoint ~06:27)
    owl_history = [_night(start + timedelta(days=i), 2, 30) for i in range(20)]
    mid = S.usual_sleep_midpoint(owl_history)
    assert mid is not None
    assert abs(mid - (6 * 60 + 27)) <= 1

    # On usual schedule -> full 100 timing (vs low fixed score)
    fixed = S.sleep_score(owl_history[-1])["parts"]["timing"]
    personal = S.sleep_score(owl_history[-1], usual_midpoint=mid)["parts"]["timing"]
    assert fixed < 40
    assert personal == 100

    # Shifted 2h 45m later (165 min away -> 120 min past 45-min grace -> 100 - 60 = 40)
    late = _night(start + timedelta(days=25), 5, 15)
    shifted = S.sleep_score(late, usual_midpoint=mid)["parts"]["timing"]
    assert shifted == 40

    # Steady day-sleeper shift worker (09:00 -> 16:55, midpoint ~12:57)
    shift_history = [_night(start + timedelta(days=i), 9, 0) for i in range(18)]
    shift_mid = S.usual_sleep_midpoint(shift_history)
    assert shift_mid is not None
    assert S.sleep_score(shift_history[-1])["parts"]["timing"] == 0
    assert S.sleep_score(shift_history[-1], usual_midpoint=shift_mid)["parts"]["timing"] == 100


def test_circular_midpoint_wraps_cleanly_across_midnight():
    start = date(2026, 2, 1)
    # Half nights midpoint 23:45 (start 19:45, 8h), half midpoint 00:15 (start 20:15, 8h) -> circular mean = 00:00
    sleeps = []
    for i in range(16):
        bed_h, bed_m = (19, 45) if i % 2 == 0 else (20, 15)
        sleeps.append(_night(start + timedelta(days=i), bed_h, bed_m, asleep=465, awake=15))
    mid = S.usual_sleep_midpoint(sleeps)
    assert mid == 0

    # Distance from 23:50 (1430) to 00:00 (0) is 10 min -> within 45 min grace -> 100
    near_midnight = _night(start + timedelta(days=20), 19, 50, asleep=465, awake=15)
    assert S.sleep_score(near_midnight, usual_midpoint=mid)["parts"]["timing"] == 100


def test_sleep_timing_falls_back_when_learning_or_scattered():
    start = date(2026, 3, 1)
    # Fewer than 14 nights -> None (fallback)
    short = [_night(start + timedelta(days=i), 2, 30) for i in range(13)]
    assert S.usual_sleep_midpoint(short) is None

    # Opposite times every other day (midpoints 00:00 and 12:00 -> R = 0 < 0.2) -> None (fallback)
    scattered = [
        _night(start + timedelta(days=i), 20 if i % 2 == 0 else 8, 0, asleep=465, awake=15)
        for i in range(20)
    ]
    assert S.usual_sleep_midpoint(scattered) is None


def test_personal_temp_tolerance_adapts_within_guardrails():
    # Fewer than 14 nights -> default 0.20 C
    assert S.temp_tolerance([36.2] * 13) == pytest.approx(0.20)

    # Very tight baseline (all identical -> SD 0 -> clamped to 0.15 C floor)
    assert S.temp_tolerance([36.2] * 20) == pytest.approx(0.15)

    # Biphasic baseline (14 at 36.0, 14 at 36.7 -> SD ~0.356 C -> inside [0.15, 0.50])
    biphasic = [36.0] * 14 + [36.7] * 14
    tol = S.temp_tolerance(biphasic)
    assert 0.34 < tol < 0.37

    # Noisy baseline (SD > 0.50 C -> capped at 0.50 C guardrail so fever isn't ignored)
    noisy = [35.0 if i % 2 == 0 else 37.0 for i in range(20)]
    assert S.temp_tolerance(noisy) == pytest.approx(0.50)

    # Biphasic +0.35 C normal shift scores 100 with personal tol, vs ~81 with fixed 0.20 C
    base = {"resting_hr": 56.0, "hrv_night": 50.0, "temp_night": 36.35, "steps": 8000, "nights": 14}
    today = {"resting_hr": 56.0, "hrv_night": 50.0, "temp_night": 36.70}
    fixed = S.readiness_score(today, base, 88, 8000)["parts"]["temperature"]
    personal = S.readiness_score(today, base, 88, 8000, temp_tol=tol)["parts"]["temperature"]
    assert fixed < 85
    assert personal == 100

    # Fever (+1.5 C) still scores 0 even at max guardrail tolerance (0.50 + 0.80 = 1.30 C)
    fever = {"resting_hr": 56.0, "hrv_night": 50.0, "temp_night": 37.85}
    assert S.readiness_score(fever, base, 88, 8000, temp_tol=0.50)["parts"]["temperature"] == 0

    # A fever/travel spike (> 2 SD from median) inside the 28 nights is trimmed out so it does not widen tolerance.
    with_fever_week = [36.3 if i % 2 == 0 else 36.4 for i in range(24)] + [37.6] * 4
    assert S.temp_tolerance(with_fever_week) == pytest.approx(0.15)


def test_daily_wires_personal_timing_and_temp_end_to_end():
    start = date(2026, 4, 1)
    by_day = {}
    for i in range(35):
        d = start + timedelta(days=i)
        temp = 36.0 if (i % 2 == 0) else 36.7
        by_day[d] = {
            "date": d.isoformat(),
            "resting_hr": 56.0,
            "hrv_night": 50.0,
            "temp_night": temp,
            "spo2_night": 97.0,
            "stress_day": 25.0,
            "steps": 8500,
            "distance_m": 6000,
            "active_hours": 8,
            "sleep": _night(d, 3, 0),  # steady night owl (03:00 -> ~10:55)
        }

    def metrics_for(d: date) -> dict:
        return by_day.get(d, {
            "date": d.isoformat(), "resting_hr": None, "hrv_night": None, "temp_night": None,
            "spo2_night": None, "stress_day": None, "steps": None, "distance_m": None,
            "active_hours": None, "sleep": None,
        })

    # Day 30 has 30 prior steady night-owl nights and biphasic temps
    res = S.daily(metrics_for, start + timedelta(days=30))
    assert res["sleep"]["parts"]["timing"] == 100
    assert res["readiness"]["parts"]["temperature"] == 100


def test_replay_scores_summarizes_legacy_and_current_sleep_separately():
    from pathlib import Path
    import sys

    tools_dir = str(Path(__file__).resolve().parent.parent / "tools")
    if tools_dir not in sys.path:
        sys.path.insert(0, tools_dir)
    import replay_scores as R

    days, seed = 365, 42
    report = R.run_replay(days=days, seed=seed)

    # Recompute legacy and personalized Sleep averages directly from the same history.
    history = R.generate_synthetic_history(days=days, seed=seed)
    by_day = {row["day_obj"]: row for row in history}
    direct_legacy: list[int] = []
    direct_current: list[int] = []
    for row in history:
        d = row["day_obj"]
        older_sleeps = [
            by_day[d - timedelta(days=k)]["sleep"] if (d - timedelta(days=k)) in by_day else None
            for k in range(1, S.SLEEP_TIMING_WINDOW_DAYS + 1)
        ]
        sl_leg = S.sleep_score(row["sleep"])["score"]
        sl_cur = S.sleep_score(row["sleep"], usual_midpoint=S.usual_sleep_midpoint(older_sleeps))["score"]
        if sl_leg is not None:
            direct_legacy.append(sl_leg)
        if sl_cur is not None:
            direct_current.append(sl_cur)

    expected_legacy = round(sum(direct_legacy) / len(direct_legacy), 2)
    expected_current = round(sum(direct_current) / len(direct_current), 2)

    assert expected_legacy != expected_current
    assert report["legacy_v2"]["avg_sleep"] == expected_legacy
    assert report["current"]["avg_sleep"] == expected_current
    assert report["rhr_median_low3"]["avg_sleep"] == expected_current

    # Biphasic persona uses production's 14-day S.baseline() and 28-night S.temp_tolerance().
    bi = report["persona_fairness"]["biphasic_temp_part"]
    assert bi["fixed"] < 85
    assert bi["personal"] == 100
    assert 0.34 < bi["tolerance_c"] < 0.37
