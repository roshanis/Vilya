"""Readiness version 2: HRV and resting heart rate against the person's normal range
(docs/SCORES.md "Normal range"). Synthetic values only."""
import json
import math
import random
import re
import shutil
import subprocess
import types
from datetime import date, datetime, timedelta
from pathlib import Path

import pytest

import build_dashboard as B
import scores as S
import store

REPO = Path(__file__).resolve().parent.parent
D = date(2026, 9, 30)


def nights(today, recent, base):
    """The 35-element list normal_range reads: today, the 6 nights before, then the 28 baseline nights."""
    recent, base = list(recent), list(base)
    assert len(recent) == 6 and len(base) == 28
    return [today] + recent + base


RHR_BASE = [52, 56] * 14
HRV_BASE = [40, 50] * 14


def rhr_example():
    return S.normal_range("resting_hr", nights(57, [56, 58, 57, 56, 58, 57], RHR_BASE))


def hrv_example():
    return S.normal_range("hrv", nights(36, [35, 38, 37, 34, 36, 35], HRV_BASE))


def _status_at(kind, base, m7_target):
    """A status whose 7-night average is exactly `m7_target` on the working scale: seven equal nights."""
    v = math.exp(m7_target) if kind == "hrv" else m7_target
    return S.normal_range(kind, nights(v, [v] * 6, base))


def _readiness(ranges, today=None, base=None, sleep=80, prev=None):
    today = today if today is not None else {"resting_hr": 55, "hrv_night": 45, "temp_night": 36.0}
    base = base if base is not None else {"resting_hr": 54, "hrv_night": 45, "temp_night": 36.0, "steps": 8000,
                                          "nights": 14}
    return S.readiness_score(today, base, sleep, prev, ranges)


# 1 -------------------------------------------------------------------------- worked examples

def test_worked_example_resting_hr_above():
    r = rhr_example()
    assert r["state"] == "above" and r["recent_nights"] == 7 and r["baseline_nights"] == 28
    assert r["mean"] == 54.0
    assert r["sd"] == pytest.approx(2.036700308869262, abs=1e-9)
    assert r["half"] == pytest.approx(1.018350154434631, abs=1e-9)
    assert r["low"] == pytest.approx(54.0 - 1.018350154434631, abs=1e-9)
    assert r["high"] == pytest.approx(54.0 + 1.018350154434631, abs=1e-9)
    assert r["avg7"] == r["m7"] == 57.0
    assert r["points"] == pytest.approx(61.0812, abs=1e-4)
    out = _readiness({"hrv": S.normal_range("hrv", [None]), "resting_hr": r})
    assert out["parts"]["resting_hr"] == 61


def test_worked_example_hrv_below():
    r = hrv_example()
    assert r["state"] == "below"
    assert r["mean"] == pytest.approx(3.800451, abs=1e-6)
    assert r["sd"] == pytest.approx(0.113619, abs=1e-6)
    assert r["half"] == pytest.approx(0.056810, abs=1e-6)
    assert r["low"] == pytest.approx(math.exp(r["mean"] - r["half"]), abs=1e-9)
    assert r["high"] == pytest.approx(math.exp(r["mean"] + r["half"]), abs=1e-9)
    assert (r["low"], r["high"]) == (pytest.approx(42.2516, abs=1e-4), pytest.approx(47.3355, abs=1e-4))
    assert r["avg7"] == pytest.approx(35.8356, abs=1e-4)
    assert r["points"] == pytest.approx(42.0172, abs=1e-4)
    out = _readiness({"hrv": r, "resting_hr": S.normal_range("resting_hr", [None])})
    assert out["parts"]["hrv"] == 42


# 2 -------------------------------------------------------------------------- sample SD

def test_sd_is_the_sample_sd_of_the_daily_values():
    base = [50.0] * 21 + [60.0] + [None] * 6       # 22 valid values
    r = S.normal_range("resting_hr", nights(55, [55] * 6, base))
    xs = [50.0] * 21 + [60.0]
    mean = sum(xs) / len(xs)
    sample = math.sqrt(sum((x - mean) ** 2 for x in xs) / (len(xs) - 1))
    population = math.sqrt(sum((x - mean) ** 2 for x in xs) / len(xs))
    assert abs(sample - population) > 0.04
    assert r["sd"] == pytest.approx(sample, rel=1e-15)
    assert r["half"] == pytest.approx(0.5 * sample, rel=1e-15)


# 3 -------------------------------------------------------------------------- learning thresholds

def test_baseline_needs_21_valid_nights():
    base20 = [54] * 20 + [None] * 8
    base21 = [54] * 21 + [None] * 7
    r20 = S.normal_range("resting_hr", nights(54, [54] * 6, base20))
    r21 = S.normal_range("resting_hr", nights(54, [54] * 6, base21))
    assert (r20["state"], r20["baseline_nights"], r20["points"]) == ("learning", 20, None)
    assert (r21["state"], r21["baseline_nights"]) == ("within", 21)


def test_recent_needs_last_night_and_two_more():
    base = RHR_BASE
    r1 = S.normal_range("resting_hr", nights(54, [54] + [None] * 5, base))
    r2 = S.normal_range("resting_hr", nights(54, [54, None, None, None, None, 54], base))
    assert (r1["state"], r1["recent_nights"]) == ("learning", 2)
    assert (r2["state"], r2["recent_nights"]) == ("within", 3)
    # exactly 21 in the baseline and 3 recent: established
    r3 = S.normal_range("resting_hr", nights(54, [54, 54] + [None] * 4, [54] * 21 + [None] * 7))
    assert r3["state"] == "within"


# 4 -------------------------------------------------------------------------- missing last night

BAD = [None, 0, 0.0, -5, float("nan"), float("inf"), float("-inf"), True]


@pytest.mark.parametrize("bad", BAD, ids=repr)
def test_missing_last_night(bad, monkeypatch):
    real = math

    def guarded_log(x):
        assert isinstance(x, float) and real.isfinite(x) and x > 0, f"log({x!r})"
        return real.log(x)

    monkeypatch.setattr(S, "math", types.SimpleNamespace(log=guarded_log, exp=real.exp, sqrt=real.sqrt,
                                                         isfinite=real.isfinite))
    for kind, base in (("hrv", HRV_BASE), ("resting_hr", RHR_BASE)):
        r = S.normal_range(kind, nights(bad, [45] * 6, base))
        assert r["state"] == "missing" and r["points"] is None and r["recent_nights"] == 6
        assert S.range_text(kind, r) is None
    ranges = {k: S.normal_range(k, nights(bad, [45] * 6, b)) for k, b in (("hrv", HRV_BASE),
                                                                          ("resting_hr", RHR_BASE))}
    out = _readiness(ranges, today={"resting_hr": bad, "hrv_night": bad, "temp_night": 36.0})
    assert "hrv" not in out["parts"] and "resting_hr" not in out["parts"]
    assert out["ranges"]["hrv"]["method"] is None and out["ranges"]["resting_hr"]["method"] is None


# 5 -------------------------------------------------------------------------- invalid nights inside

@pytest.mark.parametrize("bad", [0, 0.0, float("nan"), -3, None])
def test_invalid_nights_are_not_counted(bad):
    recent = [54] * 6
    base = list(RHR_BASE)
    r = S.normal_range("resting_hr", nights(54, recent, base))
    recent[2] = bad
    base[5] = bad
    r2 = S.normal_range("resting_hr", nights(54, recent, base))
    assert r2["recent_nights"] == r["recent_nights"] - 1
    assert r2["baseline_nights"] == r["baseline_nights"] - 1
    assert math.isfinite(r2["mean"]) and math.isfinite(r2["sd"])


# 6 -------------------------------------------------------------------------- window boundaries

def test_window_boundaries():
    base = [50, 52, 54, 56] * 7
    plain = [54] + [54] * 6 + base
    ref = S.normal_range("resting_hr", plain)

    def with_value(i, v):
        xs = list(plain) + [None] * max(0, i + 1 - len(plain))
        xs[i] = v
        return S.normal_range("resting_hr", xs)

    r6 = with_value(6, 60)
    assert r6["m7"] != ref["m7"] and r6["mean"] == ref["mean"]
    r7 = with_value(7, 60)
    assert r7["m7"] == ref["m7"] and r7["mean"] != ref["mean"]
    r34 = with_value(34, 60)
    assert r34["mean"] != ref["mean"]
    r35 = with_value(35, 60)
    assert r35 == ref
    assert S.normal_range("resting_hr", plain + [99, 1, 2] * 10) == ref
    short = S.normal_range("resting_hr", plain[:30])
    assert short["baseline_nights"] == 23 and short["recent_nights"] == 7


# 7 -------------------------------------------------------------------------- daily reads the right days

def test_daily_reads_exactly_the_35_days():
    seen = []

    def metrics_for(d):
        seen.append(d)
        return {"date": d.isoformat(), "steps": 8000, "distance_m": None, "active_hours": 5,
                "resting_hr": 54, "hrv_night": 45.0, "temp_night": 36.0, "spo2_night": None,
                "stress_day": None, "sleep": None}

    r = S.daily(metrics_for, D)
    assert seen == [D - timedelta(days=i) for i in range(35)]
    assert all(x <= D for x in seen)
    assert r["readiness"]["ranges"]["hrv"]["state"] == "within"
    assert r["readiness"]["ranges"]["resting_hr"]["state"] == "within"
    seen.clear()
    S.daily(metrics_for, D, lookback=40)
    assert seen == [D - timedelta(days=i) for i in range(41)]


# 8 -------------------------------------------------------------------------- floors

def test_floor_when_the_baseline_does_not_vary():
    h = S.normal_range("hrv", nights(45, [45] * 6, [45] * 28))
    r = S.normal_range("resting_hr", nights(54, [54] * 6, [54] * 28))
    assert h["sd"] < 1e-12 and h["half"] == 0.03 and h["state"] == "within"   # ln(45) need not sum exactly
    assert r["sd"] == 0.0 and r["half"] == 1.0 and r["state"] == "within"


def test_floor_is_not_used_when_half_an_sd_is_wider():
    r = S.normal_range("resting_hr", nights(54, [54] * 6, [53, 55] * 14))   # sd 1.018..., 0.5 sd 0.509
    assert r["half"] == 1.0
    r = S.normal_range("resting_hr", nights(54, [54] * 6, [51.9, 56.1] * 14))   # 0.5 sd just above 1
    assert r["half"] == 0.5 * r["sd"] and 1.0 < r["half"] < 1.1
    h = S.normal_range("hrv", nights(45, [45] * 6, [44, 46] * 14))   # 0.5 sd of ln under 0.03
    assert h["half"] == 0.03
    h = S.normal_range("hrv", nights(45, [45] * 6, HRV_BASE))         # 0.5 sd of ln above 0.03
    assert h["half"] == 0.5 * h["sd"] and h["half"] > 0.03


# 9 -------------------------------------------------------------------------- edges

def test_on_the_edge_is_within():
    # integers, so the sums are exact: base mean 54, sd 0 -> half = floor 1.0, band 53..55
    r = S.normal_range("resting_hr", nights(55, [55] * 6, [54] * 28))
    assert (r["m7"], r["high"], r["state"], r["points"]) == (55.0, 55.0, "within", 100.0)
    r = S.normal_range("resting_hr", nights(53, [53] * 6, [54] * 28))
    assert (r["m7"], r["low"], r["state"], r["points"]) == (53.0, 53.0, "within", 100.0)


def test_just_past_the_edge():
    # the formula at m7 one ulp below low
    status = S.normal_range("hrv", nights(45, [45] * 6, [math.exp(3.8)] * 28))
    assert status["half"] == 0.03
    lo = status["mean"] - status["half"]
    m7 = math.nextafter(lo, -math.inf)
    pts = S._clamp(100.0 - S.RANGE_SLOPE * ((lo - m7) / status["half"]))
    assert m7 < lo and 99.99 < pts < 100.0


# 10 ------------------------------------------------------------------------- slope and clamp

def test_slope_and_clamp_resting_hr_exact():
    # base all 54 -> half 1.0, band 53..55; whole bpm steps are whole half-widths
    for m7, want in ((56, 80.0), (57, 60.0), (59, 20.0), (60, 0.0), (61, 0.0), (104, 0.0)):
        r = S.normal_range("resting_hr", nights(m7, [m7] * 6, [54] * 28))
        assert (r["state"], r["points"]) == ("above", want), m7
        assert isinstance(r["points"], float)


def test_slope_and_clamp_hrv():
    base = HRV_BASE
    ref = S.normal_range("hrv", nights(45, [45] * 6, base))
    lo, half = ref["mean"] - ref["half"], ref["half"]
    for k, want in ((1, 80.0), (2.5, 50.0), (5, 0.0), (50, 0.0)):
        m7 = lo - k * half
        assert S._clamp(100.0 - S.RANGE_SLOPE * ((lo - m7) / half)) == pytest.approx(want, abs=1e-9)
    # and through normal_range itself: seven nights at exp(lo - k * half)
    for k, want in ((1, 80.0), (2.5, 50.0), (5, 0.0), (50, 0.0)):
        v = math.exp(ref["mean"] - ref["half"] - k * ref["half"])
        r = S.normal_range("hrv", nights(v, [v] * 6, base))
        assert r["state"] == "below" and r["points"] == pytest.approx(want, abs=1e-6)
        assert 0.0 <= r["points"] <= 100.0


# 11 ------------------------------------------------------------------------- not penalised

def test_high_hrv_and_slightly_low_resting_hr_get_full_points():
    h = S.normal_range("hrv", nights(70, [70] * 6, HRV_BASE))
    r_slight = S.normal_range("resting_hr", nights(51.5, [51.5] * 6, [54] * 28))
    r_deep = S.normal_range("resting_hr", nights(45, [45] * 6, RHR_BASE))
    assert (h["state"], h["points"]) == ("above", 100.0)
    assert (r_slight["state"], r_slight["points"]) == ("below", 100.0)
    assert r_deep["state"] == "below" and 0.0 < r_deep["points"] < 100.0
    assert isinstance(h["points"], float) and isinstance(r_slight["points"], float) and isinstance(r_deep["points"], float)


# 12 ------------------------------------------------------------------------- monotone

def test_points_never_rise_as_hrv_falls_or_resting_hr_rises():
    hb = [40, 44, 47, 50] * 7
    ref = S.normal_range("hrv", nights(45, [45] * 6, hb))
    lo, hi, half = ref["mean"] - ref["half"], ref["mean"] + ref["half"], ref["half"]
    prev = None
    for k in range(201):
        m7 = (hi + 2 * half) - k * ((hi + 2 * half) - (lo - 6 * half)) / 200
        v = math.exp(m7)
        p = S.normal_range("hrv", nights(v, [v] * 6, hb))["points"]
        assert isinstance(p, float) and 0.0 <= p <= 100.0
        assert prev is None or p <= prev + 1e-12
        prev = p
    rb = [50, 53, 55, 58] * 7
    ref = S.normal_range("resting_hr", nights(54, [54] * 6, rb))
    lo, hi, half = ref["mean"] - ref["half"], ref["mean"] + ref["half"], ref["half"]
    prev = None
    for k in range(201):
        m7 = (lo - 2 * half) + k * ((hi + 6 * half) - (lo - 2 * half)) / 200
        p = S.normal_range("resting_hr", nights(m7, [m7] * 6, rb))["points"]
        assert isinstance(p, float) and 0.0 <= p <= 100.0
        assert prev is None or p <= prev + 1e-12
        prev = p


# 13 ------------------------------------------------------------------------- fallback

def test_one_established_one_learning():
    hrv = hrv_example()
    rhr = S.normal_range("resting_hr", nights(58, [56] * 6, [54] * 12 + [None] * 16))
    assert rhr["state"] == "learning"
    today = {"resting_hr": 58, "hrv_night": 36, "temp_night": 36.0}
    base = {"resting_hr": 54.0, "hrv_night": 45.0, "temp_night": 36.0, "steps": 8000, "nights": 14}
    v1 = S.readiness_score(today, base, 80, None)
    out = S.readiness_score(today, base, 80, None, {"hrv": hrv, "resting_hr": rhr})
    assert out["parts"]["hrv"] == round(hrv["points"]) == 42
    assert out["parts"]["resting_hr"] == v1["parts"]["resting_hr"] == round(S._clamp(85 + (58 - 54.0) * -1 / 3 * 15))
    assert out["ranges"]["hrv"]["method"] == "normal_range"
    assert out["ranges"]["resting_hr"]["method"] == "14_day"
    assert list(out["ranges"]["hrv"]) == ["state", "method", "recent_nights", "baseline_nights", "avg7", "low",
                                          "high", "points", "m7", "mean", "sd", "half"]
    # learning without a 14-day baseline: no part, no method
    out = S.readiness_score(today, {**base, "resting_hr": None}, 80, None, {"hrv": hrv, "resting_hr": rhr})
    assert "resting_hr" not in out["parts"] and out["ranges"]["resting_hr"]["method"] is None


# 14 ------------------------------------------------------------------------- ranges=None is version 1

def test_without_ranges_the_result_is_version_1():
    base = {"resting_hr": 55, "hrv_night": 50, "temp_night": 35.0, "steps": 8000}
    good = S.readiness_score({"resting_hr": 54, "hrv_night": 52, "temp_night": 35.1}, base, 85, 8000)
    assert good == {"score": 92, "parts": {"resting_hr": 90, "hrv": 91, "temperature": 100, "sleep": 85,
                                           "activity_balance": 100}, "calibrating": False, "nights": 0}
    bad = S.readiness_score({"resting_hr": 63, "hrv_night": 35, "temp_night": 35.9}, base, 60, 8000)
    assert bad == {"score": 48, "parts": {"resting_hr": 45, "hrv": 40, "temperature": 13, "sleep": 60,
                                          "activity_balance": 100}, "calibrating": False, "nights": 0}
    r = S.readiness_score({"resting_hr": 50, "hrv_night": 60, "temp_night": 36.0}, S.baseline([]), 80, None)
    assert r == {"score": 80, "parts": {"sleep": 80}, "calibrating": True, "nights": 0}
    assert "ranges" not in r


# 15 ------------------------------------------------------------------------- calibrating invariant

def test_calibrating_is_never_true_with_an_established_range():
    rng = random.Random(20261117)
    established = 0
    for _ in range(2000):
        p_hr, p_hrv = rng.uniform(0.3, 1.0), rng.uniform(0.3, 1.0)
        mask_hr = [rng.random() < p_hr for _ in range(35)]
        mask_hrv = [rng.random() < p_hrv for _ in range(35)]

        def metrics_for(d, mask_hr=mask_hr, mask_hrv=mask_hrv):
            i = (D - d).days
            return {"date": d.isoformat(), "steps": None, "distance_m": None, "active_hours": None,
                    "resting_hr": 50 + i % 7 if 0 <= i < 35 and mask_hr[i] else None,
                    "hrv_night": 40.0 + i % 9 if 0 <= i < 35 and mask_hrv[i] else None,
                    "temp_night": None, "spo2_night": None, "stress_day": None, "sleep": None}

        r = S.daily(metrics_for, D)["readiness"]
        if any(r["ranges"][k]["state"] in S.ESTABLISHED for k in ("hrv", "resting_hr")):
            established += 1
            assert r["calibrating"] is False
    assert established > 300


# 16 ------------------------------------------------------------------------- insights

def _ins(readiness, body_signals=False):
    return S.insights({"sleep": {"score": None, "parts": {}}, "readiness": readiness,
                       "activity": {"score": None, "parts": {}}, "metrics": {"steps": None}, "sleep_raw": None},
                      body_signals=body_signals)


def _state(st):
    return {"state": st}


def test_insight_sentences():
    base = {"score": 72, "parts": {"resting_hr": 61, "hrv": 42, "sleep": 80}, "calibrating": False, "nights": 14}
    both = _ins({**base, "ranges": {"hrv": _state("below"), "resting_hr": _state("above")}})["readiness"]
    assert both == ("Fair: normal day, don't overreach. Your 7-night HRV average is below your normal range, "
                    "and your resting heart rate average is above it.")
    hrv = _ins({**base, "ranges": {"hrv": _state("below"), "resting_hr": _state("within")}})["readiness"]
    assert hrv == "Fair: normal day, don't overreach. Your 7-night HRV average is below your normal range."
    rhr = _ins({**base, "ranges": {"hrv": _state("learning"), "resting_hr": _state("above")}})["readiness"]
    assert rhr == "Fair: normal day, don't overreach. Your 7-night resting heart rate average is above your normal range."
    v1 = _ins(base)["readiness"]
    assert v1 == "Fair: normal day, don't overreach. Weakest contributor: HRV balance (42)."
    for h, r in (("within", "within"), ("learning", "learning"), ("above", "below"), ("missing", "missing")):
        assert _ins({**base, "ranges": {"hrv": _state(h), "resting_hr": _state(r)}})["readiness"] == v1
    # calibrating and "not recorded" keep their place before the flagged sentence
    cal = _ins({**base, "calibrating": True, "nights": 1, "ranges": {"hrv": _state("below"),
                                                                     "resting_hr": _state("above")}})
    assert "Calibrating" in cal["readiness"] and "normal range" not in cal["readiness"]
    none = _ins({**base, "parts": {"sleep": 80}, "ranges": {"hrv": _state("below"), "resting_hr": _state("above")}})
    assert none["readiness"].endswith("Resting HR and HRV weren't recorded last night.")


def test_a_flagged_day_never_says_good_to_go():
    # In the studies a 7-night average outside the range is the signal to go easy, so a flagged day
    # at 85 or more says "Go steady today: ..." (no band word), never "Good to go." (D5 in docs/SCORES.md).
    assert S.READINESS_CAPPED == "Go steady today: normal day, don't overreach."
    high = {"score": 96, "parts": {"resting_hr": 100, "hrv": 81, "sleep": 99}, "calibrating": False, "nights": 14}
    for h, r, tail in (("below", "within", " Your 7-night HRV average is below your normal range."),
                       ("within", "above", " Your 7-night resting heart rate average is above your normal range."),
                       ("below", "above", " Your 7-night HRV average is below your normal range, and your resting"
                                          " heart rate average is above it.")):
        line = _ins({**high, "ranges": {"hrv": _state(h), "resting_hr": _state(r)}})["readiness"]
        assert line == "Go steady today: normal day, don't overreach." + tail
    # Below 70 it still says "Take it a bit easier today."; unflagged 85+ still says "Good to go."
    low = _ins({**high, "score": 60, "ranges": {"hrv": _state("below"), "resting_hr": _state("within")}})
    assert low["readiness"].startswith("Take it a bit easier today. Your 7-night HRV")
    for h, r in (("within", "within"), ("above", "below"), ("learning", "missing")):
        line = _ins({**high, "ranges": {"hrv": _state(h), "resting_hr": _state(r)}})["readiness"]
        assert line.startswith("Good to go. Weakest contributor:")
    # The capped sentence never uses a band word ("Good", "Fair", "Low"), so it never contradicts the
    # band label beside the score.
    for word in ("Good", "Fair", "Low", "Optimal"):
        assert word not in S.READINESS_CAPPED


def test_the_morning_notes_body_rule_caps_readiness_too():
    # The note's body rule (resting HR 5 bpm and skin temperature 0.5 C above usual) says "take today a
    # bit easier", so Readiness never says "Good to go." that day either (D9 in docs/SCORES.md).
    high = {"score": 96, "parts": {"resting_hr": 100, "hrv": 92, "sleep": 99}, "calibrating": False, "nights": 14,
            "ranges": {"hrv": _state("within"), "resting_hr": _state("within")}}
    assert _ins(high)["readiness"] == "Good to go. Weakest contributor: HRV balance (92)."
    assert _ins(high, body_signals=True)["readiness"] == ("Go steady today: normal day, don't overreach. "
                                                           "Weakest contributor: HRV balance (92).")
    assert _ins({**high, "score": 80}, body_signals=True)["readiness"].startswith("Fair: normal day")
    assert _ins({**high, "score": 60}, body_signals=True)["readiness"].startswith("Take it a bit easier today.")
    assert _ins({**high, "ranges": {"hrv": _state("below"), "resting_hr": _state("within")}}, body_signals=True)[
        "readiness"] == "Go steady today: normal day, don't overreach. Your 7-night HRV average is below your normal range."


def test_no_flagged_day_in_the_golden_scenarios_says_good_to_go():
    import sys
    sys.path.insert(0, str(REPO / "tools"))
    import make_scores_golden
    files = make_scores_golden.make_all()
    flagged_days = body_days = 0
    for name in ("demo.json", "handmade.json", "range.json"):
        for day in json.loads(files[name])["days"]:
            rg = day["readiness"].get("ranges") or {}
            flagged = rg.get("hrv", {}).get("state") == "below" or rg.get("resting_hr", {}).get("state") == "above"
            body = day["note"]["bundle"]["facts"]["body_signals"] is True
            flagged_days += flagged
            if body and not flagged and day["readiness"]["score"] >= 85:
                body_days += 1        # the body rule alone caps an 85+ day (range.json, night 6)
                assert day["insights"]["readiness"].startswith(S.READINESS_CAPPED), (name, day["date"])
            if flagged or body:
                assert not day["insights"]["readiness"].startswith("Good to go."), (name, day["date"])
    assert flagged_days >= 10 and body_days >= 1


def test_the_dashboard_passes_the_body_rule_to_readiness(tmp_path):
    # The goldens call scores.insights directly. This runs the real dashboard path (build_data, with
    # _note_body_signals, and today.json) on the range scenario's body-rule day: 2026-09-24 (night 6)
    # scores 85 or more and is not flagged, so only the note's body rule caps its line.
    import sys
    sys.path.insert(0, str(REPO / "tools"))
    import make_scores_golden as G
    db = G.build_range(tmp_path / "range.db", G.RANGE_TODAY)
    day = date(2026, 9, 24)
    assert B._note_body_signals(db, day) is True
    data = B.build_data(db, G.RANGE_TODAY, days=10, link_csv=False,
                        now=datetime.combine(G.RANGE_TODAY, datetime.min.time()) + timedelta(hours=8))
    entry = next(d for d in data["days"] if str(d["date"]) == day.isoformat())
    rg = entry["readiness"]["ranges"]
    assert entry["readiness"]["score"] >= 85
    assert rg["hrv"]["state"] != "below" and rg["resting_hr"]["state"] != "above"
    assert entry["insights"]["readiness"].startswith(S.READINESS_CAPPED)
    today = next(d for d in B.today_payload(data)["days"] if d["date"] == day.isoformat())
    assert today["insights"]["readiness"] == entry["insights"]["readiness"]
    db.close()


# 17 ------------------------------------------------------------------------- the status line

def test_range_text_rows():
    h = {**hrv_example(), "method": "normal_range"}
    assert S.range_text("hrv", h) == "Below your normal range · 7-night average 35.8 ms (normal 42.3–47.3)"
    r = {**rhr_example(), "method": "normal_range"}
    assert S.range_text("resting_hr", r) == ("Slightly above your normal range · 7-night average 57.0 bpm "
                                             "(normal 53.0–55.0)")
    w = {**S.normal_range("resting_hr", nights(54, [54] * 6, RHR_BASE)), "method": "normal_range"}
    assert S.range_text("resting_hr", w).startswith("Within your normal range · 7-night average 54.0 bpm")
    until = " Until then this compares last night with your 14-day average."
    learn = {"state": "learning", "method": "14_day", "recent_nights": 7, "baseline_nights": 12}
    assert S.range_text("hrv", learn) == "Learning your normal range: 19 of 28 nights." + until
    assert S.range_text("hrv", {**learn, "baseline_nights": 25, "recent_nights": 2}) == (
        "Needs 3 of the last 7 nights for a 7-night average (2 so far)." + until)
    assert S.range_text("hrv", {**learn, "baseline_nights": 3, "recent_nights": 1}) == (
        "Learning your normal range: 4 of 28 nights." + until)        # both short: the longer wait
    assert S.range_text("resting_hr", {**learn, "method": None}) == "Learning your normal range: 19 of 28 nights."
    # the first week: no baseline night yet, but the count still moves every morning
    assert S.range_text("hrv", {**learn, "recent_nights": 5, "baseline_nights": 0}) == (
        "Learning your normal range: 5 of 28 nights." + until)
    assert S.range_text("hrv", {"state": "missing", "method": None, "recent_nights": 0, "baseline_nights": 30}) is None
    assert S.range_text("hrv", None) is None


def test_range_text_never_shows_a_below_or_above_average_on_its_edge():
    def text(kind, st, avg7, low, high):
        return S.range_text(kind, {"state": st, "method": "normal_range", "avg7": avg7, "low": low, "high": high})
    # nearest rounding, when the two print differently
    assert text("hrv", "below", 35.84, 42.2534, 47.34).endswith("average 35.8 ms (normal 42.3–47.3)")
    # they would print alike: the edge moves towards the inside of the range ...
    assert text("resting_hr", "below", 54.66, 54.71, 56.8).endswith("average 54.7 bpm (normal 54.8–56.8)")
    assert text("hrv", "above", 47.28, 42.5, 47.27).endswith("average 47.3 ms (normal 42.5–47.2)")
    # ... and when the edge is already that number, the average moves away from the range
    assert text("resting_hr", "above", 55.02, 53.0, 55.0).endswith("average 55.1 bpm (normal 53.0–55.0)")
    assert text("hrv", "below", 42.47, 42.4958, 47.34).endswith("average 42.4 ms (normal 42.5–47.3)")
    # within: nearest rounding always keeps the average inside the printed range
    assert text("hrv", "within", 42.26, 42.2534, 47.34).endswith("average 42.3 ms (normal 42.3–47.3)")
    assert S._tenth(42.3, -1) == "42.3" and S._tenth(42.26, -1) == "42.2" and S._tenth(42.21, +1) == "42.3"
    # property: a Below or Above line never prints the average on or inside its edge
    import random
    rnd = random.Random(5)
    for _ in range(20000):
        low = rnd.uniform(20, 80)
        high = low + rnd.uniform(0.01, 10)
        for st, avg7 in (("below", low - rnd.uniform(1e-9, 0.2)), ("above", high + rnd.uniform(1e-9, 0.2))):
            t = text("hrv", st, avg7, low, high)
            a, lo, hi = (float(x) for x in re.match(r".* average (\S+) ms \(normal (\S+)–(\S+)\)", t).groups())
            assert (a < lo) if st == "below" else (a > hi), t
            assert abs(a - avg7) <= 0.1 + 1e-9 and abs(lo - low) <= 0.1 + 1e-9 and abs(hi - high) <= 0.1 + 1e-9, t


def test_range_text_from_daily():
    def metrics_for(d):
        i = (D - d).days
        return {"date": d.isoformat(), "steps": None, "distance_m": None, "active_hours": None,
                "resting_hr": 54 if i < 10 else None, "hrv_night": 45.0, "temp_night": None, "spo2_night": None,
                "stress_day": None, "sleep": None}
    rg = S.daily(metrics_for, D)["readiness"]["ranges"]
    assert S.range_text("resting_hr", rg["resting_hr"]) == (
        "Learning your normal range: 10 of 28 nights. Until then this compares last night with your 14-day average.")
    assert S.range_text("hrv", rg["hrv"]).startswith("Within your normal range · 7-night average 45.0 ms")


# 18 ------------------------------------------------------------------------- wellness wording

FORBIDDEN = re.compile(r"(?i)\b(ill|illness|sick\w*|infection\w*|diagnos\w*|overtrain\w*|recovered|strain\w*)\b")


def _new_strings():
    texts = [S.range_text(k, {**st, "method": m}) for k in ("hrv", "resting_hr")
             for st, m in ((hrv_example(), "normal_range"), (rhr_example(), "normal_range"),
                           ({"state": "learning", "recent_nights": 2, "baseline_nights": 25}, "14_day"),
                           ({"state": "learning", "recent_nights": 7, "baseline_nights": 2}, None))]
    base = {"score": 72, "parts": {"hrv": 42}, "calibrating": False, "nights": 14}
    for h, r in (("below", "above"), ("below", "within"), ("within", "above")):
        texts.append(_ins({**base, "ranges": {"hrv": _state(h), "resting_hr": _state(r)}})["readiness"])
    tpl = (REPO / "mac" / "dashboard_template.html").read_text()
    texts.append(re.search(r"const READINESS_METHOD = `(.*?)`;", tpl, re.S).group(1))
    texts.append(re.search(r"Readiness compares your 7-night[^<]*", tpl).group(0))
    return texts


def test_new_wording_is_wellness_wording():
    for t in _new_strings():
        assert t and not FORBIDDEN.search(t), t


# the method note, the same words on the Mac and the phone ---------------------------------------

def _plain(html: str) -> str:
    return re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", html)).strip()


def test_method_note_is_the_same_on_the_mac_and_the_phone():
    tpl = (REPO / "mac" / "dashboard_template.html").read_text()
    mac = re.search(r"const READINESS_METHOD = `(.*?)`;", tpl, re.S).group(1)
    paras = [_plain(p) for p in re.findall(r"<p>(.*?)</p>", mac, re.S)]
    assert len(paras) == 2
    swift = (REPO / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "Dashboard.swift").read_text()
    body = re.search(r"public static let readinessMethod: \[String\] = \[(.*?)\n    \]", swift, re.S).group(1)
    body = re.sub(r'"\s*\+\s*"', "", body)                 # "a" + "b" is one paragraph
    phone = re.findall(r'"((?:[^"\\]|\\.)*)"', body)
    assert phone == paras
    for name in ("Plews", "Vesterinen", "Javaloyes", "Nuuttila", "HRV4Training", "not a medical test"):
        assert name in paras[1]
    # a similar approach, not a copy (HRV4Training does not publish its band), and the one way this
    # app departs from the studies is said where people read it
    assert "similar to the approach of the HRV4Training app" in paras[1]
    assert "follows the method" not in paras[1]
    assert ("Unlike the studies, HRV above your range and resting heart rate below it are not counted against you."
            in paras[1])
    assert "never says Good to go: at 85 or more it says Go steady today instead" in paras[0]
    assert "Fair at most" not in paras[0]


# the dashboard data and page ---------------------------------------------------------------------

def _established_db():
    """35+ nights with steady values, then a last week with HRV down and resting HR up."""
    db = store.connect(":memory:")
    for i in range(45):
        d = datetime.combine(D - timedelta(days=i), datetime.min.time())
        rhr = 58 if i < 7 else 52 + (i % 4)
        hrv = 33 if i < 7 else 42 + (i % 5) * 2
        store.upsert_series(db, "hr", [(d + timedelta(hours=2), rhr), (d + timedelta(hours=3), rhr + 6)])
        store.upsert_series(db, "hrv", [(d + timedelta(hours=2), hrv), (d + timedelta(hours=3), hrv)])
    return db


def test_dashboard_data_carries_ranges_and_range_text():
    data = B.build_data(_established_db(), D, days=7, link_csv=False, now=datetime(2026, 9, 30, 12))
    today = data["days"][-1]
    rg = today["readiness"]["ranges"]
    assert rg["hrv"]["state"] == "below" and rg["resting_hr"]["state"] == "above"
    assert today["range_text"]["hrv"].startswith("Below your normal range · 7-night average 33.0 ms")
    assert today["range_text"]["resting_hr"].startswith("Higher than your normal range · 7-night average 61.0 bpm")
    assert today["insights"]["readiness"].endswith(
        "Your 7-night HRV average is below your normal range, and your resting heart rate average is above it.")
    assert today["readiness"]["parts"]["hrv"] == round(rg["hrv"]["points"])
    html = B.render(data)
    assert "How Readiness works" in html and 'class="rangeline"' in html
    # today.json keeps schema 1 and its keys
    tj = B.today_payload(data)
    assert tj["schema"] == 1 and set(tj["days"][-1]) == {"date", "sleep", "readiness", "activity", "calibrating",
                                                         "steps", "asleep_minutes", "sleep_window", "insights"}


def test_range_text_is_escaped_in_the_page(monkeypatch):
    monkeypatch.setattr(S, "range_text", lambda k, st: "<img src=x onerror=alert(1)>")
    data = B.build_data(_established_db(), D, days=2, link_csv=False, now=datetime(2026, 9, 30, 12))
    html = B.render(data)
    assert "<img src=x" not in html                     # < inside the JSON
    tpl = (REPO / "mac" / "dashboard_template.html").read_text()
    assert '<div class="rangeline">${esc(line)}</div>' in tpl


@pytest.mark.skipif(shutil.which("node") is None, reason="needs node to run the page's script")
def test_score_card_draws_the_status_line_under_its_bar(tmp_path):
    """Runs the template's scoreCard in node with a made-up day: each line sits under its own bar,
    is escaped, and only the Readiness card gets the lines and the method note."""
    tpl = (REPO / "mac" / "dashboard_template.html").read_text()
    pick = lambda pat: re.search(pat, tpl, re.S).group(0)  # noqa: E731
    js = "\n".join([
        pick(r"const esc = [^\n]*"),
        pick(r"const PART = \{.*?\};"),
        pick(r"const READINESS_METHOD = `.*?`;"),
        pick(r"function scoreCard\(.*?\n\}"),
        "const band = s => ['Good', 'x']; const gauge = () => ''; const fmt = v => String(v); const C = k => k;",
        "const d = " + json.dumps({
            "date": "2026-09-30", "insights": {"readiness": "r", "sleep": "s"},
            "readiness": {"score": 70, "parts": {"resting_hr": 61, "hrv": 42, "sleep": 80}},
            "sleep": {"score": 80, "parts": {"total": 80}},
            "range_text": {"hrv": "Below <b>", "resting_hr": "Above"}}) + ";",
        "process.stdout.write(JSON.stringify([scoreCard('readiness','Readiness','c',d), scoreCard('sleep','Sleep','c',d)]));",
    ])
    f = tmp_path / "card.js"
    f.write_text(js)
    ready, sleep = json.loads(subprocess.run(["node", str(f)], capture_output=True, text=True, check=True).stdout)
    assert re.search(r"Resting HR</span>.*?<b>61</b></div><div class=\"rangeline\">Above</div>", ready, re.S)
    assert re.search(r"HRV balance</span>.*?<b>42</b></div><div class=\"rangeline\">Below &lt;b&gt;</div>", ready, re.S)
    assert ready.count("rangeline") == 2 and "How Readiness works" in ready
    assert "rangeline" not in sleep and "How Readiness works" not in sleep


# docs/SCORES.md: every study cited in the text is in its References list --------------------------

def test_every_cited_study_is_in_the_references():
    doc = (REPO / "docs" / "SCORES.md").read_text()
    body, refs = doc.split("\n## References\n", 1)
    entries = [line for line in refs.splitlines() if re.match(r"\d+\. ", line)]
    cited = set()
    for author, years in re.findall(r"([A-Z][a-z]+) et al\.,? ((?:\d{4}(?:, )?)+)", body):
        cited |= {(author, y) for y in re.findall(r"\d{4}", years)}
    cited |= {(a, y) for a, y in re.findall(r"([A-Z][a-z]+) \((\d{4})\)", body)}
    assert ("Javaloyes", "2019") in cited and ("Buchheit", "2014") in cited
    for author, year in sorted(cited):
        assert any(e.split(".", 1)[1].lstrip().startswith(author) and year in e for e in entries), (author, year)


def test_scores_md_says_which_choices_are_ours():
    doc = (REPO / "docs" / "SCORES.md").read_text()
    method = doc.split("### Where the method comes from", 1)[1].split("\n## ", 1)[0]
    choices = method.split("Choices made for this project, not taken from a study:", 1)[1]
    for choice in ("leaving the current week out", "last night's value is required", "21 of the 28 nights",
                   "sample SD of the daily values", "log of the firmware's nightly mean",
                   "20 points per half-width", "no penalty for high HRV"):
        assert choice in choices, choice
    # HRV4Training: a similar approach with a 60-day window and an unpublished band, not "the same"
    assert "HRV4Training uses a similar approach" in method and "past 60 days" in method
    assert "applies the same" not in method
    assert "**D5:" in method and '"Good to go."' in method
