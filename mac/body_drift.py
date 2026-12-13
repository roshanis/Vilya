"""Early-warning nudge (#109): several nights in a row with the body's overnight numbers off your usual.

For each wake day, three signals are compared with your own usual for that day:
- resting heart rate (store.day_metrics "resting_hr") at least RHR_UP_BPM above usual;
- HRV ("hrv_night") at least HRV_DOWN_FRACTION below usual;
- skin temperature ("temp_night") at least TEMP_UP_C above usual.

A signal's usual is the median of its values over the USUAL_DAYS wake days that end USUAL_GAP_DAYS
before the day (so the nights of a run never count in their own usual), and needs at least
MIN_USUAL_NIGHTS of them. A night is "off" when at least MIN_SIGNALS_OFF of its signals are off. The
nudge shows on a day when that night and the nights before it are off for at least MIN_NIGHTS in a row;
from DOCTOR_LINE_NIGHTS in a row it adds one line saying a doctor's view may help.

Wellness only: it names no condition, never calls a value abnormal, changes no score, and every number
stays on the device. The phone's copy is ios/RingKit/Sources/RingScores/BodyDrift.swift; both are
checked against ios/RingKit/Tests/RingScoresTests/Golden/body_drift.json (tools/make_drift_golden.py).
"""
import statistics
from datetime import date, timedelta

from scores import body_value

RHR_UP_BPM = 3.0
HRV_DOWN_FRACTION = 0.15
TEMP_UP_C = 0.3
USUAL_DAYS = 28
USUAL_GAP_DAYS = 7
MIN_USUAL_NIGHTS = 14
MIN_SIGNALS_OFF = 2
# A value exactly on a limit counts (promise N8). Sums like 26 * 0.85 or 36.1 + 0.3 are not exact in binary
# floating point, so each comparison allows this much: far below any reading's precision (0.01).
EDGE = 1e-9
MIN_NIGHTS = 3
DOCTOR_LINE_NIGHTS = 5
LOOK_BACK_NIGHTS = 14          # the longest run counted

SIGNALS = ("resting_hr", "hrv_night", "temp_night")

HEADLINE = "Your body seems to be working harder than usual for the last {n} nights. Consider extra rest today."
DOCTOR_LINE = "If this continues, a chat with your doctor may help."
SIGNAL_WORDS = {"resting_hr": "Resting heart rate higher than usual",
                "hrv_night": "HRV lower than usual",
                "temp_night": "Skin temperature higher than usual"}


def _usual(day: date, key: str, metrics_for):
    vals = [v for v in (metrics_for(day - timedelta(days=USUAL_GAP_DAYS + i)).get(key)
                        for i in range(1, USUAL_DAYS + 1)) if body_value(v) is not None]
    return statistics.median(vals) if len(vals) >= MIN_USUAL_NIGHTS else None


def signals_off(day: date, metrics_for) -> list[str] | None:
    """The signals that are off on wake day `day`, in SIGNALS order, or None when fewer than
    MIN_SIGNALS_OFF signals have both a value and a usual (the night cannot be judged)."""
    m = metrics_for(day)
    judged, off = 0, []
    for key in SIGNALS:
        v, u = body_value(m.get(key)), _usual(day, key, metrics_for)
        if v is None or u is None:
            continue
        judged += 1
        if key == "resting_hr":
            hit = v >= u + RHR_UP_BPM - EDGE
        elif key == "hrv_night":
            hit = v <= u * (1 - HRV_DOWN_FRACTION) + EDGE
        else:
            hit = v >= u + TEMP_UP_C - EDGE
        if hit:
            off.append(key)
    return off if judged >= MIN_SIGNALS_OFF else None


def compute(day: date, metrics_for) -> dict | None:
    """{"nights", "signals", "headline", "doctor_line"} for wake day `day`, or None when there is no nudge.
    `signals` are the signals off on `day` itself; `doctor_line` is "" under DOCTOR_LINE_NIGHTS."""
    nights = 0
    first = None
    for i in range(LOOK_BACK_NIGHTS):
        off = signals_off(day - timedelta(days=i), metrics_for)
        if off is None or len(off) < MIN_SIGNALS_OFF:
            break
        if first is None:
            first = off
        nights += 1
    if nights < MIN_NIGHTS:
        return None
    return {"nights": nights, "signals": first, "headline": HEADLINE.format(n=nights),
            "doctor_line": DOCTOR_LINE if nights >= DOCTOR_LINE_NIGHTS else ""}
