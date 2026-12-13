# SPDX-License-Identifier: MIT
"""Check iPhone promise coverage and the separate reference fixtures.

- the saved random months for the phone (Golden/promises.json) match today's Python;
- fixed examples on both sides of each threshold, with the numbers written out here rather than read
  from the code, so changing a threshold fails a test (S4, N1, N2);
- docs/PROMISES.md lists every promise the tests check.

The random-input checks are in tests/test_promises.py (they need `hypothesis`). Every value is made up.
"""
import re
import subprocess
import sys
from datetime import date, timedelta
from pathlib import Path

import pytest

import body_drift
import scores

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


# ------------------------------------------------------------------ Regression fixtures and iPhone coverage

@pytest.mark.skipif(sys.version_info < (3, 12), reason="sum() of floats changed in Python 3.12")
def test_reference_golden_is_current():
    """The phone's PromiseGoldenTests replay these months; the file must match today's Python."""
    r = subprocess.run([sys.executable, "tools/make_promise_golden.py", "--check"], cwd=ROOT)
    assert r.returncode == 0, "run tools/make_promise_golden.py"


def test_promises_doc_lists_every_promise_tested():
    doc = (ROOT / "docs" / "PROMISES.md").read_text(encoding="utf-8")
    assert not re.search(r"\b(?:mac|macos|python)\b", doc, re.I)
    ids = re.findall(r"\*\*([SND]\d+)\*\*", doc)
    expected = {f"{prefix}{i}" for prefix, last in [("S", 9), ("N", 10), ("D", 5)] for i in range(1, last + 1)}
    assert len(ids) == len(set(ids)), "duplicate promise ID"
    assert set(ids) == expected
    tested = set()
    for path in (ROOT / "ios").glob("*/Tests/*/*.swift"):
        for name in re.findall(r"^\s*func test_(\w+)\(", path.read_text(encoding="utf-8"), re.M):
            tested.update(p for p in name.split("_") if re.fullmatch(r"[SND]\d+", p))
    assert tested == expected, f"Swift test IDs differ from docs/PROMISES.md: {tested ^ expected}"


def test_reference_checks_still_cover_the_original_thresholds():
    tested = set()
    for path in (ROOT / "tests" / "test_promises.py", Path(__file__)):
        for name in re.findall(r"^def test_(\w+)", path.read_text(encoding="utf-8"), re.M):
            tested.update(p for p in name.split("_") if re.fullmatch(r"[SN]\d+", p))
    assert tested == {f"S{i}" for i in range(1, 5)} | {f"N{i}" for i in range(1, 8)}
