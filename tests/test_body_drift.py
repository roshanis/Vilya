"""The early-warning nudge (#109, body_drift.py). Every value is made up."""
import re
import subprocess
import sys
from datetime import date, timedelta
from pathlib import Path

import body_drift

ROOT = Path(__file__).resolve().parent.parent
DAY = date(2026, 11, 30)


def flat(change_nights=0, rhr=0.0, hrv=0.0, temp=0.0, history=60):
    days = {}
    for i in range(history):
        d = DAY - timedelta(days=i)
        hit = i < change_nights
        days[d] = {"resting_hr": 55 + (rhr if hit else 0), "hrv_night": 45 + (hrv if hit else 0),
                   "temp_night": 35.2 + (temp if hit else 0)}
    return lambda d: days.get(d, {})


def test_golden_is_current():
    r = subprocess.run([sys.executable, "tools/make_drift_golden.py", "--check"], cwd=ROOT)
    assert r.returncode == 0, "run tools/make_drift_golden.py"


def test_no_nudge_on_steady_nights():
    assert body_drift.compute(DAY, flat()) is None


def test_three_nights_with_two_signals_nudge():
    got = body_drift.compute(DAY, flat(3, rhr=4, hrv=-8))
    assert got["nights"] == 3 and got["signals"] == ["resting_hr", "hrv_night"] and got["doctor_line"] == ""


def test_two_nights_are_not_enough():
    assert body_drift.compute(DAY, flat(2, rhr=6, hrv=-10, temp=0.6)) is None


def test_one_signal_alone_never_nudges():
    assert body_drift.compute(DAY, flat(7, temp=1.0)) is None


def test_five_nights_add_the_doctor_line_and_the_run_is_capped():
    assert body_drift.compute(DAY, flat(5, rhr=5, temp=0.5))["doctor_line"] == body_drift.DOCTOR_LINE
    # The nights of a long run are outside their own usual (USUAL_GAP_DAYS) until it is a week old.
    long_run = body_drift.compute(DAY, flat(7, rhr=5, temp=0.5))
    assert long_run["nights"] == 7


def test_needs_two_weeks_of_usual_before_the_run():
    # The third night back needs MIN_USUAL_NIGHTS nights from USUAL_GAP_DAYS + 1 days before it: 2 + 8 + 14.
    assert body_drift.compute(DAY, flat(4, rhr=6, hrv=-10, temp=0.6, history=23)) is None
    assert body_drift.compute(DAY, flat(4, rhr=6, hrv=-10, temp=0.6, history=24)) is not None


def test_wording_names_no_illness():
    texts = [body_drift.HEADLINE, body_drift.DOCTOR_LINE, *body_drift.SIGNAL_WORDS.values()]
    banned = re.compile(r"\b(abnormal|sick|ill|illness|infection|fever|covid|flu|disease|diagnos\w*|symptom\w*|"
                        r"treat\w*|medic\w*|warning|alert)\b", re.I)
    for t in texts:
        assert not banned.search(t), t
