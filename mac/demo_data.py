"""Synthetic ring data for screenshots, demos and tests. Nothing here comes
from a real ring or person.

    .venv/bin/python mac/demo_data.py              # -> demo.db
    .venv/bin/python mac/build_dashboard.py --demo # -> demo-dashboard.html
"""
import argparse
import random
from datetime import date, datetime, timedelta
from pathlib import Path

import store

HERE = Path(__file__).resolve().parent.parent


def build(path, days: int = 21, today: date | None = None, seed: int = 7):
    path = Path(path)
    if path.name.lower() == "ring.db":
        raise SystemExit("refusing to overwrite ring.db with demo data")
    if path.exists():
        path.unlink()  # demo file only
    rnd = random.Random(seed)
    db = store.connect(str(path))
    today = today or date.today()
    for i in range(days):
        d = datetime.combine(today - timedelta(days=i), datetime.min.time())
        start = d - timedelta(minutes=rnd.randint(20, 100))
        t, stages = start, []
        for _ in range(5):
            for s, m in (("light", rnd.randint(35, 60)), ("deep", rnd.randint(10, 26)),
                         ("rem", rnd.randint(14, 28)), ("awake", rnd.randint(0, 6))):
                if m > 0:
                    stages.append((t, s, m))
                    t += timedelta(minutes=m)
        store.upsert_sleep(db, [{"start": start, "end": t, "stages": stages}])
        base = rnd.randint(54, 58)
        store.upsert_series(db, "hr", [(start + timedelta(minutes=30 * k),
                                        base + rnd.randint(0, 6) - (3 if 4 < k < 10 else 0)) for k in range(15)])
        store.upsert_series(db, "hrv", [(d + timedelta(minutes=30 * k), rnd.randint(32, 52)) for k in range(40)])
        store.upsert_series(db, "temp", [(d + timedelta(minutes=30 * k), round(36.3 + rnd.random() * .4, 1))
                                         for k in range(16)])
        store.upsert_series(db, "spo2", [(d + timedelta(hours=h), rnd.randint(95, 99)) for h in range(7)])
        store.upsert_series(db, "stress", [(d + timedelta(minutes=30 * k), rnd.randint(20, 55)) for k in range(16, 44)])
        store.upsert_steps(db, [(d + timedelta(minutes=15 * q), rnd.randint(0, 420), rnd.randint(2000, 9000),
                                 rnd.randint(0, 300)) for q in range(28, 84 if i else 60)])
        # i counts days back from today: the level falls 24 points a day (96, 72, 48, 24) and is
        # recharged every fourth day; today's reading is the one right after a recharge
        store.add_battery(db, d + timedelta(hours=8), 96 - (-i % 4) * 24, False, "demo")
    store.record_run(db, datetime.combine(today, datetime.min.time()) + timedelta(hours=8), "ok", 96, {"demo": True})
    return db


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(HERE / "demo.db"))
    ap.add_argument("--days", type=int, default=21)
    a = ap.parse_args()
    build(a.out, a.days)
    print(f"wrote {a.out}")
