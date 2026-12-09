"""Write the RingKit store golden: a script of store.py writes and what the tables hold afterwards.

  .venv/bin/python tools/make_store_golden.py          # writes ios/RingKit/Tests/Golden/store_ops.json
  .venv/bin/python tools/make_store_golden.py --check  # exits 1 if the file is out of date

Every value is made up. The script covers the rules RingStore must keep exactly as store.py does:
upserts per (kind, ts), a new sleep session replacing every session it overlaps or that has the same
start, stages and all (with stage starts filled in from the previous stage), one batch number per raw reply batch, a failed sync run never
overwriting a successful run of the same minute, battery readings per (ts, source), and the
morning note. After the script: every table's rows, plus series(), sleep_for_day(), day_metrics(),
synced_ok_since(), battery_history() and add_raw()'s batch numbers. RingStore's tests replay the
same script and compare.
"""
import argparse
import json
import sys
from datetime import date, datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
import store  # noqa: E402

OUT = ROOT / "ios" / "RingKit" / "Tests" / "Golden" / "store_ops.json"


def T(text):
    return datetime.fromisoformat(text) if text is not None else None


# The script. Times are naive wall-clock minutes. All values are synthetic.
OPS = [
    {"op": "series", "kind": "hr", "rows": [["2026-11-09T23:30", 64], ["2026-11-10T01:00", 52],
                                            ["2026-11-10T03:00", 49], ["2026-11-10T07:30", 70]]},
    # Same slot again: the newer value wins.
    {"op": "series", "kind": "hr", "rows": [["2026-11-10T03:00", 48], ["2026-11-10T12:00", 75]]},
    {"op": "series", "kind": "hrv", "rows": [["2026-11-10T01:00", 41], ["2026-11-10T02:30", 47]]},
    {"op": "series", "kind": "temp", "rows": [["2026-11-10T02:00", 35.7], ["2026-11-10T02:30", 35.8]]},
    # A night of three readings whose mean needs Python's compensated sum(): 35.0 + 35.1 + 35.1 is
    # 105.2 with sum() but 105.19999999999999 added left to right, so a plain sum gets the last digit wrong.
    {"op": "series", "kind": "temp", "rows": [["2026-11-11T01:00", 35.0], ["2026-11-11T02:00", 35.1],
                                              ["2026-11-11T03:00", 35.1]]},
    {"op": "series", "kind": "spo2", "rows": [["2026-11-10T02:00", 96], ["2026-11-10T03:00", 97]]},
    {"op": "series", "kind": "stress", "rows": [["2026-11-10T10:00", 31], ["2026-11-10T10:30", 44],
                                                ["2026-11-11T10:00", 20]]},
    {"op": "series", "kind": "battery", "rows": [["2026-11-10T08:00", 81]]},
    {"op": "steps", "rows": [["2026-11-10T09:00", 180, 90, 120], ["2026-11-10T09:15", 120, 60, 85],
                             ["2026-11-10T14:00", 400, 200, 300], ["2026-11-11T08:00", 50, 20, 30]]},
    {"op": "steps", "rows": [["2026-11-10T09:15", 130, 65, 90]]},
    # A night, then a revised version of it that overlaps (replaces it), then a second night.
    {"op": "sleep", "sessions": [
        {"start": "2026-11-09T23:10", "end": "2026-11-10T06:40",
         "stages": [[None, "light", 30], [None, "deep", 60], ["2026-11-10T00:45", "rem", 25], [None, "awake", 5]]}]},
    {"op": "sleep", "sessions": [
        {"start": "2026-11-09T23:20", "end": "2026-11-10T06:50",
         "stages": [[None, "light", 40], [None, "deep", 70], ["2026-11-10T01:15", "rem", 30], [None, "light", 270]]},
        {"start": "2026-11-10T13:00", "end": "2026-11-10T13:40", "stages": [[None, "light", 40]]}]},
    {"op": "sleep", "sessions": [
        {"start": "2026-11-10T22:50", "end": "2026-11-11T06:00", "stages": [[None, "deep", 90]]}]},
    # A night stored again with the same start replaces the stored one and all of its stages, also when either
    # copy has no length (an overlap alone never finds a stored session with the same start then): both of no
    # length, then no length followed by 60 minutes. 60 minutes followed by no length is refused (more than
    # NIGHT_DROP_LIMIT_MINUTES shorter), so the 60 minutes stay and the copy goes to past_sleep.
    {"op": "sleep", "sessions": [
        {"start": "2026-11-12T05:00", "end": "2026-11-12T05:00", "stages": [[None, "light", 30], [None, "deep", 20]]}]},
    {"op": "sleep", "sessions": [
        {"start": "2026-11-12T05:00", "end": "2026-11-12T05:00", "stages": [[None, "rem", 15]]}]},
    {"op": "sleep", "sessions": [
        {"start": "2026-11-13T14:00", "end": "2026-11-13T15:00", "stages": [[None, "light", 40], [None, "deep", 20]]}]},
    {"op": "sleep", "sessions": [
        {"start": "2026-11-13T14:00", "end": "2026-11-13T14:00", "stages": [[None, "rem", 10]]}]},
    {"op": "sleep", "sessions": [
        {"start": "2026-11-13T16:00", "end": "2026-11-13T16:00", "stages": [[None, "light", 30], [None, "deep", 20]]}]},
    {"op": "sleep", "sessions": [
        {"start": "2026-11-13T16:00", "end": "2026-11-13T17:00", "stages": [[None, "awake", 60]]}]},
    # Bad data over good (#127): a zero never replaces a real reading (nor does a blank, NULL, on the Mac);
    # a real one replaces a zero.
    {"op": "series", "kind": "hr", "rows": [["2026-11-10T01:00", 0], ["2026-11-10T07:30", 0],
                                            ["2026-11-10T09:00", 0]]},
    {"op": "series", "kind": "hr", "rows": [["2026-11-10T09:00", 66], ["2026-11-10T09:05", 0]]},
    {"op": "steps", "rows": [["2026-11-10T14:00", 0, 0, 0], ["2026-11-10T09:00", 190, 0, 125]]},
    # A real value sent again unchanged adds nothing to past_samples; a third value adds the second.
    {"op": "series", "kind": "hrv", "rows": [["2026-11-10T01:00", 41], ["2026-11-10T02:30", 50]]},
    {"op": "series", "kind": "hrv", "rows": [["2026-11-10T02:30", 52]]},
    # A night of 8 h, a copy cut to 6 h (refused), a copy 30 min shorter (replaces it), the same copy again
    # (nothing new in past_sleep), and the refused copy once more (already in past_sleep: one row).
    {"op": "sleep", "sessions": [
        {"start": "2026-11-14T23:00", "end": "2026-11-15T07:00", "stages": [[None, "light", 300], [None, "deep", 180]]}]},
    {"op": "sleep", "sessions": [
        {"start": "2026-11-14T23:00", "end": "2026-11-15T05:00", "stages": [[None, "light", 360]]}]},
    {"op": "sleep", "sessions": [
        {"start": "2026-11-14T23:30", "end": "2026-11-15T07:00", "stages": [[None, "light", 270], [None, "deep", 180]]}]},
    {"op": "sleep", "sessions": [
        {"start": "2026-11-14T23:30", "end": "2026-11-15T07:00", "stages": [[None, "light", 270], [None, "deep", 180]]}]},
    {"op": "sleep", "sessions": [
        {"start": "2026-11-14T23:00", "end": "2026-11-15T05:00", "stages": [[None, "light", 360]]}]},
    {"op": "raw", "synced_at": "2026-11-10T08:00", "label": "steps:0",
     "packets": ["43 f0 05 01 00 00 00 00 00 00 00 00 00 00 00 39", "43 ff"]},
    {"op": "raw", "synced_at": "2026-11-10T08:00", "label": "steps:0", "packets": ["43 ff"]},
    {"op": "raw", "synced_at": "2026-11-10T08:01", "label": "hr:2026-11-10", "packets": []},
    {"op": "raw", "synced_at": "2026-11-10T08:01", "label": "big:spo2", "packets": ["bc 2a 00 00 00 00", ""]},
    # Identical big:spo2 reply on the same day is deduplicated (returns the same batch, no duplicate rows).
    {"op": "raw", "synced_at": "2026-11-10T20:00", "label": "big:spo2", "packets": ["bc 2a 00 00 00 00", ""]},
    {"op": "run", "ts": "2026-11-10T08:02", "status": "ok", "battery": 81, "notes": {"steps": 4}},
    {"op": "run", "ts": "2026-11-10T08:02", "status": "failed", "battery": None, "notes": {"error": "x"}},
    {"op": "run", "ts": "2026-11-11T08:02", "status": "failed", "battery": None, "notes": {"error": "y"}},
    {"op": "run", "ts": "2026-11-11T08:02", "status": "ok", "battery": 70, "notes": {}},
    {"op": "run", "ts": "2026-11-12T08:02", "status": "failed", "battery": 65, "notes": {"error": "z"}},
    {"op": "battery", "ts": "2026-11-10T08:00", "percent": 81, "charging": False, "source": "sync"},
    {"op": "battery", "ts": "2026-11-10T08:00", "percent": 80, "charging": None, "source": "sync"},
    {"op": "battery", "ts": "2026-11-10T08:00", "percent": 82, "charging": True, "source": "probe"},
    {"op": "battery", "ts": "2026-11-09T20:00", "percent": 90, "charging": None, "source": "sync"},
    {"op": "note", "row": {"day": "2026-11-10", "created_at": "2026-11-10T08:05", "facts": "{\"a\": 1}",
                           "note_values": "{\"values\": {}, \"local\": {}}", "plain": "A calm night.",
                           "fixed": "", "source": "plain", "ai_text": None, "reason": "no_tool",
                           "sent": None, "sent_instructions": None, "sent_at": None}},
]

TABLE_QUERIES = {
    "samples": "SELECT kind, ts, value FROM samples ORDER BY kind, ts",
    "sleep_sessions": "SELECT start, end, wake_day FROM sleep_sessions ORDER BY start",
    "sleep_stages": "SELECT session, ts, stage, minutes FROM sleep_stages ORDER BY session, ts",
    "raw_packets": "SELECT id, synced_at, label, hex, batch FROM raw_packets ORDER BY id",
    "sync_runs": "SELECT synced_at, battery, notes, status FROM sync_runs ORDER BY synced_at",
    "battery_log": "SELECT ts, percent, charging, source FROM battery_log ORDER BY ts, source",
    "morning_notes": "SELECT day, created_at, facts, note_values, plain, fixed, source, ai_text, reason, "
                     "sent, sent_instructions, sent_at FROM morning_notes ORDER BY day",
    "past_samples": "SELECT kind, ts, value, why FROM past_samples ORDER BY kind, ts, value",
    "past_sleep": "SELECT start, end, wake_day, stages, why FROM past_sleep ORDER BY start, end, stages",
}

SERIES_QUERIES = [["hr", "2026-11-10T00:00", "2026-11-10T07:30"], ["steps", "2026-11-10T00:00", "2026-11-11T00:00"],
                  ["nothing", "2026-11-10T00:00", "2026-11-11T00:00"]]
DAYS = ["2026-11-09", "2026-11-10", "2026-11-11", "2026-11-12", "2026-11-13", "2026-11-15"]
SYNCED_SINCE = ["2026-11-10T08:02", "2026-11-10T08:03", "2026-11-11T08:02", "2026-11-12T00:00"]
BATTERY_SINCE = [None, "2026-11-10T00:00"]


def apply(db, op) -> object:
    kind = op["op"]
    if kind == "series":
        return store.upsert_series(db, op["kind"], [(T(t), v) for t, v in op["rows"]])
    if kind == "steps":
        return store.upsert_steps(db, [(T(r[0]), r[1], r[2], r[3]) for r in op["rows"]])
    if kind == "sleep":
        return store.upsert_sleep(db, [{"start": T(s["start"]), "end": T(s["end"]),
                                        "stages": [(T(ts), st, m) for ts, st, m in s["stages"]]}
                                       for s in op["sessions"]])
    if kind == "raw":
        return store.add_raw(db, T(op["synced_at"]), op["label"], [bytes.fromhex(p) for p in op["packets"]])
    if kind == "run":
        return store.record_run(db, T(op["ts"]), op["status"], op["battery"], op["notes"])
    if kind == "battery":
        return store.add_battery(db, T(op["ts"]), op["percent"], op["charging"], op["source"])
    if kind == "note":
        return store.save_note(db, op["row"])
    raise ValueError(kind)


def iso(t):
    return t.isoformat(timespec="minutes")


def sleep_json(s):
    if s is None:
        return None
    return {"start": iso(s["start"]), "end": iso(s["end"]),
            "stages": [[iso(t), st, m] for t, st, m in s["stages"]]}


def build() -> dict:
    db = store.connect(":memory:")
    for op in OPS:
        # json.dumps(notes) is exactly what record_run stores; the Swift side passes this text.
        if op["op"] == "run":
            op["notes_json"] = json.dumps(op["notes"], default=str)
    results = [apply(db, op) for op in OPS]
    tables = {
        name: [[v.hex(" ") if isinstance(v, (bytes, bytearray)) else v for v in r] for r in db.execute(q)]
        for name, q in TABLE_QUERIES.items()
    }
    series = [[k, a, b, [[iso(t), v] for t, v in store.series(db, k, T(a), T(b))]] for k, a, b in SERIES_QUERIES]
    metrics = []
    for d in DAYS:
        m = store.day_metrics(db, date.fromisoformat(d))
        m["sleep"] = sleep_json(m["sleep"])
        metrics.append(m)
    return {
        "about": "Synthetic. Generated by tools/make_store_golden.py from store.py; do not edit.",
        "ops": OPS,
        "raw_batches": [r for op, r in zip(OPS, results) if op["op"] == "raw"],
        "tables": tables,
        "series": series,
        "sleep_for_day": {d: sleep_json(store.sleep_for_day(db, date.fromisoformat(d))) for d in DAYS},
        "day_metrics": metrics,
        "synced_ok_since": [[s, store.synced_ok_since(db, T(s))] for s in SYNCED_SINCE],
        "battery_history": [[s, [[iso(t), p, c, src] for t, p, c, src in store.battery_history(db, T(s))]]
                            for s in BATTERY_SINCE],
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
