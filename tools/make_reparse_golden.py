"""Write the RingKit re-parse golden: ingest.py's routing and batch replay over made-up raw rows.

  .venv/bin/python tools/make_reparse_golden.py          # writes ios/RingKit/Tests/Golden/ingest_reparse.json
  .venv/bin/python tools/make_reparse_golden.py --check  # exits 1 if the file is out of date

The real decoders are checked elsewhere (tests/vectors). Here ingest.py runs with a tiny stand-in
decoder (FAKE below), so the golden pins down only what ingest.py itself decides: which label goes to
which decoder and table, how raw rows are grouped into batches (batch numbers, and contiguous
(synced_at, label) runs for rows without one), the replay order, that battery samples survive, and
that one bad batch is reported without stopping the replay. RingIngest's tests use a test double with
the same stand-in rules and must reach the same rows.

Stand-in rules (bytes p of one packet or frame; all values small integers or halves, exact in binary):
- steps:   len >= 6 -> (2026-11-01 00:00 + p[1] days + 15*p[2] min, steps p[3], calories p[4], distance p[5])
- hr/hrv/stress: len >= 3 -> (midnight of the label's day + 5*p[1] min, p[2])
- reassemble: every chunk of length >= 2 is one frame
- spo2 (frame type 0x2A): len >= 5 -> (midnight of at's day - p[2] days + p[3] hours, p[4])
- temp (0x25): len >= 5 -> (midnight of at's day - p[2] days + 30*p[3] min, p[4] + 0.5)
- sleep (0x27): len >= 6 -> start = midnight of at's day - p[2] days + 10*p[3] min,
  stages [(None, "light", p[4]), (None, "deep", p[5])], end = start + p[4] + p[5] min
"""
import argparse
import json
import sys
from datetime import datetime, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "reference"))
import ingest  # noqa: E402
import store  # noqa: E402

OUT = ROOT / "ios" / "RingKit" / "Tests" / "Golden" / "ingest_reparse.json"
BASE = datetime(2026, 11, 1)


def _midnight(d):
    return datetime(d.year, d.month, d.day)


class FAKE:
    """The stand-in decoder, with parsers.py's function names."""

    @staticmethod
    def parse_steps(pk):
        return [(BASE + timedelta(days=p[1], minutes=15 * p[2]), p[3], p[4], p[5]) for p in pk if len(p) >= 6]

    @staticmethod
    def _series(pk, day):
        return [(_midnight(day) + timedelta(minutes=5 * p[1]), p[2]) for p in pk if len(p) >= 3]

    parse_hr_log = parse_hrv = parse_stress = _series

    @staticmethod
    def reassemble_bigdata(chunks):
        return [bytes(c) for c in chunks if len(c) >= 2]

    @staticmethod
    def parse_spo2(f, now):
        if len(f) < 5:
            return []
        return [(_midnight(now) - timedelta(days=f[2]) + timedelta(hours=f[3]), f[4])]

    @staticmethod
    def parse_temperature(f, now):
        if len(f) < 5:
            return []
        return [(_midnight(now) - timedelta(days=f[2]) + timedelta(minutes=30 * f[3]), f[4] + 0.5)]

    @staticmethod
    def parse_sleep(f, now):
        if len(f) < 6:
            return []
        start = _midnight(now) - timedelta(days=f[2]) + timedelta(minutes=10 * f[3])
        return [{"start": start, "end": start + timedelta(minutes=f[4] + f[5]),
                 "stages": [(None, "light", f[4]), (None, "deep", f[5])]}]


# raw_packets rows: id, synced_at, label, hex, batch (None = stored before batch numbers).
RAW = [
    # Legacy rows: one contiguous hr run, a stress run, then the same hr label again (a new batch).
    [1, "2026-11-08T08:00", "hr:2026-11-08", "15 0c 3c", None],
    [2, "2026-11-08T08:00", "hr:2026-11-08", "15 0d 3e", None],
    [3, "2026-11-08T08:00", "stress:2026-11-08", "37 14 1e", None],
    [4, "2026-11-08T08:00", "hr:2026-11-08", "15 0c 40", None],
    # Numbered batches.
    [5, "2026-11-09T08:00", "steps:1", "43 08 24 64 32 46", 1],
    [6, "2026-11-09T08:00", "steps:1", "43 08 25 50 28 38", 1],
    [7, "2026-11-09T08:00", "steps:0", "43 08 24 6e 37 4b", 2],
    # Two same-minute batches with the same label: replayed separately, the second wins.
    [8, "2026-11-09T08:01", "hrv:2026-11-09", "39 06 28", 3],
    [9, "2026-11-09T08:01", "hrv:2026-11-09", "39 06 2a", 4],
    [10, "2026-11-09T08:01", "hrv:2026-11-09", "39 07 2c", 4],
    # Big data: one chunk per frame; an unknown frame type is ignored.
    [11, "2026-11-09T08:02", "big:spo2", "bc 2a 01 02 60", 5],
    [12, "2026-11-09T08:02", "big:spo2", "bc 2a 00 03 61", 5],
    [13, "2026-11-09T08:02", "big:temp", "bc 25 01 04 21", 6],  # 33.5 deg C: inside ingest.PLAUSIBLE,
    [14, "2026-11-09T08:02", "big:sleep", "bc 27 01 8a 1e 3c", 7],
    [15, "2026-11-09T08:02", "big:other", "bc 31 00 00 00", 8],
    # A bad label: reported, replay goes on.
    [16, "2026-11-09T08:03", "hr:not-a-day", "15 01 50", 9],
    # A label ingest does not know: nothing written, no error.
    [17, "2026-11-09T08:03", "battery", "03 50", 10],
    # A late-imported older reply (higher id, older synced_at): replayed in id order, so it wins.
    [18, "2026-11-08T08:00", "hr:2026-11-08", "15 0c 3a", 11],
    # A newer night that overlaps the earlier one replaces it.
    [19, "2026-11-10T08:00", "big:sleep", "bc 27 02 8c 14 46", 12],
]

# Derived rows present before the re-parse: the hr row is rebuilt away (and kept in past_samples as
# 'rebuild'), the battery row stays.
BEFORE = [["hr", "2026-11-01T00:00", 99.0], ["battery", "2026-11-09T08:00", 77.0]]

TABLE_QUERIES = {
    "samples": "SELECT kind, ts, value FROM samples ORDER BY kind, ts",
    "sleep_sessions": "SELECT start, end, wake_day FROM sleep_sessions ORDER BY start",
    "sleep_stages": "SELECT session, ts, stage, minutes FROM sleep_stages ORDER BY session, ts",
    "past_samples": "SELECT kind, ts, value, why FROM past_samples ORDER BY kind, ts, value",
    "past_sleep": "SELECT start, end, wake_day, stages, why FROM past_sleep ORDER BY start, end, stages",
}


def build() -> dict:
    db = store.connect(":memory:")
    db.executemany("INSERT INTO raw_packets (id, synced_at, label, hex, batch) VALUES (?,?,?,?,?)", RAW)
    db.executemany("INSERT INTO samples VALUES (?,?,?)", BEFORE)
    db.commit()
    calls = []
    real_ingest, real_p = ingest.ingest, ingest.P

    def recording(db_, label, packets, at):
        calls.append([label, at.isoformat(timespec="minutes"), [bytes(p).hex(" ") for p in packets]])
        return real_ingest(db_, label, packets, at)

    ingest.P, ingest.ingest = FAKE, recording
    try:
        totals = ingest.reparse(db)
    finally:
        ingest.P, ingest.ingest = real_p, real_ingest
    errors = totals.pop("errors", [])
    return {
        "about": "Synthetic. Generated by tools/make_reparse_golden.py from ingest.py; do not edit.",
        "raw": RAW,
        "before": BEFORE,
        "batches": calls,
        "totals": totals,
        # Only "label@synced_at" is compared: the error text after it is host-specific.
        "errors": [e.split(": ", 1)[0] for e in errors],
        "tables": {name: [list(r) for r in db.execute(q)] for name, q in TABLE_QUERIES.items()},
    }


def render(golden: dict) -> str:
    return json.dumps(golden, indent=1, sort_keys=True) + "\n"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--check", action="store_true", help="exit 1 if the stored golden is out of date")
    args = ap.parse_args()
    text = render(build())
    if args.check:
        return 0 if OUT.read_text() == text else 1
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(text)
    print(f"wrote {OUT.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
