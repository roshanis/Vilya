# SPDX-License-Identifier: MIT
"""The promises in docs/PROMISES.md: the checks that need no extra package.

- the saved random months for the phone (Golden/promises.json) match today's Python (an internal check, formerly part of S5);
- fixed examples on both sides of each threshold, with the numbers written out here rather than read
  from the code, so changing a threshold fails a test (S4, N1, N2);
- docs/PROMISES.md lists every promise the tests check.

The random-input checks are in tests/test_promises.py (they need `hypothesis`). Every value is made up.
"""
import re
import subprocess
import sys
from datetime import date, datetime, timedelta
from pathlib import Path

import pytest

import body_drift
import scores
import store

ROOT = Path(__file__).resolve().parent.parent
DAY = date(2026, 11, 30)


def days_before(n_with, key, value, total=34, extra=None):
    """A metrics callable: `key` has `value` on the n_with days just before DAY, nothing else (plus
    `extra` on DAY itself)."""
    rows = {}
    for i in range(1, total + 1):
        d = DAY - timedelta(days=i)
        rows[d] = {"date": d.isoformat(), key: value if i <= n_with else None}
    rows[DAY] = {"date": DAY.isoformat(), **(extra or {})}

    def get(d):
        r = {"date": d.isoformat(), "steps": None, "distance_m": None, "active_hours": None,
             "resting_hr": None, "hrv_night": None, "temp_night": None, "sleep": None}
        r.update(rows.get(d, {}))
        return r
    return get


# ------------------------------------------------------------------ S4 at its thresholds

def test_S4_learning_progress_does_not_pool_signals():
    assert scores.baseline([{"hrv_night": 40}] * 2)["nights"] == 2
    assert scores.baseline([{"temp_night": 35}] * 3)["nights"] == 3
    assert scores.baseline([{"temp_night": 35}, {"hrv_night": 40}, {"resting_hr": 55}])["nights"] == 1


@pytest.mark.parametrize("key", ["resting_hr", "hrv_night", "temp_night"])
def test_S4_learning_ends_at_3_prior_nights_not_before(key):
    value = {"resting_hr": 55.0, "hrv_night": 45.0, "temp_night": 35.2}[key]
    today = {key: value}
    two = scores.daily(days_before(2, key, value, extra=today), DAY)["readiness"]
    three = scores.daily(days_before(3, key, value, extra=today), DAY)["readiness"]
    assert two["calibrating"] is True
    assert three["calibrating"] is False


def test_S4_activity_balance_needs_7_days_of_steps():
    def month(step_days):
        base = days_before(14, "resting_hr", 55.0, extra={"resting_hr": 55.0})

        def get(d):
            r = base(d)
            i = (DAY - d).days
            if 1 <= i <= step_days:
                r["steps"] = 8000
            return r
        return get
    six = scores.daily(month(6), DAY)["readiness"]
    seven = scores.daily(month(7), DAY)["readiness"]
    assert six["score"] is not None and "activity_balance" not in six["parts"]
    assert "activity_balance" in seven["parts"]


def test_S4_no_overnight_reading_no_readiness_number():
    r = scores.daily(days_before(14, "resting_hr", 55.0, extra={"steps": 9000}), DAY)["readiness"]
    assert r["score"] is None


def test_S4_normal_range_needs_21_baseline_nights_and_3_recent():
    def nights(recent, base):
        return [50.0] * recent + [None] * (7 - recent) + [50.0 + (i % 3) for i in range(base)] + [None] * (28 - base)
    assert scores.normal_range("resting_hr", nights(3, 20))["state"] == "learning"
    assert scores.normal_range("resting_hr", nights(2, 21))["state"] == "learning"
    assert scores.normal_range("resting_hr", nights(3, 21))["state"] in ("below", "within", "above")


# ------------------------------------------------------------------ N1, N2 at their thresholds

def run_of(nights):
    """60 steady days, then `nights` with resting heart rate +5 and HRV -10 (two signals off)."""
    def get(d):
        i = (DAY - d).days
        if not 0 <= i < 60:
            return {}
        hit = i < nights
        return {"resting_hr": 55.0 + (5 if hit else 0), "hrv_night": 45.0 - (10 if hit else 0), "temp_night": 35.2}
    return get


def test_N1_two_nights_no_nudge_three_nights_nudge():
    assert body_drift.compute(DAY, run_of(2)) is None
    got = body_drift.compute(DAY, run_of(3))
    assert got["nights"] == 3
    assert "3 nights" in got["headline"]


def test_N1_the_count_stops_at_exactly_14():
    assert body_drift.compute(DAY, run_of(14))["nights"] == 14
    assert body_drift.compute(DAY, run_of(20))["nights"] == 14


def test_N2_doctor_line_from_5_nights_not_at_4():
    assert body_drift.compute(DAY, run_of(4))["doctor_line"] == ""
    assert body_drift.compute(DAY, run_of(5))["doctor_line"] == "If this continues, a chat with your doctor may help."


# ------------------------------------------------------------------ S5 to S10, N7 to N8 (combined list)

def _night(bed, minutes, stage="light"):
    return {"start": bed, "end": bed + timedelta(minutes=minutes), "stages": [(bed, stage, minutes)]}


def test_S5_hand_worked_examples():
    """Worked out by hand from docs/SCORES.md, not by running the code (the phone has the same ones)."""
    # Sleep: 480 min light from midnight = duration 100 (35) + efficiency 100 (15) + deep 0 + REM 0
    # + restfulness 100 (10) + timing 100 (10) = 70.
    assert scores.sleep_score(_night(datetime(2026, 11, 30, 0, 0), 480))["score"] == 70
    # Activity: 5,000 steps = 50 (60 %), 8 active hours = 80 (40 %): 30 + 32 = 62.
    assert scores.activity_score({"steps": 5000, "active_hours": 8})["score"] == 62
    # Readiness: resting HR at usual = 85, HRV 12.5% below usual = 70, equal weights: 77.5 -> 78.
    base = {"resting_hr": 55.0, "hrv_night": 40.0, "temp_night": None, "steps": None, "nights": 3}
    r = scores.readiness_score({"resting_hr": 55.0, "hrv_night": 35.0}, base, None, None)
    assert r["parts"] == {"resting_hr": 85, "hrv": 70} and r["score"] == 78


@pytest.mark.parametrize("bad", [0.0, -5.0, float("inf")])
def test_S6_an_impossible_sample_inside_a_night_never_moves_its_average(bad, tmp_path):
    """Codex review of PR 90: one 0 HRV sample next to a 40 used to make the night's HRV 20. The night's
    HRV, skin temperature and SpO2 are the same with or without impossible samples among the good ones."""
    good = {"hrv": [40.0, 42.0, 38.0], "temp": [35.1, 35.3], "spo2": [96.0, 97.0]}
    at = [datetime(2026, 11, 30, h, 0) for h in (1, 3, 5)]

    def night(path, poison):
        db = store.connect(path)
        for kind, values in good.items():
            rows = list(zip(at, values))
            if poison:
                rows += [(datetime(2026, 11, 30, 2, m), bad) for m in (10, 20)]
            store.upsert_series(db, kind, rows)
        m = store.day_metrics(db, date(2026, 11, 30))
        db.close()
        return m["hrv_night"], m["temp_night"], m["spo2_night"]

    clean = night(tmp_path / "clean.db", False)
    assert clean[0] == 40.0 and abs(clean[1] - 35.2) < 1e-9 and clean[2] == 96.5
    assert night(tmp_path / "poisoned.db", True) == clean


@pytest.mark.parametrize("bad", [0.0, -5.0, float("inf"), float("nan")])
def test_S6_an_impossible_heart_rate_sample_never_moves_the_nights_resting_heart_rate(bad):
    """Antigravity review of PR 90: the Mac's resting heart rate kept an infinite sample (inf > 0).
    The phone (DayMetrics.robustRestingHR) leaves it out; so does the Mac now."""
    assert store._robust_resting_hr([bad]) is None
    assert store._robust_resting_hr([55.0, bad]) == 55.0
    assert store._robust_resting_hr([bad, 54.0, 55.0, 57.0, bad]) == 55.0


@pytest.mark.parametrize("bad", [0.0, -5.0, float("inf"), float("nan")])
def test_S6_an_impossible_reading_never_moves_your_usual(bad):
    hist = [{"resting_hr": bad}] + [{"resting_hr": 55.0}] * 3
    b = scores.baseline(hist)
    assert b["resting_hr"] == 55.0 and b["nights"] == 3
    all_bad = scores.baseline([{"resting_hr": bad, "hrv_night": bad, "temp_night": bad}] * 14)
    r = scores.readiness_score({"resting_hr": 55.0, "hrv_night": 40.0, "temp_night": 35.0}, all_bad, None, None)
    assert r["calibrating"] is True


def test_S7_a_later_day_is_never_read():
    seen = []

    def get(d):
        seen.append(d)
        return {"date": d.isoformat(), "steps": 8000, "distance_m": None, "active_hours": 5,
                "resting_hr": 55.0, "hrv_night": 40.0, "temp_night": 35.0, "sleep": None}
    scores.daily(get, DAY)
    body_drift.compute(DAY, get)
    assert seen and max(seen) <= DAY


def test_S8_unknown_minutes_never_count_in_a_mixed_night():
    bed = datetime(2026, 11, 29, 23, 0)
    clean = {"start": bed, "end": bed + timedelta(minutes=240),
             "stages": [(bed, "light", 150), (bed + timedelta(minutes=150), "deep", 45),
                        (bed + timedelta(minutes=195), "rem", 45)]}
    mixed = {**clean, "stages": clean["stages"] + [(bed + timedelta(minutes=240), "0x05", 120)]}
    assert scores.sleep_score(mixed)["parts"]["total"] == scores.sleep_score(clean)["parts"]["total"]
    assert scores.sleep_score(_night(bed, 420, "stage_9"))["score"] is None


def test_S8_explain_the_full_sleep_window_without_calling_unreadable_time_awake():
    bed = datetime(2026, 11, 30)
    def insight(raw):
        daily = scores.daily(days_before(0, "steps", None, extra={"sleep": raw}), DAY)
        return scores.insights({**daily, "sleep_raw": raw})["sleep"]

    partial = {"start": bed, "end": bed + timedelta(minutes=480),
               "stages": [(bed + timedelta(minutes=m), s, n) for m, s, n in
                          [(0, "light", 210), (210, "deep", 75), (285, "rem", 75), (360, "0x05", 120)]]}
    assert scores.sleep_score(partial)["parts"]["efficiency"] == 25
    line = insight(partial)
    assert "low sleep efficiency" in line and "awake" not in line
    assert "full time in bed, including unreadable minutes" in line
    assert "unreadable" in insight(_night(bed, 480, "0x05"))
    assert insight(None).startswith("No sleep recorded.")


@pytest.mark.parametrize("usual", [25.0, 80.0])
def test_S10_learning_hrv_uses_percentage_change(usual):
    for factor, expected in [(0.1, 0), (0.8, 61), (0.85, 67), (1, 85), (1.125, 100), (1.5, 100)]:
        read = days_before(3, "hrv_night", usual, extra={"hrv_night": usual * factor})
        result = scores.daily(read, DAY)["readiness"]
        assert result["ranges"]["hrv"]["method"] == "14_day"
        assert result["parts"] == {"hrv": expected} and result["score"] == expected


def test_S10_compared_only_with_you():
    # Resting heart rate: a 45 bpm person and a 72 bpm person, at their usual and 5 bpm above it.
    low = [45.0 + (i % 5 - 2) for i in range(28)]
    high = [72.0 + (i % 5 - 2) for i in range(28)]
    for delta in (0.0, 5.0):
        a = scores.normal_range("resting_hr", [45.0 + delta] * 7 + low)
        b = scores.normal_range("resting_hr", [72.0 + delta] * 7 + high)
        assert a["state"] == b["state"] and abs(a["points"] - b["points"]) < 1e-9
    # HRV: 25 ms and 80 ms people at 85 % and 100 % of their own usual.
    lo_hrv = [25.0 * (0.9 + 0.05 * (i % 5)) for i in range(28)]
    hi_hrv = [80.0 * (0.9 + 0.05 * (i % 5)) for i in range(28)]
    for mult in (0.85, 1.0):
        a = scores.normal_range("hrv", [25.0 * mult] * 7 + lo_hrv)
        b = scores.normal_range("hrv", [80.0 * mult] * 7 + hi_hrv)
        assert a["state"] == b["state"] and abs(a["points"] - b["points"]) < 1e-6
    # Skin temperature: 0.4 C above your own usual scores the same at 35.0 and 36.2 C.
    def temp_part(usual):
        base = {"resting_hr": 55.0, "hrv_night": 50.0, "temp_night": usual, "steps": 8000.0, "nights": 14}
        return scores.readiness_score({"resting_hr": 55.0, "hrv_night": 50.0, "temp_night": usual + 0.4},
                                      base, 85, 8000)["parts"]["temperature"]
    assert temp_part(35.0) == temp_part(36.2)
    # Sleep timing: an early sleeper, a night owl and a day sleeper each get full marks on their own schedule.
    on_time = []
    for bed_h in (21, 2, 9):
        nights = []
        for i in range(29):
            d = DAY - timedelta(days=28 - i)
            bed = datetime(d.year, d.month, d.day, bed_h) - (timedelta(days=1) if bed_h >= 18 else timedelta())
            nights.append(_night(bed, 460))
        usual = scores.usual_sleep_midpoint(nights[:28])
        on_time.append(scores.sleep_score(nights[28], usual_midpoint=usual)["parts"]["timing"])
    assert on_time == [100, 100, 100]


@pytest.mark.parametrize("spiked", ["resting_hr", "hrv_night", "temp_night"])
def test_N7_one_spiked_reading_with_the_others_steady_never_nudges(spiked):
    far = {"resting_hr": 75.0, "hrv_night": 15.0, "temp_night": 37.5}

    def get(d):
        i = (DAY - d).days
        if not 0 <= i < 60:
            return {}
        row = {"resting_hr": 55.0, "hrv_night": 50.0, "temp_night": 35.2}
        if i < 5:
            row[spiked] = far[spiked]
        return row
    assert body_drift.compute(DAY, get) is None


@pytest.mark.parametrize("hr,hrv,temp,off", [
    (57.99, 34.0, 35.0, False), (58.0, 34.0, 35.0, True), (58.01, 34.0, 35.0, True),     # +3 bpm
    (60.0, 34.01, 35.0, False), (60.0, 34.0, 35.0, True), (60.0, 33.99, 35.0, True),     # -15 % of 40 ms
    (60.0, 40.0, 35.29, False), (60.0, 40.0, 35.3, True), (60.0, 40.0, 35.31, True),     # +0.3 C
])
def test_N8_exactly_on_the_limit_counts(hr, hrv, temp, off):
    """Usual: 55 bpm, 40 ms, 35.0 C. Three nights of the values given; each row has exactly one more
    signal than the first one (resting heart rate 60 = +5) off, so the nudge shows only when the
    signal under test counts."""
    def get(d):
        i = (DAY - d).days
        if not 0 <= i < 60:
            return {}
        if i < 3:
            return {"resting_hr": hr, "hrv_night": hrv, "temp_night": temp}
        return {"resting_hr": 55.0, "hrv_night": 40.0, "temp_night": 35.0}
    assert (body_drift.compute(DAY, get) is not None) == off


@pytest.mark.parametrize("signal,usual,value,off", [
    # 15 % lower HRV where usual * 0.85 is not exact in binary (26 * 0.85 = 22.099999...).
    ("hrv_night", 26.0, 22.11, False), ("hrv_night", 26.0, 22.1, True), ("hrv_night", 26.0, 22.09, True),
    ("hrv_night", 33.0, 28.06, False), ("hrv_night", 33.0, 28.05, True),
    ("hrv_night", 47.0, 39.96, False), ("hrv_night", 47.0, 39.95, True),
    # 0.3 C warmer from usuals where the sum is not exact (36.1 + 0.3 = 36.400000000000006).
    ("temp_night", 36.1, 36.39, False), ("temp_night", 36.1, 36.4, True),
    ("temp_night", 34.7, 34.99, False), ("temp_night", 34.7, 35.0, True),
    ("temp_night", 33.3, 33.59, False), ("temp_night", 33.3, 33.6, True),
    # 3 bpm higher from a usual with a fraction.
    ("resting_hr", 55.5, 58.49, False), ("resting_hr", 55.5, 58.5, True),
    ("resting_hr", 61.1, 64.09, False), ("resting_hr", 61.1, 64.1, True),
])
def test_N8_exactly_on_the_limit_counts_for_any_usual(signal, usual, value, off):
    """The usual of `signal` is `usual`; on three nights it reads `value` and one other signal is clearly
    off, so the nudge shows only when `value` counts as off. Values are written to 0.01, as the app keeps them."""
    others = {"resting_hr": 55.0, "hrv_night": 40.0, "temp_night": 35.0}
    second = "temp_night" if signal != "temp_night" else "resting_hr"
    far = {"resting_hr": 62.0, "temp_night": 36.0}

    def get(d):
        i = (DAY - d).days
        if not 0 <= i < 60:
            return {}
        row = {**others, signal: usual}
        if i < 3:
            row[signal] = value
            row[second] = far[second]
        return row
    assert (body_drift.compute(DAY, get) is not None) == off


# ------------------------------------------------------------------ S12 (part 4, 2026-12-14)

def _nudge_beside_high_readiness(day):
    """18 usual nights (55 bpm, 40 ms, 35.0 C) on days 10 to 27 back, so the normal range is still
    learning, then 3 nights at 58 bpm, 40 ms and 35.3 C: Readiness 85 and the nudge (heart rate and
    temperature). Before the fix the Readiness line said "Good to go." beside "Consider extra rest today"."""
    def get(d):
        back = (day - d).days
        if back < 3:
            v = (58.0, 40.0, 35.3)
        elif 10 <= back <= 27:
            v = (55.0, 40.0, 35.0)
        else:
            v = (None, None, None)
        return {"date": d, "sleep": None, "resting_hr": v[0], "hrv_night": v[1], "temp_night": v[2],
                "steps": 8000, "active_hours": 6}
    return get


def test_S12_the_nudge_never_sits_beside_good_to_go():
    import build_dashboard
    day = date(2026, 11, 30)
    get = _nudge_beside_high_readiness(day)
    r = scores.daily(get, day)
    assert r["readiness"]["score"] == 85
    assert body_drift.compute(day, get) is not None
    assert scores.insights({**r, "sleep_raw": None})["readiness"].startswith("Good to go.")  # the old clash
    # No database: the note's own body rule reads as off, so the nudge alone caps the line.
    capped = build_dashboard._ease_off(None, day, get)
    assert capped is True
    line = scores.insights({**r, "sleep_raw": None}, body_signals=capped)["readiness"]
    assert not line.startswith("Good to go.")


def test_S6_the_note_body_rule_leaves_out_impossible_temperatures(tmp_path):
    """Antigravity's review of PR 90: the note averaged a 0 C sample into the night (35.4 and 0 -> 17.7)."""
    import note_facts
    db = store.connect(tmp_path / "t.db")
    start, end = datetime(2026, 11, 30, 0, 0), datetime(2026, 11, 30, 7, 0)
    store.upsert_series(db, "temp", [(datetime(2026, 11, 30, 2, 0), 35.4), (datetime(2026, 11, 30, 3, 0), 0.0)])
    store.upsert_series(db, "hr", [(datetime(2026, 11, 30, 2, 0), 55.0)])
    _, temp = note_facts._night_body(db, (start, end))
    db.close()
    assert temp == 35.4


def test_S3_a_negative_count_is_left_out_not_used():
    """Antigravity's review of PR 90: -100 steps yesterday made activity balance 63, and a negative stage
    length was summed into the night. Both are now left out, like a missing reading."""
    base = {"resting_hr": 55.0, "hrv_night": 40.0, "temp_night": None, "steps": 8000.0, "nights": 14}
    today = {"resting_hr": 55.0, "hrv_night": 40.0}
    r = scores.readiness_score(today, base, None, -100)
    assert "activity_balance" not in r["parts"]
    assert r["score"] == scores.readiness_score(today, base, None, None)["score"]
    start = datetime(2026, 11, 30, 0, 0)
    good = [(start, "light", 300), (start + timedelta(minutes=300), "deep", 60), (start + timedelta(minutes=360), "rem", 90)]
    night = {"start": start, "end": start + timedelta(minutes=450), "stages": good}
    odd = {**night, "stages": good + [(start + timedelta(minutes=450), "deep", -45), (start, "awake", -10)]}
    assert scores.sleep_score(odd) == scores.sleep_score(night)


def _steps_week(seventh):
    """Codex's case on PR 111: 8,000 steps on the six days before DAY, `seventh` on the day before
    those; resting heart rate 55 on those seven days and 60 on DAY; nothing else."""
    rows = {}
    for i in range(1, 8):
        d = DAY - timedelta(days=i)
        rows[d] = {"steps": 8000 if i <= 6 else seventh, "resting_hr": 55.0}
    rows[DAY] = {"resting_hr": 60.0}

    def get(d):
        r = {"date": d.isoformat(), "steps": None, "distance_m": None, "active_hours": None,
             "resting_hr": None, "hrv_night": None, "temp_night": None, "sleep": None}
        r.update(rows.get(d, {}))
        return r
    return get


def test_S3_a_negative_step_count_is_no_reading_in_the_whole_day():
    """Codex's review of PR 111: -100 steps on an old day made the steps usual ready (Readiness 60 -> 71),
    and -100 steps today scored as 0 (Activity 100 -> 40). Both now count as missing; 0 stays a count."""
    missing = scores.daily(_steps_week(None), DAY)["readiness"]
    negative = scores.daily(_steps_week(-100), DAY)["readiness"]
    zero = scores.daily(_steps_week(0), DAY)["readiness"]
    assert missing["score"] == 60 and "activity_balance" not in missing["parts"]
    assert negative["score"] == missing["score"] and negative["parts"] == missing["parts"]
    assert "activity_balance" in zero["parts"]          # a real 0 counts towards the usual
    active = {"active_hours": 10}
    assert scores.activity_score({**active, "steps": None})["score"] == 100
    assert scores.activity_score({**active, "steps": -100})["score"] == 100
    assert scores.activity_score({**active, "steps": 0})["score"] == 40


# ------------------------------------------------------------------ S5 and the list itself

@pytest.mark.skipif(sys.version_info < (3, 12), reason="sum() of floats changed in Python 3.12")
def test_internal_phone_and_mac_golden_is_current():
    """The phone's PromiseGoldenTests replay these months; the file must match today's Python."""
    r = subprocess.run([sys.executable, "tools/make_promise_golden.py", "--check"], cwd=ROOT)
    assert r.returncode == 0, "run tools/make_promise_golden.py"


def _ids(text):
    """S1, N10, R1-R3 style ids in `text`, ranges expanded."""
    out = set()
    for a, b in re.findall(r"\b([SNRDPVW]\d+)(?:\s*(?:-|to|\u2013)\s*([SNRDPVW]?\d+))?\b", text):
        if not b:
            out.add(a)
            continue
        letter, lo = a[0], int(a[1:])
        hi = int(b[1:] if b[0].isalpha() else b)
        out |= {f"{letter}{n}" for n in range(lo, hi + 1)}
    return out


def test_promises_doc_lists_every_promise_tested():
    """Every promise in docs/PROMISES.md has a test (Python, or Swift for the phone-only ones) unless it
    is on the doc's "Waiting for their tests" line, and every promise a test names is listed."""
    doc = (ROOT / "docs" / "PROMISES.md").read_text(encoding="utf-8")
    listed = set(re.findall(r"\*\*([SNRDPVW]\d+)\*\*", doc))
    waiting_line = next((l for l in doc.splitlines() if l.startswith("Waiting for their tests:")), "")
    waiting = _ids(waiting_line.split(":", 1)[1]) if waiting_line else set()
    tested = set()
    paths = sorted((ROOT / "tests").glob("test_promises*.py"))
    paths.extend(ROOT / "tests" / name for name in ("test_ambient_look.py", "test_repo_privacy.py"))
    paths += sorted((ROOT / "ios").glob("*/Tests/*/*.swift"))
    for path in paths:
        for name in re.findall(r"(?:def|func) test_(\w+)", path.read_text(encoding="utf-8")):
            tested |= {p for p in name.split("_") if re.fullmatch(r"[SNRDPVW]\d+", p)}
    assert tested, "no promise tests found"
    assert tested <= listed, f"tested but not in docs/PROMISES.md: {sorted(tested - listed)}"
    assert not (tested & waiting), f"tested but still on the waiting line: {sorted(tested & waiting)}"
    assert listed <= tested | waiting, f"in docs/PROMISES.md but never tested: {sorted(listed - tested - waiting)}"
