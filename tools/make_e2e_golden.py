"""Write the synthetic end-to-end golden file for RingKit: reply packets -> ingest -> store -> scores.

    .venv/bin/python tools/make_e2e_golden.py            # writes the file
    .venv/bin/python tools/make_e2e_golden.py --check    # exit 1 if the file would change

Synthetic data only: a made-up fortnight of morning syncs (seeded random, seed 8). Nothing here
comes from a real ring or person. The reply packets are built from the reply layouts that
parsers.py decodes (docs/PARSER-INTERFACE.md); they are replies, never commands, and no packet
here is ever sent to a ring.

Each sync stores its replies with store.add_raw and decodes them with ingest.ingest, exactly the
two steps of the Mac's live path, into a fresh database. Battery readings go in with
store.add_battery. The expected values are then what the Mac's own code makes of that database,
in the same layout as the RingScores golden files (tools/make_scores_golden.py's scenario()):
the stored samples and nights, store.day_metrics, scores.daily, scores.insights, day_baseline,
the plain note and the battery projection. A re-parse (ingest.reparse) of the same database must
give the same samples and nights; the generator checks that before writing.

The Swift test (Tests/RingKitTests/EndToEndTests.swift) replays the same batches through
RingKit's RingHistory facade, with the real RingDecode decoders, and compares every value.

Run with Python 3.12 or later (sum() of floats changed in 3.12, as for the scores goldens).
"""
import argparse
import json
import random
import sqlite3
import sys
import tempfile
from datetime import date, datetime, time, timedelta
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "reference"))
sys.path.insert(0, str(REPO / "tools"))

import ingest  # noqa: E402
import make_scores_golden  # noqa: E402
import store  # noqa: E402

OUT = REPO / "ios" / "RingKit" / "Tests" / "RingKitTests" / "Golden" / "e2e.json"
TODAY = date(2026, 6, 15)
DAYS = 17                       # morning syncs from TODAY - 16 to TODAY
SKIPPED_SYNC = 9                # no sync on TODAY - 9: the next morning's "yesterday" replies fill in
REVISED_NIGHT = 5               # the sync on TODAY - 4 re-sends the night ending TODAY - 5 later and longer
NO_HR_DAY = 12                  # hr:<TODAY - 12> answers "no data" (0xFF) on every pull
CHUNK = 20                      # big-data notification payload size
SEED = 8
ABOUT = ("Synthetic data only, made by tools/make_e2e_golden.py. Nothing here comes from a real "
         "ring or person.")


# ---------------------------------------------------------------- reply builders

def uart(*data: int) -> bytes:
    """A 16-byte UART reply: id + payload, zero padded, checksum in byte 15."""
    body = bytes(data) + bytes(15 - len(data))
    assert len(body) == 15
    return body + bytes([sum(body) & 0xFF])


def crc16_modbus(data: bytes) -> int:
    crc = 0xFFFF
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ 0xA001 if crc & 1 else crc >> 1
    return crc


def frame(kind: int, payload: bytes) -> bytes:
    """A big-data frame: 0xBC, type, u16 LE length, u16 LE CRC, payload."""
    n, crc = len(payload), crc16_modbus(payload)
    return bytes([0xBC, kind, n & 0xFF, n >> 8, crc & 0xFF, crc >> 8]) + payload


def chunks(data: bytes) -> list[bytes]:
    return [data[i:i + CHUNK] for i in range(0, len(data), CHUNK)]


def bcd(n: int) -> int:
    return (n // 10) << 4 | n % 10


def steps_reply(day: date, slots: dict[int, tuple[int, int, int]]) -> list[bytes]:
    """0x43 reply for one day: a header with the calorie-scale flag, then one packet per slot.
    `slots` maps slot index -> (steps, calories / 10, metres)."""
    if not slots:
        return [uart(0x43, 0xFF)]
    out = [uart(0x43, 0xF0, len(slots), 1)]
    for k, (q, (st, cal, dist)) in enumerate(sorted(slots.items())):
        out.append(uart(0x43, bcd(day.year - 2000), bcd(day.month), bcd(day.day), q, k, len(slots),
                        cal & 0xFF, cal >> 8, st & 0xFF, st >> 8, dist & 0xFF, dist >> 8))
    return out


def series_reply(cmd: int, values: list[int], first_offset: int, header_minutes: int) -> list[bytes]:
    """0x15 / 0x37 / 0x39 reply: header (sub-index 0), then sub-index 1 with values from
    `first_offset` to byte 14 and 13 values per later sub-index. 0 = no reading."""
    first = 15 - first_offset
    packets = [values[:first]] + [values[i:i + 13] for i in range(first, len(values), 13)]
    while packets and not any(packets[-1]):
        packets.pop()
    out = [uart(cmd, 0, len(packets) + 1, header_minutes)]
    for sub, vals in enumerate(packets, start=1):
        lead = [0] * (first_offset - 2) if sub == 1 else []
        out.append(uart(cmd, sub, *lead, *vals))
    return out


# ---------------------------------------------------------------- the made-up fortnight

def make_truth(rnd: random.Random):
    """What the ring 'measured', per day: nights, slot values. Every pull re-sends the same values."""
    first = TODAY - timedelta(days=DAYS)
    nights, hr, hrv, stress, spo2, temp, steps = {}, {}, {}, {}, {}, {}, {}
    d = first
    while d <= TODAY:
        i = (TODAY - d).days
        day0 = datetime.combine(d, time())
        start = day0 - timedelta(minutes=rnd.randint(40, 110))          # 22:10 .. 23:20 the evening before
        stages = []
        for _ in range(4):
            for s, m in (("light", rnd.randint(35, 60)), ("deep", rnd.randint(10, 26)),
                         ("rem", rnd.randint(14, 28)), ("awake", rnd.randint(1, 6))):
                stages.append((s, m))
        if i == 7:
            stages.insert(5, ("0x07", 9))                               # a stage code the decoder does not know
        nights[d] = (start, stages)
        # heart rate every 5 minutes through the night, every 30 minutes by day
        for k in range(288):
            t = day0 + timedelta(minutes=5 * k)
            night = t.hour < 7 or t.hour >= 22
            if (night or k % 6 == 0) and rnd.random() < 0.93:
                hr[t] = rnd.randint(50, 62) if night else rnd.randint(66, 98)
        for k in range(48):
            t = day0 + timedelta(minutes=30 * k)
            if t.hour < 7 or t.hour >= 22:
                hrv[t] = rnd.randint(30, 58)
                temp[t] = rnd.randint(161, 168)                         # 36.1 .. 36.8 degrees
            elif 8 <= t.hour < 21 and rnd.random() < 0.9:
                stress[t] = rnd.randint(18, 60)
        for h in range(7):
            lo = rnd.randint(93, 97)
            spo2[day0 + timedelta(hours=h)] = (lo, lo + rnd.randint(0, 3))
        for q in range(28, 88):
            if rnd.random() < 0.85:
                steps[day0 + timedelta(minutes=15 * q)] = (rnd.randint(0, 520) * (2 if i == 3 else 1),
                                                           rnd.randint(150, 900), rnd.randint(0, 320))
        d += timedelta(days=1)
    return nights, hr, hrv, stress, spo2, temp, steps


def day_values(truth: dict, day: date, slot_minutes: int, until: datetime | None = None) -> list[int]:
    day0 = datetime.combine(day, time())
    out = []
    for k in range(1440 // slot_minutes):
        t = day0 + timedelta(minutes=slot_minutes * k)
        out.append(truth.get(t, 0) if until is None or t < until else 0)
    return out


def sleep_record(days_ago: int, start: datetime, stages, wake_day: date) -> bytes:
    end = start + timedelta(minutes=sum(m for _, m in stages))
    assert end.date() == wake_day and start.date() < wake_day
    codes = {"light": 2, "deep": 3, "rem": 4, "awake": 5}
    smin, emin = start.hour * 60 + start.minute, end.hour * 60 + end.minute
    body = bytes([smin & 0xFF, smin >> 8, emin & 0xFF, emin >> 8])
    for s, m in stages:
        body += bytes([codes.get(s, int(s, 16) if s.startswith("0x") else 0), m])
    return bytes([days_ago, len(body)]) + body


def sync_batches(truth, sync_day: date, at: datetime) -> list[tuple[str, datetime, list[bytes]]]:
    """The replies of one morning sync at `at`, in the order the Mac's sync pulls them."""
    nights, hr, hrv, stress, spo2, temp, steps = truth
    yday = sync_day - timedelta(days=1)
    out = []
    for days_ago, d in ((1, yday), (0, sync_day)):
        slots = {}
        for t, v in steps.items():
            if t.date() == d and t < at:
                slots[(t.hour * 60 + t.minute) // 15] = v
        out.append((f"steps:{days_ago}", at, steps_reply(d, slots)))
    for d in (yday, sync_day):
        until = at if d == sync_day else None
        if (TODAY - d).days == NO_HR_DAY:
            pk = [uart(0x15, 0xFF)]
        else:
            pk = series_reply(0x15, day_values(hr, d, 5, until), 6, 5)
        out.append((f"hr:{d.isoformat()}", at, pk))
    for d in (yday, sync_day):
        until = at if d == sync_day else None
        out.append((f"hrv:{d.isoformat()}", at, series_reply(0x39, day_values(hrv, d, 30, until), 3, 30)))
    out.append((f"stress:{yday.isoformat()}", at, series_reply(0x37, day_values(stress, yday, 30), 3, 30)))

    # big data: sleep (nights ending yesterday and today), SpO2 (yesterday, today) and temperature
    # (one frame per day, days_ago 2, 1 and 0, each in one notification, as the R09 sends it;
    # docs/PROTOCOL.md section 7.2)
    records = []
    for days_ago, d in ((1, yday), (0, sync_day)):
        start, stages = nights[d]
        if (TODAY - d).days == REVISED_NIGHT and (TODAY - sync_day).days == REVISED_NIGHT - 1:
            start, stages = start - timedelta(minutes=25), [("awake", 25)] + list(stages)
        records.append(sleep_record(days_ago, start, stages, d))
    sleep_frame = frame(0x27, bytes([len(records)]) + b"".join(records))
    spo2_payload = b""
    for days_ago, d in ((1, yday), (0, sync_day)):
        day0 = datetime.combine(d, time())
        pairs = b""
        for h in range(24):
            t = day0 + timedelta(hours=h)
            lo, hi = spo2.get(t, (0, 0)) if t < at else (0, 0)
            pairs += bytes([lo, hi])
        spo2_payload += bytes([days_ago]) + pairs
    temp_frames = []
    for days_ago in (2, 1, 0):
        d = sync_day - timedelta(days=days_ago)
        values = day_values(temp, d, 30, at if d == sync_day else None)
        temp_frames.append(frame(0x25, bytes([days_ago, 0x1E]) + bytes(values)))
    out.append(("big:sleep", at, chunks(sleep_frame)))
    out.append(("big:spo2", at, chunks(frame(0x2A, spo2_payload))))
    out.append(("big:temp", at, temp_frames))
    return out


def build(path: Path):
    """Run every sync through the Mac's live path. Returns (db, batches, battery rows, sync times)."""
    rnd = random.Random(SEED)
    truth = make_truth(rnd)
    db = store.connect(str(path))
    batches, battery, syncs = [], [], []
    level = 92
    for i in range(DAYS - 1, -1, -1):
        sync_day = TODAY - timedelta(days=i)
        at = datetime.combine(sync_day, time(7, 30)) + timedelta(minutes=rnd.randint(0, 50))
        if i % 4 == 0:
            store.add_battery(db, at - timedelta(minutes=40), 35, True, "sync")   # charged before the sync
            battery.append((at - timedelta(minutes=40), 35, True))
            level = 100
        if i == SKIPPED_SYNC:
            level -= rnd.randint(18, 26)
            continue
        level -= rnd.randint(18, 26)
        for label, t, packets in sync_batches(truth, sync_day, at):
            store.add_raw(db, t, label, packets)
            ingest.ingest(db, label, packets, t)
            batches.append((label, t, packets))
        store.add_battery(db, at, level, False, "sync")
        battery.append((at, level, False))
        syncs.append(at)
    return db, batches, battery, syncs


def table_dump(db) -> dict:
    return {
        "samples": db.execute("SELECT kind, ts, value FROM samples ORDER BY kind, ts").fetchall(),
        "sleep_sessions": db.execute("SELECT * FROM sleep_sessions ORDER BY start").fetchall(),
        "sleep_stages": db.execute("SELECT * FROM sleep_stages ORDER BY session, ts").fetchall(),
    }


def make() -> str:
    with tempfile.TemporaryDirectory() as tmp:
        db, batches, battery, syncs = build(Path(tmp) / "e2e.db")
        live = table_dump(db)
        # The same raw rows re-parsed must give the same derived rows (newer replies win both ways).
        copy = sqlite3.connect(str(Path(tmp) / "reparse.db"))
        db.backup(copy)
        totals = ingest.reparse(copy)
        if "errors" in totals:
            raise SystemExit(f"re-parse failed: {totals['errors']}")
        if table_dump(copy) != live:
            raise SystemExit("re-parse differs from the live ingest; change the synthetic data")
        copy.close()

        t0 = datetime.combine(TODAY, time())
        nows = [syncs[-1], t0 + timedelta(hours=12), t0 - timedelta(days=2, hours=-9)]
        data = make_scores_golden.scenario(db, TODAY, TODAY - timedelta(days=DAYS - 1), TODAY + timedelta(days=1),
                                           battery, [], nows, baseline_check=make_scores_golden.check_baseline_portable)
        data["about"] = ABOUT
        data["batches"] = [[label, t.isoformat(timespec="minutes"), [p.hex() for p in packets]]
                           for label, t, packets in batches]
        data["battery_log"] = [[t.isoformat(timespec="minutes"), p, c, s]
                               for t, p, c, s in store.battery_history(db)]
        data["counts"] = {"raw_packets": db.execute("SELECT COUNT(*) FROM raw_packets").fetchone()[0],
                          "batches": len(batches),
                          "samples": len(live["samples"]),
                          "sleep_sessions": len(live["sleep_sessions"]),
                          "sleep_stages": len(live["sleep_stages"])}
        data["sleep_sessions"] = [list(r) for r in live["sleep_sessions"]]
        db.close()
    return json.dumps(data, separators=(",", ":")) + "\n"


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--check", action="store_true", help="only report whether the file is up to date")
    a = ap.parse_args(argv)
    if sys.version_info < (3, 12):
        print("needs Python 3.12 or later (sum() of floats changed in 3.12)", file=sys.stderr)
        return 2
    text = make()
    stale = not OUT.exists() or OUT.read_text(encoding="utf-8") != text
    if a.check:
        if stale:
            print(f"out of date: {OUT}")
        return 1 if stale else 0
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(text, encoding="utf-8")
    print(f"wrote {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
