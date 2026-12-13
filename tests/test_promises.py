# SPDX-License-Identifier: MIT
"""Additional reference regressions on random made-up data.

Each test name starts with the promise's number (S1 ... S4 for the scores, N1 ... N7 for the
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
                if key == "steps":
                    return sum(1 for h in hist if h.get(key) is not None)
                return sum(1 for h in hist if _valid(h.get(key)))
            # Still learning while no body reading has 3 nights in the 14 days before.
            learning = all(seen(k) < 3 for k in ("resting_hr", "hrv_night", "temp_night"))
            assert r["calibrating"] == learning
            # Activity balance waits for a week of steps, and for yesterday's steps.
            if seen("steps") < 7 or not hist[0].get("steps"):
                assert "activity_balance" not in r["parts"]
            # No overnight reading at all: no Readiness number.
            m = get(d)
            if all(not _valid(m[k]) for k in ("resting_hr", "hrv_night", "temp_night")) and day["sleep"]["score"] is None:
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
