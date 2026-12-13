"""Export the readings in ring.db to plain CSV files (one per data type, plus
sleep sessions/stages, battery and daily scores). No Bluetooth.

    .venv/bin/python mac/export_csv.py            # -> exports/YYYY-MM-DD/
"""
import argparse
import contextlib
import csv
from datetime import date, datetime, timedelta
from functools import cache
from pathlib import Path

import scores
import store

HERE = Path(__file__).resolve().parent.parent


def _write(path: Path, header, rows) -> Path:
    with path.open("w", newline="") as f:
        w = csv.writer(f)
        w.writerow(header)
        w.writerows(rows)
    return path


def export(db, out_dir: Path, today: date | None = None) -> list[Path]:
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    files = []
    earliest_days = []
    for (kind,) in db.execute("SELECT DISTINCT kind FROM samples ORDER BY kind").fetchall():
        rows = db.execute("SELECT ts, value FROM samples WHERE kind=? ORDER BY ts", (kind,)).fetchall()
        if rows:
            earliest_days.append(rows[0][0][:10])
        files.append(_write(out_dir / f"{kind}.csv", ["timestamp", "value"], rows))
    files.append(_write(out_dir / "sleep_sessions.csv", ["start", "end", "wake_day"],
                        db.execute("SELECT start, end, wake_day FROM sleep_sessions ORDER BY start")))
    files.append(_write(out_dir / "sleep_stages.csv", ["session", "start", "stage", "minutes"],
                        db.execute("SELECT session, ts, stage, minutes FROM sleep_stages ORDER BY ts")))
    files.append(_write(out_dir / "battery.csv", ["timestamp", "percent", "charging", "source"],
                        db.execute("SELECT ts, percent, charging, source FROM battery_log ORDER BY ts")))
    # daily scores from the first to the last day with any data (samples or sleep_sessions)
    min_sleep = db.execute("SELECT MIN(wake_day) FROM sleep_sessions").fetchone()[0]
    if min_sleep:
        earliest_days.append(min_sleep)
    first = min(earliest_days) if earliest_days else None
    rows = []
    if first:
        metrics_for = cache(lambda x: store.day_metrics(db, x))
        d, end = date.fromisoformat(first), today or date.today()
        while d <= end:
            r = scores.daily(metrics_for, d)
            m = r["metrics"]
            rows.append([r["date"], r["sleep"]["score"], r["readiness"]["score"], r["activity"]["score"],
                         m["steps"], m["resting_hr"], m["hrv_night"], m["temp_night"], m["spo2_night"],
                         m["stress_day"]])
            d += timedelta(days=1)
    files.append(_write(out_dir / "daily_scores.csv",
                        ["date", "sleep_score", "readiness_score", "activity_score", "steps", "resting_hr",
                         "hrv_night", "temp_night", "spo2_night", "stress_day"],
                        [["" if v is None else v for v in row] for row in rows]))
    return files


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default=str(HERE / "ring.db"))
    ap.add_argument("--out", default=str(HERE / "exports" / f"{datetime.now():%Y-%m-%d}"))
    a = ap.parse_args()
    with contextlib.closing(store.connect(a.db)) as db:
        files = export(db, Path(a.out))
    print(f"wrote {len(files)} CSV files to {a.out}")


if __name__ == "__main__":
    main()
