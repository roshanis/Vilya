# SPDX-License-Identifier: MIT
"""The promises in docs/PROMISES.md, checked on random made-up data.

Each test name starts with the promise's number (S1 ... S5 for the scores, N1 ... N7 for the
early-warning nudge). The random months come from tools/make_promise_golden.py's seeded generator,
which Hypothesis drives with a seed, so a failure prints the seed that breaks the promise. The
per-function tests feed Hypothesis's own values straight into scores.py.

These need the `hypothesis` package and are skipped without it. The checks that do not need it (the
saved months are current, fixed examples at each threshold, the doc lists every promise) are in
tests/test_promises_fixed.py. Thresholds are written here as plain numbers, not read from the code,
so a changed constant fails a test. Every value is made up.
"""
import math
import sys
from datetime import date, timedelta
from pathlib import Path

import pytest

import body_drift
import scores

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import make_promise_golden as gen  # noqa: E402

hypothesis = pytest.importorskip("hypothesis")
from hypothesis import given, settings  # noqa: E402
from hypothesis import strategies as st  # noqa: E402

MONTHS = settings(max_examples=60, deadline=None)
FAST = settings(max_examples=400, deadline=None)
DAY = date(2026, 11, 30)
seeds = st.integers(min_value=0, max_value=2**32 - 1)
any_float = st.one_of(st.none(), st.floats(allow_nan=True, allow_infinity=True),
                      st.floats(min_value=-1e6, max_value=1e6))
# The readings the ring can really send (scores never see NaN from store.day_metrics).
reading = st.one_of(st.none(), st.floats(min_value=-1e6, max_value=1e6, allow_nan=False))


def month_and_get(seed):
    month = gen.random_month(seed, last=DAY, days=gen.DAYS)
    return month, gen.metrics_for(month)


def last_days(n=6):
    return [DAY - timedelta(days=i) for i in range(n)]


def in_range(s: dict) -> bool:
    ok_score = s["score"] is None or (type(s["score"]) is int and 0 <= s["score"] <= 100)
    ok_parts = all(type(v) is int and 0 <= v <= 100 for v in s["parts"].values())
    return ok_score and ok_parts


# ------------------------------------------------------------------ the scores

@MONTHS
@given(seeds)
def test_S1_every_score_is_0_to_100_or_blank(seed):
    _, get = month_and_get(seed)
    for d in last_days():
        day = scores.daily(get, d)
        for name in ("sleep", "activity", "readiness"):
            assert in_range(day[name]), (seed, d, name, day[name])


@FAST
@given(steps=st.one_of(st.none(), st.integers(-10**9, 10**9)), hours=st.one_of(st.none(), st.integers(-100, 10**6)))
def test_S1_activity_on_any_numbers(steps, hours):
    assert in_range(scores.activity_score({"steps": steps, "active_hours": hours}))


@FAST
@given(rhr=reading, hrv=reading, temp=reading, b_rhr=reading, b_hrv=reading, b_temp=reading,
       b_steps=st.one_of(st.none(), st.floats(min_value=1, max_value=1e7)),
       sleep=st.one_of(st.none(), st.integers(0, 100)), prev=st.one_of(st.none(), st.integers(0, 10**7)),
       tol=st.one_of(st.none(), st.floats(min_value=scores.TEMP_TOL_MIN, max_value=scores.TEMP_TOL_MAX)))
def test_S1_readiness_on_any_numbers(rhr, hrv, temp, b_rhr, b_hrv, b_temp, b_steps, sleep, prev, tol):
    today = {"resting_hr": rhr, "hrv_night": hrv, "temp_night": temp}
    base = {"resting_hr": b_rhr, "hrv_night": b_hrv, "temp_night": b_temp, "steps": b_steps, "nights": 5}
    assert in_range(scores.readiness_score(today, base, sleep, prev, None, temp_tol=tol))


@FAST
@given(nights=st.lists(any_float, max_size=40))
def test_S1_normal_range_points_are_0_to_100(nights):
    for kind in ("hrv", "resting_hr"):
        r = scores.normal_range(kind, nights)
        if r["state"] in scores.ESTABLISHED:
            assert 0 <= r["points"] <= 100, (kind, nights, r)


@MONTHS
@given(seeds)
def test_S2_the_same_data_gives_the_same_scores(seed):
    _, get = month_and_get(seed)
    _, get_again = month_and_get(seed)
    for d in last_days(3):
        assert scores.daily(get, d) == scores.daily(get_again, d)
        assert body_drift.compute(d, get) == body_drift.compute(d, get_again)


@MONTHS
@given(seeds)
def test_S3_a_missing_reading_is_left_out_never_counted_as_zero(seed):
    _, get = month_and_get(seed)
    for d in last_days():
        m, day = get(d), scores.daily(get, d)
        if m["steps"] is None:
            assert "steps" not in day["activity"]["parts"]
        if m["active_hours"] is None:
            assert "movement" not in day["activity"]["parts"]
        if m["sleep"] is None:
            assert day["sleep"]["score"] is None and "sleep" not in day["readiness"]["parts"]
        if m["resting_hr"] is None:
            assert "resting_hr" not in day["readiness"]["parts"]
        if m["hrv_night"] is None:
            assert "hrv" not in day["readiness"]["parts"]
        if m["temp_night"] is None:
            assert "temperature" not in day["readiness"]["parts"]


@FAST
@given(steps=st.integers(0, 50000), hours=st.integers(0, 24))
def test_S3_a_missing_part_does_not_pull_the_score_down(steps, hours):
    """Leaving a part out gives the score of the parts that are there, not a lower one."""
    both = scores.activity_score({"steps": steps, "active_hours": hours})
    only_steps = scores.activity_score({"steps": steps, "active_hours": None})
    assert only_steps["score"] == both["parts"]["steps"]


def _valid(v):
    return isinstance(v, (int, float)) and math.isfinite(v) and v > 0


@MONTHS
@given(seeds, st.integers(1, 40))
def test_S4_readiness_waits_for_enough_nights(seed, keep_days):
    """On a full month and on the same month cut to its last `keep_days` days (a new ring), so the
    learning, few-steps and no-range cases are reached on every run."""
    month, _ = month_and_get(seed)
    short = {d: m for d, m in month.items() if (DAY - d).days < keep_days}
    for get in (gen.metrics_for(month), gen.metrics_for(short)):
        for d in last_days():
            day = scores.daily(get, d)
            r = day["readiness"]
            hist = [get(d - timedelta(days=i)) for i in range(1, 15)]

            def seen(key):
                return sum(1 for h in hist if h.get(key) is not None)
            # Still learning while no body reading has 3 nights in the 14 days before.
            learning = all(seen(k) < 3 for k in ("resting_hr", "hrv_night", "temp_night"))
            assert r["calibrating"] == learning
            # Activity balance waits for a week of steps, and for yesterday's steps.
            if seen("steps") < 7 or not hist[0].get("steps"):
                assert "activity_balance" not in r["parts"]
            # No overnight reading at all: no Readiness number.
            m = get(d)
            if all(m[k] is None for k in ("resting_hr", "hrv_night", "temp_night")) and day["sleep"]["score"] is None:
                assert r["score"] is None
            # The normal range is used only with 21 valid nights in its 28 and 3 in the last 7 (last
            # night one of them), counted here from the month itself.
            for kind, key in (("hrv", "hrv_night"), ("resting_hr", "resting_hr")):
                vals = [get(d - timedelta(days=i)).get(key) for i in range(35)]
                recent = sum(_valid(v) for v in vals[:7])
                base = sum(_valid(v) for v in vals[7:])
                ready = _valid(vals[0]) and recent >= 3 and base >= 21
                assert (r["ranges"][kind]["method"] == "normal_range") == ready, (seed, keep_days, d, kind)


# ------------------------------------------------------------------ the early-warning nudge

def off(d, get):
    s = body_drift.signals_off(d, get)
    return s is not None and len(s) >= 2


@MONTHS
@given(seeds)
def test_N1_N2_N4_nights_doctor_line_and_where_the_run_ends(seed):
    _, get = month_and_get(seed)
    for d in last_days(12):
        got = body_drift.compute(d, get)
        if got is None:
            # Fewer than MIN_NIGHTS off nights in a row.
            assert not all(off(d - timedelta(days=i), get) for i in range(3))
            continue
        n = got["nights"]
        assert 3 <= n <= 14                       # N1
        assert (got["doctor_line"] != "") == (n >= 5)              # N2
        assert all(off(d - timedelta(days=i), get) for i in range(n))                          # N4
        assert n == 14 or not off(d - timedelta(days=n), get)         # N4
        assert str(n) in got["headline"]


def test_N1_N2_N4_found_real_nudges():
    """The random months above do reach nudges and doctor lines, so those checks are not empty."""
    nudges = doctor = 0
    for seed in range(60):
        _, get = month_and_get(seed)
        for d in last_days(12):
            got = body_drift.compute(d, get)
            nudges += got is not None
            doctor += bool(got and got["doctor_line"])
    assert nudges >= 10 and doctor >= 2


@MONTHS
@given(seeds, st.integers(0, 2**32 - 1))
def test_N3_a_night_and_the_week_before_it_never_count_in_its_usual(seed, other):
    """signals_off for a night reads that night and its usual from USUAL_GAP_DAYS + 1 days back:
    changing the 7 nights just before it changes nothing."""
    month, get = month_and_get(seed)
    noise = gen.random_month(other, last=DAY, days=gen.DAYS)
    changed = dict(month)
    for i in range(1, 8):
        k = DAY - timedelta(days=i)
        changed[k] = noise[k]
    assert body_drift.signals_off(DAY, get) == body_drift.signals_off(DAY, gen.metrics_for(changed))


@MONTHS
@given(seeds)
def test_N5_no_judgement_without_two_weeks_of_usual(seed):
    month, _ = month_and_get(seed)
    # Keep only the last 21 days: the usual window of every recent night has under 14 nights.
    short = {d: m for d, m in month.items() if (DAY - d).days < 21}
    get = gen.metrics_for(short)
    for d in last_days(3):
        assert body_drift.signals_off(d, get) is None
        assert body_drift.compute(d, get) is None


@FAST
@given(nights=st.integers(3, 14))
def test_N6_wording_names_no_illness(nights):
    banned = ("abnormal", "sick", "ill", "infection", "fever", "covid", "flu", "disease", "diagnos",
              "symptom", "treat", "medic", "warning", "alert")
    texts = [body_drift.HEADLINE.format(n=nights), body_drift.DOCTOR_LINE, *body_drift.SIGNAL_WORDS.values()]
    for text in texts:
        words = [w for w in "".join(c if c.isalpha() else " " for c in text.lower()).split()]
        for b in banned:
            assert not any(w.startswith(b) and (b != "ill" or w == "ill") for w in words), (b, text)


@MONTHS
@given(seeds, st.sampled_from(["resting_hr", "hrv_night", "temp_night"]))
def test_N7_one_reading_alone_never_nudges(seed, kept):
    """A night counts as off only with 2 signals off, so a month where only one kind of reading
    exists never shows the nudge, whichever kind it is."""
    month, _ = month_and_get(seed)
    gone = [k for k in ("resting_hr", "hrv_night", "temp_night") if k != kept]
    only_one = {d: {**m, **{k: None for k in gone}} for d, m in month.items()}
    get = gen.metrics_for(only_one)
    for d in last_days(6):
        assert body_drift.compute(d, get) is None


# ------------------------------------------------------------------ S6 to S10 (combined list, 2026-12-13)

def _poison(month: dict, seed: int) -> dict:
    """The month with some body readings swapped for 0, a negative number, inf or NaN, and the same
    month with those readings simply missing."""
    import random
    rng = random.Random(seed)
    bad, gone = {}, {}
    for d, m in month.items():
        b, g = dict(m), dict(m)
        for k in ("resting_hr", "hrv_night", "temp_night"):
            if rng.random() < 0.15:
                b[k] = rng.choice((0.0, -3.0, float("inf"), float("nan")))
                g[k] = None
        bad[d], gone[d] = b, g
    return bad, gone


@MONTHS
@given(seeds, st.integers(0, 2**32 - 1))
def test_S6_an_impossible_reading_counts_as_missing(seed, which):
    month, _ = month_and_get(seed)
    bad, gone = _poison(month, which)
    get_bad, get_gone = gen.metrics_for(bad), gen.metrics_for(gone)
    for d in last_days(4):
        a, b = scores.daily(get_bad, d), scores.daily(get_gone, d)
        for name in ("sleep", "activity", "readiness"):
            assert a[name]["score"] == b[name]["score"] and a[name]["parts"] == b[name]["parts"], (seed, d, name)
        assert a["readiness"]["calibrating"] == b["readiness"]["calibrating"]
        assert body_drift.compute(d, get_bad) == body_drift.compute(d, get_gone)


@MONTHS
@given(seeds, st.integers(0, 2**32 - 1))
def test_S7_a_later_day_never_changes_an_earlier_score(seed, other):
    month, get = month_and_get(seed)
    noise = gen.random_month(other, last=DAY, days=gen.DAYS)
    d = DAY - timedelta(days=3)
    changed = {k: (noise[k] if k > d else v) for k, v in month.items()}
    assert scores.daily(get, d) == scores.daily(gen.metrics_for(changed), d)
    assert body_drift.compute(d, get) == body_drift.compute(d, gen.metrics_for(changed))


@FAST
@given(n_stages=st.integers(1, 8), minutes=st.integers(5, 180),
       code=st.sampled_from(["stage_9", "0x05", "unreadable", "", "254"]))
def test_S8_unknown_sleep_stages_never_count_as_sleep(n_stages, minutes, code):
    from datetime import datetime
    bed = datetime(2026, 11, 29, 23, 0)
    stages = [(bed + timedelta(minutes=i * minutes), code, minutes) for i in range(n_stages)]
    sl = scores.sleep_score({"start": bed, "end": bed + timedelta(minutes=n_stages * minutes), "stages": stages})
    assert sl["score"] is None and sl["parts"] == {}


@FAST
@given(steps=st.integers(1, 25000), hours=st.one_of(st.none(), st.integers(0, 23)), new_hour=st.booleans(),
       base_steps=st.floats(min_value=3000, max_value=20000), rhr=st.integers(35, 110),
       usual=st.floats(min_value=40, max_value=90), alone=st.booleans())
def test_S9_one_more_unit_never_moves_a_score_more_than_6(steps, hours, new_hour, base_steps, rhr, usual, alone):
    """From 1 step up: 0 steps yesterday means the ring was not worn, so activity balance is left out
    (S3), and the first step brings it in. The extra step may also be the one that makes an hour active
    (`new_hour`). Resting heart rate is tried alone and with the other parts."""
    a = scores.activity_score({"steps": steps, "active_hours": hours})["score"]
    more = None if hours is None else hours + (1 if new_hour else 0)
    b = scores.activity_score({"steps": steps + 1, "active_hours": more})["score"]
    assert abs(b - a) <= 6
    base = {"resting_hr": 58.0, "hrv_night": 48.0, "temp_night": 35.5, "steps": base_steps, "nights": 14}
    today = {"resting_hr": 58.0, "hrv_night": 48.0, "temp_night": 35.5}
    ra = scores.readiness_score(today, base, 85, steps)["score"]
    rb = scores.readiness_score(today, base, 85, steps + 1)["score"]
    assert abs(rb - ra) <= 6
    base = {"resting_hr": usual, "nights": 14} if alone else {**base, "resting_hr": usual}
    today = {"resting_hr": float(rhr)} if alone else {**today, "resting_hr": float(rhr)}
    sleep, prev = (None, None) if alone else (85, 9000)
    ra = scores.readiness_score(today, base, sleep, prev)["score"]
    rb = scores.readiness_score({**today, "resting_hr": rhr + 1.0}, base, sleep, prev)["score"]
    assert abs(rb - ra) <= 6


@FAST
@given(usual_rhr=st.integers(40, 90), shift=st.integers(-15, 25), delta=st.integers(-8, 12),
       usual_hrv=st.integers(15, 120), hrv_scale=st.sampled_from([0.5, 1.0, 2.0, 3.0]),
       hrv_mult=st.sampled_from([0.7, 0.85, 1.0, 1.15]))
def test_S10_the_same_change_from_your_own_usual_scores_the_same(usual_rhr, shift, delta, usual_hrv,
                                                                  hrv_scale, hrv_mult):
    base_a = [float(usual_rhr + (i % 5 - 2)) for i in range(28)]
    base_b = [x + shift for x in base_a]
    ra = scores.normal_range("resting_hr", [float(usual_rhr + delta)] * 7 + base_a)
    rb = scores.normal_range("resting_hr", [float(usual_rhr + shift + delta)] * 7 + base_b)
    assert ra["state"] == rb["state"] and abs(ra["points"] - rb["points"]) < 1e-6
    hrv_a = [usual_hrv * (0.9 + 0.05 * (i % 5)) for i in range(28)]
    hrv_b = [x * hrv_scale for x in hrv_a]
    ha = scores.normal_range("hrv", [usual_hrv * hrv_mult] * 7 + hrv_a)
    hb = scores.normal_range("hrv", [usual_hrv * hrv_scale * hrv_mult] * 7 + hrv_b)
    assert ha["state"] == hb["state"] and abs(ha["points"] - hb["points"]) < 1e-6
