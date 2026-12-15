"""Write the promise golden: random made-up months run through reference/scores.py's daily and reference/body_drift.py's compute.

  .venv/bin/python tools/make_promise_golden.py          # writes ios/RingKit/Tests/RingScoresTests/Golden/promises.json
  .venv/bin/python tools/make_promise_golden.py --check  # exits 1 if the file is out of date

docs/PROMISES.md lists the rules the scores and the early-warning nudge must always keep. The
Python side checks them with random-input tests (tests/test_promises.py). This file carries the same
kind of random months to the phone: RingScores' PromiseGoldenTests rebuild each month, run Scores.daily
and BodyDrift.compute, and must get exactly the numbers below, and check the promises on what they get.

Every value is made up by a seeded random generator (`random_month`). Some months are ordinary, some
are deliberately odd: missing days, zero or negative readings, huge step counts, nights with no
stages, unknown stage codes, an end before the start. Run with Python 3.12 or later (sum() of floats).
"""
import argparse
import json
import random
import sys
from datetime import date, datetime, time, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "reference"))
import body_drift  # noqa: E402
import scores  # noqa: E402

OUT = ROOT / "ios" / "RingKit" / "Tests" / "RingScoresTests" / "Golden" / "promises.json"
LAST = date(2026, 11, 30)
DAYS = 70            # enough for every window: 35 for the normal range, 7 + 28 for the nudge's usual
CHECKED = 12         # the last days of each month that are scored
MONTHS = 40
SHORT_MONTHS = 6   # months that start just before the scored days, so Readiness is still learning
STAGES = ("light", "deep", "rem", "awake")


def _maybe(rng, p_none, make):
    return None if rng.random() < p_none else make()


def random_night(rng: random.Random, wake: date, odd: bool) -> dict | None:
    """A made-up night that ends on wake day `wake`, as store.sleep_for_day gives it."""
    if rng.random() < (0.25 if odd else 0.08):
        return None
    start = datetime.combine(wake, time()) + timedelta(minutes=rng.randint(-360, 240))
    stages, t = [], start
    for _ in range(rng.randint(0 if odd else 2, 14)):
        if odd and rng.random() < 0.05:
            stage = "stage_9"                              # a code the decoder does not know
        else:
            stage = rng.choice(STAGES)
        m = rng.randint(0 if odd else 5, 240 if odd else 90)
        stages.append((t, stage, m))
        t += timedelta(minutes=m)
    if odd and rng.random() < 0.1:
        end = start - timedelta(minutes=rng.randint(1, 60))   # end before the start
    else:
        end = t + timedelta(minutes=rng.randint(0, 40))
    return {"start": start, "end": end, "stages": stages}


def random_day(rng: random.Random, d: date, odd: bool, base: dict) -> dict:
    """A made-up store.day_metrics row. `base` holds the month's usual levels."""
    p = 0.3 if odd else 0.1
    if odd and rng.random() < 0.08:
        weird = rng.choice((0.0, -5.0, 1e6))
        rhr = hrv = weird
    else:
        rhr = _maybe(rng, p, lambda: round(base["rhr"] + rng.gauss(0, 3), 1))
        hrv = _maybe(rng, p, lambda: round(max(1.0, base["hrv"] + rng.gauss(0, 8)), 1))
    temp = _maybe(rng, p, lambda: round(base["temp"] + rng.gauss(0, 0.3), 2))
    steps = _maybe(rng, p, lambda: rng.choice((0, rng.randint(0, 30000), rng.randint(0, 400000) if odd else 5000)))
    hours = _maybe(rng, p, lambda: rng.randint(0, 24 if odd else 12))
    return {"date": d.isoformat(), "steps": steps, "distance_m": None if steps is None else steps * 7 // 10,
            "active_hours": hours, "resting_hr": rhr, "hrv_night": hrv, "temp_night": temp,
            "spo2_night": None, "stress_day": None, "sleep": random_night(rng, d, odd)}


def random_month(seed: int, last: date = LAST, days: int = DAYS) -> dict:
    """{date: metrics} for `days` wake days ending on `last`. Odd months (seed % 3 == 0) carry the
    strange inputs; some months end with a run of nights that look like a body working harder."""
    rng = random.Random(seed)
    odd = seed % 3 == 0
    base = {"rhr": rng.uniform(45, 75), "hrv": rng.uniform(20, 90), "temp": rng.uniform(34.5, 36.5)}
    out = {}
    for i in range(days):
        d = last - timedelta(days=days - 1 - i)
        out[d] = random_day(rng, d, odd, base)
    if rng.random() < 0.7:                       # a run of harder nights near the end
        run = rng.randint(1, 9)
        ends = rng.randint(0, 3)
        for i in range(ends, ends + run):
            m = out[last - timedelta(days=i)]
            if isinstance(m["resting_hr"], float) and 0 < m["resting_hr"] < 1000:
                m["resting_hr"] = round(m["resting_hr"] + rng.uniform(3, 8), 1)
            if isinstance(m["hrv_night"], float) and 0 < m["hrv_night"] < 1000:
                m["hrv_night"] = round(m["hrv_night"] * rng.uniform(0.6, 0.85), 1)
            if m["temp_night"] is not None:
                m["temp_night"] = round(m["temp_night"] + rng.uniform(0.3, 0.8), 2)
    return out


def metrics_for(month: dict):
    """A store.day_metrics-like callable over the month; days outside it have no data."""
    def get(d: date) -> dict:
        m = month.get(d)
        if m is not None:
            return m
        return {"date": d.isoformat(), "steps": None, "distance_m": None, "active_hours": None,
                "resting_hr": None, "hrv_night": None, "temp_night": None, "spo2_night": None,
                "stress_day": None, "sleep": None}
    return get


def _iso(t: datetime) -> str:
    return t.isoformat(timespec="minutes")


def _score(s: dict) -> dict:
    return {"score": s["score"], "parts": [[k, v] for k, v in s["parts"].items()]}


def _row(m: dict) -> list:
    sl = m["sleep"]
    sleep = None if sl is None else {"start": _iso(sl["start"]), "end": _iso(sl["end"]),
                                     "stages": [[_iso(t), s, n] for t, s, n in sl["stages"]]}
    return [m["date"], m["steps"], m["distance_m"], m["active_hours"], m["resting_hr"], m["hrv_night"],
            m["temp_night"], sleep]


def results(month: dict, last: date = LAST, checked: int = CHECKED) -> dict:
    get = metrics_for(month)
    out = {}
    for i in range(checked):
        d = last - timedelta(days=checked - 1 - i)
        day = scores.daily(get, d)
        r = day["readiness"]
        drift = body_drift.compute(d, get)
        out[d.isoformat()] = {
            "sleep": _score(day["sleep"]), "activity": _score(day["activity"]),
            "readiness": {**_score(r), "calibrating": r["calibrating"], "nights": r["nights"]},
            "drift": None if drift is None else {"nights": drift["nights"], "signals": drift["signals"],
                                                 "headline": drift["headline"],
                                                 "doctor_line": drift["doctor_line"]},
        }
    return out


def build() -> dict:
    months = {}
    for seed in range(MONTHS):
        month = random_month(seed)
        months[f"seed_{seed:02d}"] = {"days": [_row(month[d]) for d in sorted(month)], "results": results(month)}
    for k in range(SHORT_MONTHS):
        # 12 to 14 days: the first scored day has 0 to 2 days before it, so the 3-night learning
        # threshold and the 7-day steps threshold both fall inside the scored days.
        month = random_month(100 + 3 * k + 1, days=CHECKED + k // 2)
        months[f"short_{k:02d}"] = {"days": [_row(month[d]) for d in sorted(month)], "results": results(month)}
    return {"about": ("Synthetic data only. Generated by tools/make_promise_golden.py from reference/scores.py and "
                      "reference/body_drift.py with a seeded random generator; do not edit. See docs/PROMISES.md."),
            "months": months}


def render() -> str:
    # One month per line keeps the file small and still lets a diff show which month changed.
    g = build()
    lines = [f" {json.dumps(k)}: {json.dumps(v, ensure_ascii=False, allow_nan=False, separators=(',', ':'))}"
             for k, v in g["months"].items()]
    return ("{\n" + f" \"about\": {json.dumps(g['about'])},\n \"months\": {{\n" + ",\n".join(lines)
            + "\n }\n}\n")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    a = ap.parse_args()
    if sys.version_info < (3, 12):
        sys.exit("run with Python 3.12 or later: sum() of floats changed in 3.12")
    text = render()
    if a.check:
        if not OUT.exists() or OUT.read_text(encoding="utf-8") != text:
            print(f"{OUT} is out of date: run tools/make_promise_golden.py")
            sys.exit(1)
        return
    OUT.write_text(text, encoding="utf-8")
    print(f"wrote {OUT.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
