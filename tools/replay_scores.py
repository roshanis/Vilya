#!/usr/bin/env python3
"""Historical score replay & RHR estimator benchmark over synthetic multi-year ring data.

Compares scoring revisions deterministically before releasing formula changes:
  1. Legacy V2 (discontinuous activity_balance + activity-only Readiness) vs. current `scores.py`
  2. Single-minimum overnight RHR vs. median-of-lowest-3 overnight RHR (with synthetic loose-fit dropouts)
  3. Multi-year (up to 3-year / 1,095-day) runtime benchmark

Uses strictly synthetic, seeded data; never reads any real ring database or personal health records.

Usage:
    .venv/bin/python tools/replay_scores.py --days 365
    .venv/bin/python tools/replay_scores.py --days 1095 --json
"""

from __future__ import annotations

import argparse
import json
import random
import statistics
import sys
import time
from datetime import date, datetime, timedelta
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
if str(REPO / "reference") not in sys.path:
    sys.path.insert(0, str(REPO / "reference"))

import scores as S  # noqa: E402


def _legacy_v2_readiness(today: dict, base: dict, sleep: int | None, prev_steps: int | None,
                         ranges: dict | None = None) -> dict:
    """Pre-PR-912 readiness formula: discontinuous activity balance & activity-only Readiness."""
    def rel(key, good_dir, span):
        v, b = today.get(key), base.get(key)
        if v is None or b is None:
            return None
        return S._clamp(85 + ((v - b) * good_dir) / span * 15)

    temp = None
    if today.get("temp_night") is not None and base.get("temp_night") is not None:
        temp = S._ramp(abs(today["temp_night"] - base["temp_night"]), 1.0, 0.2)
    balance = None
    if prev_steps and base.get("steps"):
        ratio = prev_steps / base["steps"]
        balance = 100 if 0.6 <= ratio <= 1.5 else S._clamp(100 - abs(ratio - 1) * 60)
    part = {"resting_hr": rel("resting_hr", -1, 3), "hrv": rel("hrv_night", +1, 5)}
    if ranges is not None:
        for k in ("hrv", "resting_hr"):
            st = ranges[k]["state"]
            if st in S.ESTABLISHED:
                part[k] = ranges[k]["points"]
            elif st == "missing":
                part[k] = None
    return S._combine({
        "resting_hr": (part["resting_hr"], 25),
        "hrv": (part["hrv"], 25),
        "temperature": (temp, 15),
        "sleep": (sleep, 25),
        "activity_balance": (balance, 10),
    })


def generate_synthetic_history(days: int = 365, seed: int = 42,
                               start_day: date = date(2024, 1, 1)) -> list[dict]:
    """Generate `days` of realistic synthetic daily metrics + overnight HR readings.

    Includes:
    - Periodic missing overnight sleep/vitals (~4% of nights) to exercise weight redistribution.
    - Occasional high-activity (>1.5x) and rest (<0.6x) days around the activity-balance edges.
    - Synthetic single-reading loose-fit HR dropouts (~6% of nights, dropping 12-18 bpm once).
    """
    rng = random.Random(seed)
    history: list[dict] = []

    for i in range(days):
        d = start_day + timedelta(days=i)
        is_weekend = d.weekday() >= 5
        missing_night = (i > 20) and (rng.random() < 0.04)

        true_rhr = 56.0 + rng.gauss(0.0, 2.0) + (2.5 if (i % 60) in (30, 31, 32) else 0.0)
        hr_samples = [round(true_rhr + abs(rng.gauss(3.0, 2.5)), 1) for _ in range(14)]
        has_dropout = (not missing_night) and (rng.random() < 0.06)
        if has_dropout:
            # One single loose-fit low reading 14 bpm below true overnight floor
            hr_samples[rng.randrange(len(hr_samples))] = round(max(36.0, true_rhr - 14.0), 1)

        single_min_rhr = None if missing_night else min(hr_samples)
        sorted_hr = sorted(hr_samples)
        median_low3_rhr = None if missing_night else statistics.median(sorted_hr[:3])

        hrv_val = None if missing_night else max(18.0, round(46.0 + rng.gauss(0.0, 6.0), 1))
        temp_val = None if missing_night else round(36.2 + rng.gauss(0.0, 0.18), 2)

        # Steps: cluster near 6k and 15k boundaries periodically to stress-test balance smoothness
        r = rng.random()
        if r < 0.08:
            steps = rng.choice([5_800, 5_950, 5_999, 6_001, 14_999, 15_001, 15_400])
        elif r < 0.14:
            steps = rng.randint(16_000, 22_000)
        else:
            steps = max(1_500, int(rng.gauss(9_800 if not is_weekend else 8_600, 2_400)))
        active_hours = min(14, max(1, steps // 1_100))

        sleep_rec = None
        if not missing_night:
            asleep = max(260, min(580, int(rng.gauss(430 if not is_weekend else 465, 38))))
            deep = max(25, int(asleep * rng.uniform(0.12, 0.22)))
            rem = max(30, int(asleep * rng.uniform(0.15, 0.24)))
            light = max(60, asleep - deep - rem)
            awake = rng.randint(10, 45)
            bed = datetime(d.year, d.month, d.day, 23, 0) - timedelta(days=1) + timedelta(minutes=rng.randint(-45, 75))
            end = bed + timedelta(minutes=asleep + awake)
            sleep_rec = {
                "start": bed,
                "end": end,
                "stages": [
                    (bed, "light", light),
                    (bed + timedelta(minutes=light), "deep", deep),
                    (bed + timedelta(minutes=light + deep), "rem", rem),
                    (bed + timedelta(minutes=light + deep + rem), "awake", awake),
                ],
            }

        history.append({
            "date": d.isoformat(),
            "day_obj": d,
            "resting_hr": single_min_rhr,
            "resting_hr_med3": median_low3_rhr,
            "true_rhr": round(true_rhr, 2),
            "has_dropout": has_dropout,
            "hrv_night": hrv_val,
            "temp_night": temp_val,
            "steps": steps,
            "active_hours": active_hours,
            "sleep": sleep_rec,
        })
    return history


def _summarize_series(readiness_scores: list[int | None], sleep_scores: list[int | None]) -> dict:
    valid_r = [x for x in readiness_scores if x is not None]
    valid_s = [x for x in sleep_scores if x is not None]
    large_swings = 0
    prev = None
    for x in readiness_scores:
        if x is not None and prev is not None and abs(x - prev) >= 15:
            large_swings += 1
        if x is not None:
            prev = x
    n = max(1, len(readiness_scores))
    return {
        "avg_readiness": round(sum(valid_r) / len(valid_r), 2) if valid_r else None,
        "avg_sleep": round(sum(valid_s) / len(valid_s), 2) if valid_s else None,
        "missing_readiness_pct": round((len(readiness_scores) - len(valid_r)) / n * 100.0, 2),
        "large_readiness_swings_ge_15": large_swings,
    }


def run_replay(days: int = 365, seed: int = 42) -> dict:
    """Replay synthetic history through legacy V2, current scores.py, and robust RHR estimator."""
    t0 = time.perf_counter()
    history = generate_synthetic_history(days=days, seed=seed)
    by_day = {row["day_obj"]: row for row in history}

    def metrics_for(d: date, use_med3: bool = False) -> dict:
        row = by_day.get(d)
        if row is None:
            return {"date": d.isoformat(), "resting_hr": None, "hrv_night": None,
                    "temp_night": None, "steps": None, "active_hours": None, "sleep": None}
        if not use_med3:
            return row
        return {**row, "resting_hr": row["resting_hr_med3"]}

    legacy_r: list[int | None] = []
    current_r: list[int | None] = []
    med3_r: list[int | None] = []
    legacy_sleep_s: list[int | None] = []
    sleep_s: list[int | None] = []

    span = S.RANGE_RECENT_DAYS + S.RANGE_BASELINE_DAYS
    for row in history:
        d = row["day_obj"]
        older = [metrics_for(d - timedelta(days=k)) for k in range(1, max(14, span - 1) + 1)]
        hist = older[:14]
        nights = [row] + older[:span - 1]
        ranges = {k: S.normal_range(k, [n.get(S.RANGE_KEYS[k]) for n in nights]) for k in ("hrv", "resting_hr")}
        base = S.baseline(hist)
        prev_steps = hist[0]["steps"] if hist else None

        sl_legacy = S.sleep_score(row["sleep"])
        legacy_sleep_s.append(sl_legacy["score"])
        usual_mid = S.usual_sleep_midpoint([n.get("sleep") for n in older[:S.SLEEP_TIMING_WINDOW_DAYS]])
        t_tol = S.temp_tolerance([n.get("temp_night") for n in older[:S.TEMP_RANGE_WINDOW_DAYS]])
        sl = S.sleep_score(row["sleep"], usual_midpoint=usual_mid)
        sleep_s.append(sl["score"])

        legacy_r.append(_legacy_v2_readiness(row, base, sl_legacy["score"], prev_steps, ranges)["score"])
        current_r.append(S.readiness_score(row, base, sl["score"], prev_steps, ranges, temp_tol=t_tol)["score"])

        # Same day using median-of-lowest-3 RHR
        row_m3 = metrics_for(d, use_med3=True)
        older_m3 = [metrics_for(d - timedelta(days=k), use_med3=True) for k in range(1, max(14, span - 1) + 1)]
        nights_m3 = [row_m3] + older_m3[:span - 1]
        ranges_m3 = {k: S.normal_range(k, [n.get(S.RANGE_KEYS[k]) for n in nights_m3]) for k in ("hrv", "resting_hr")}
        base_m3 = S.baseline(older_m3[:14])
        med3_r.append(S.readiness_score(row_m3, base_m3, sl["score"], prev_steps, ranges_m3, temp_tol=t_tol)["score"])

    dropout_rows = [r for r in history if r["has_dropout"] and r["resting_hr"] is not None]
    single_min_mae = (
        round(sum(abs(r["resting_hr"] - r["true_rhr"]) for r in dropout_rows) / len(dropout_rows), 2)
        if dropout_rows else 0.0
    )
    med3_mae = (
        round(sum(abs(r["resting_hr_med3"] - r["true_rhr"]) for r in dropout_rows) / len(dropout_rows), 2)
        if dropout_rows else 0.0
    )
    elapsed_ms = round((time.perf_counter() - t0) * 1000.0, 1)

    return {
        "days": days,
        "seed": seed,
        "elapsed_ms": elapsed_ms,
        "legacy_v2": _summarize_series(legacy_r, legacy_sleep_s),
        "current": _summarize_series(current_r, sleep_s),
        "rhr_median_low3": _summarize_series(med3_r, sleep_s),
        "rhr_dropout_benchmark": {
            "dropout_nights": len(dropout_rows),
            "single_min_mae_bpm": single_min_mae,
            "median_low3_mae_bpm": med3_mae,
        },
        "persona_fairness": _persona_fairness_benchmark(),
    }


def _make_sleep_night(day_obj: date, bed_hour: int, bed_minute: int, asleep_min: int = 460) -> dict:
    bed = datetime(day_obj.year, day_obj.month, day_obj.day, bed_hour, bed_minute)
    if bed_hour >= 18:
        bed -= timedelta(days=1)
    awake = 15
    deep = int(asleep_min * 0.18)
    rem = int(asleep_min * 0.22)
    light = asleep_min - deep - rem
    end = bed + timedelta(minutes=asleep_min + awake)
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


def _persona_fairness_benchmark() -> dict:
    """Compare fixed timing/temp targets vs personal timing/temp on synthetic personas."""
    start = date(2025, 1, 1)
    # 1. Steady night owl (sleeps 02:30 -> 10:25, midpoint ~06:27)
    owl_nights = [_make_sleep_night(start + timedelta(days=i), 2, 30) for i in range(29)]
    owl_mid = S.usual_sleep_midpoint(owl_nights[:28])
    owl_fixed = S.sleep_score(owl_nights[28])["parts"]["timing"]
    owl_personal = S.sleep_score(owl_nights[28], usual_midpoint=owl_mid)["parts"]["timing"]

    # 2. Steady day-sleeper shift worker (sleeps 09:00 -> 16:55, midpoint ~12:57)
    shift_nights = [_make_sleep_night(start + timedelta(days=i), 9, 0) for i in range(29)]
    shift_mid = S.usual_sleep_midpoint(shift_nights[:28])
    shift_fixed = S.sleep_score(shift_nights[28])["parts"]["timing"]
    shift_personal = S.sleep_score(shift_nights[28], usual_midpoint=shift_mid)["parts"]["timing"]

    # 3. Biphasic skin-temp person evaluated mid-transition (day 7 of the warmer phase):
    #    previous 28 nights (newest first) = 7 at 36.7 C, 14 at 36.0 C, 7 at 36.7 C (SD ~0.356 C).
    #    Production's 14-day baseline (older[:14]) has 7 nights at 36.7 C and 7 at 36.0 C -> mean 36.35 C,
    #    so a 36.70 C night sits +0.35 C above the 14-day baseline.
    older_biphasic = [
        {"resting_hr": 58.0, "hrv_night": 48.0, "temp_night": t, "steps": 8000}
        for t in ([36.7] * 7 + [36.0] * 14 + [36.7] * 7)
    ]
    bi_tol = S.temp_tolerance([n["temp_night"] for n in older_biphasic])
    bi_base = S.baseline(older_biphasic[:14])
    bi_today = {"resting_hr": 58.0, "hrv_night": 48.0, "temp_night": 36.70}
    bi_fixed = S.readiness_score(bi_today, bi_base, 88, 8000)["parts"]["temperature"]
    bi_personal = S.readiness_score(bi_today, bi_base, 88, 8000, temp_tol=bi_tol)["parts"]["temperature"]

    return {
        "night_owl_timing": {"fixed": owl_fixed, "personal": owl_personal},
        "shift_worker_timing": {"fixed": shift_fixed, "personal": shift_personal},
        "biphasic_temp_part": {"fixed": bi_fixed, "personal": bi_personal, "tolerance_c": round(bi_tol, 3)},
    }


def _print_table(report: dict) -> None:
    print(f"Vilya Historical Score Replay ({report['days']} synthetic days, seed={report['seed']}, {report['elapsed_ms']} ms)")
    print("-" * 74)
    print(f"{'Metric':<34} {'Legacy V2':>12} {'Current':>12} {'RHR Med-3':>12}")
    print("-" * 74)
    for key, label in (
        ("avg_readiness", "Average Readiness"),
        ("avg_sleep", "Average Sleep"),
        ("missing_readiness_pct", "Missing Readiness (%)"),
        ("large_readiness_swings_ge_15", "Large daily swings (>=15 pt)"),
    ):
        a = report["legacy_v2"][key]
        b = report["current"][key]
        c = report["rhr_median_low3"][key]
        print(f"{label:<34} {str(a):>12} {str(b):>12} {str(c):>12}")
    print("-" * 74)
    db = report["rhr_dropout_benchmark"]
    print(
        f"RHR loose-fit dropout nights ({db['dropout_nights']}): "
        f"single-min MAE = {db['single_min_mae_bpm']} bpm vs median-of-lowest-3 MAE = {db['median_low3_mae_bpm']} bpm"
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Replay synthetic multi-year ring data across scoring versions.")
    parser.add_argument("--days", type=int, default=365, help="Synthetic history length in days (default: 365; try 1095 for 3 years)")
    parser.add_argument("--seed", type=int, default=42, help="Deterministic RNG seed")
    parser.add_argument("--json", action="store_true", dest="as_json", help="Emit JSON instead of a table")
    args = parser.parse_args(argv)
    if args.days < 14 or args.days > 3650:
        parser.error("--days must be between 14 and 3650")
    report = run_replay(days=args.days, seed=args.seed)
    if args.as_json:
        print(json.dumps(report, indent=2))
    else:
        _print_table(report)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
