"""Generate parser test vectors (input packets + expected output) as JSON.

  .venv/bin/python tools/make_vectors.py            # synthetic -> tests/vectors/
  .venv/bin/python tools/make_vectors.py --private  # real raw_packets -> tests/vectors-private/ (git-ignored)

Synthetic vectors use generated values only. Expected outputs are produced by
the parsers module at the time the vectors are written (the stored ones were
first produced by the earlier private decoder, see docs/PROVENANCE.md);
tests/test_vectors.py checks that parsers.py still reproduces them.
"""
import argparse
import json
import random
import sqlite3
import sys
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "reference"))
import parsers as P  # noqa: E402

FUNCS = {
    "parse_steps": lambda a: P.parse_steps(a["packets"]),
    "parse_hr_log": lambda a: P.parse_hr_log(a["packets"], a["day"]),
    "parse_stress": lambda a: P.parse_stress(a["packets"], a["day"]),
    "parse_hrv": lambda a: P.parse_hrv(a["packets"], a["day"]),
    "reassemble_bigdata": lambda a: P.reassemble_bigdata(a["packets"]),
    "parse_spo2": lambda a: P.parse_spo2(a["frame"], a["now"]),
    "parse_temperature": lambda a: P.parse_temperature(a["frame"], a["now"]),
    "parse_sleep": lambda a: P.parse_sleep(a["frame"], a["now"]),
    "parse_pref": lambda a: P.parse_pref(a["packet"]),
}


# ---------- JSON encoding (shared with tests/test_vectors.py) ----------
def enc(x):
    if isinstance(x, (bytes, bytearray)):
        return {"hex": bytes(x).hex(" ")}
    if isinstance(x, datetime):
        return {"dt": x.isoformat(timespec="minutes")}
    if isinstance(x, (list, tuple)):
        return [enc(v) for v in x]
    if isinstance(x, dict):
        return {k: enc(v) for k, v in x.items()}
    return x


def dec(x):
    if isinstance(x, dict) and set(x) == {"hex"}:
        return bytes.fromhex(x["hex"])
    if isinstance(x, dict) and set(x) == {"dt"}:
        return datetime.fromisoformat(x["dt"])
    if isinstance(x, list):
        return [dec(v) for v in x]
    if isinstance(x, dict):
        return {k: dec(v) for k, v in x.items()}
    return x


def run(func, args):
    try:
        return {"result": enc(FUNCS[func](dec(enc(args))))}
    except Exception as e:  # noqa: BLE001 - recorded as expected behaviour
        return {"raises": type(e).__name__}


# ---------- synthetic packet builders ----------
def u(*b):
    p = bytearray(16)
    p[: len(b)] = bytes(v & 0xFF for v in b)
    p[15] = sum(p[:15]) & 0xFF
    return bytes(p)


def bcd(n):
    return (n // 10) << 4 | n % 10


def frame(typ, payload):
    n = len(payload)
    return bytes([0xBC, typ, n & 0xFF, n >> 8, 0, 0]) + bytes(payload)


def synthetic(rnd):
    D = datetime(2030, 1, 15)          # fictional dates
    NOW = datetime(2030, 1, 15, 9, 30)
    v = []

    def add(name, func, **args):
        v.append({"name": name, "func": func, "args": args})

    # steps
    def step_pkt(y, m, d, q, i, n, cal, st, dist):
        return u(0x43, bcd(y), bcd(m), bcd(d), q, i, n, cal & 255, cal >> 8, st & 255, st >> 8, dist & 255, dist >> 8)
    add("steps_multi_scaled", "parse_steps", packets=[u(0x43, 0xF0, 3, 1)] + [
        step_pkt(30, 1, 15, q, i, 3, rnd.randint(100, 900), rnd.randint(50, 2000), rnd.randint(30, 1500))
        for i, q in enumerate((0, 37, 95))])
    add("steps_unscaled", "parse_steps", packets=[u(0x43, 0xF0, 1, 0), step_pkt(30, 1, 14, 44, 0, 1, 120, 300, 210)])
    add("steps_no_data", "parse_steps", packets=[u(0x43, 0xFF, 0, 1)])
    add("steps_corrupt_bcd_and_slot", "parse_steps", packets=[
        u(0x43, 0xF0, 2, 1), u(0x43, 0x3A, 1, 15, 4, 0, 2, 1, 0, 9, 0, 9, 0), step_pkt(30, 1, 15, 96, 1, 2, 1, 1, 1),
        step_pkt(30, 12, 31, 95, 1, 2, 5, 6, 7)])
    add("steps_short_and_foreign", "parse_steps", packets=[b"\x43\x30\x01", b"", u(0x15, 1), u(0x43, 0xF0)])

    # HR log
    vals = [rnd.choice([0, rnd.randint(45, 140)]) for _ in range(9 + 13 * 3)]
    hr = [u(0x15, 0, 5, 5), u(0x15, 1, 0, 0, 0, 0, *vals[:9])] + \
         [u(0x15, n, *vals[9 + 13 * (n - 2): 9 + 13 * (n - 1)]) for n in range(2, 5)]
    add("hr_full", "parse_hr_log", packets=hr, day=D)
    add("hr_lost_packet_keeps_slots", "parse_hr_log", packets=[hr[0], hr[1], hr[3], hr[4]], day=D)
    add("hr_duplicate_packet", "parse_hr_log", packets=hr + [hr[2]], day=D)
    add("hr_10min_slots", "parse_hr_log", packets=[u(0x15, 0, 2, 10), u(0x15, 1, 0, 0, 0, 0, 61, 0, 63)], day=D)
    add("hr_no_data", "parse_hr_log", packets=[u(0x15, 0xFF)], day=D)
    add("hr_past_midnight_dropped", "parse_hr_log",
        packets=[u(0x15, 0, 200, 30), u(0x15, 4, *([70] * 13)), u(0x15, 5, *([71] * 13))], day=D)  # pkt 5 = slots 48+ -> dropped
    add("hr_ff_value_and_short", "parse_hr_log", packets=[u(0x15, 0, 2, 5), u(0x15, 1, 0, 0, 0, 0, 0xFF, 66), b"\x15"],
        day=D)
    add("hr_day_time_ignored", "parse_hr_log", packets=[u(0x15, 1, 0, 0, 0, 0, 72)], day=datetime(2030, 1, 15, 23, 59))

    # stress / HRV
    for cmd, func, lo, hi in ((0x37, "parse_stress", 1, 100), (0x39, "parse_hrv", 15, 120)):
        s = [rnd.choice([0, rnd.randint(lo, hi)]) for _ in range(12 + 13 * 3)]
        pk = [u(cmd, 0, 4), u(cmd, 1, 30, *s[:12])] + [u(cmd, n, *s[12 + 13 * (n - 2): 12 + 13 * (n - 1)]) for n in (2, 3, 4)]
        add(f"{func}_full_day", func, packets=pk, day=D)
        add(f"{func}_overflow_past_midnight", func, packets=[u(cmd, 5, *([40] * 13))], day=D)
        add(f"{func}_none", func, packets=[u(cmd, 0xFF)], day=D)
        add(f"{func}_ff_values", func, packets=[u(cmd, 1, 30, 0xFF, 33, 0xFF)], day=D)

    # big data reassembly
    f1 = frame(0x27, bytes(rnd.randint(0, 255) for _ in range(40)))
    f2 = frame(0x2A, b"\x00")
    add("big_split_frame", "reassemble_bigdata", packets=[f1[:7], f1[7:20], f1[20:]])
    add("big_two_frames_one_chunk", "reassemble_bigdata", packets=[f1 + f2])
    add("big_incomplete_tail", "reassemble_bigdata", packets=[f2 + f1[:10]])
    add("big_garbage_prefix", "reassemble_bigdata", packets=[b"\x01\x02\x03", f2])

    # SpO2
    def spo2_day(days_ago, hours):
        b = bytearray(48)
        for h, (mn, mx) in hours.items():
            b[2 * h], b[2 * h + 1] = mn, mx
        return bytes([days_ago]) + bytes(b)
    add("spo2_two_days", "parse_spo2", now=NOW, frame=frame(0x2A, spo2_day(1, {0: (95, 98), 3: (96, 97), 23: (94, 99)})
                                                           + spo2_day(0, {1: (97, 98), 5: (0, 99)})))
    add("spo2_empty", "parse_spo2", now=NOW, frame=frame(0x2A, b""))
    add("spo2_truncated_day", "parse_spo2", now=NOW, frame=frame(0x2A, spo2_day(2, {0: (95, 97)})[:9]))
    add("spo2_wrong_type", "parse_spo2", now=NOW, frame=frame(0x25, spo2_day(0, {0: (95, 97)})))

    # temperature
    def temp_day(days_ago, vals):
        b = bytearray(48)
        for i, val in vals.items():
            b[i] = val
        return bytes([days_ago, 0x1E]) + bytes(b)
    add("temp_two_days", "parse_temperature", now=NOW,
        frame=frame(0x25, temp_day(1, {0: 160, 1: 162, 47: 158}) + temp_day(0, {10: 165})))
    add("temp_empty_marker", "parse_temperature", now=NOW, frame=frame(0x25, b"\x00\x1e"))
    add("temp_wrong_type", "parse_temperature", now=NOW, frame=frame(0x27, temp_day(0, {0: 160})))

    # sleep
    def sleep_rec(days_ago, start, end, stages):
        body = bytes(x for st in stages for x in st)
        return bytes([days_ago, 4 + len(body)]) + start.to_bytes(2, "little") + end.to_bytes(2, "little") + body
    night = [(2, 95), (3, 40), (4, 25), (5, 3), (2, 80), (3, 35), (4, 30), (2, 52)]
    add("sleep_cross_midnight", "parse_sleep", now=NOW, frame=frame(0x27, bytes([1]) + sleep_rec(0, 1405, 395, night)))
    add("sleep_two_nights", "parse_sleep", now=NOW, frame=frame(
        0x27, bytes([2]) + sleep_rec(1, 60, 420, [(2, 200), (3, 100), (4, 60)]) + sleep_rec(0, 30, 400, [(2, 200), (2, 170)])))
    add("sleep_zero_and_unknown_stage", "parse_sleep", now=NOW,
        frame=frame(0x27, bytes([1]) + sleep_rec(0, 0, 300, [(2, 100), (4, 0), (9, 50), (3, 150)])))
    add("sleep_empty", "parse_sleep", now=NOW, frame=frame(0x27, b"\x00"))
    add("sleep_truncated_record", "parse_sleep", now=NOW,
        frame=frame(0x27, bytes([2]) + sleep_rec(1, 1380, 360, [(2, 200), (2, 100), (3, 120)]) + bytes([0, 12, 10])))
    add("sleep_bad_minutes", "parse_sleep", now=NOW, frame=frame(0x27, bytes([1]) + sleep_rec(0, 1500, 300, [(2, 60)])))
    add("sleep_wrong_type", "parse_sleep", now=NOW, frame=frame(0x2A, bytes([1]) + sleep_rec(0, 0, 60, [(2, 60)])))

    # prefs
    add("pref_hr", "parse_pref", packet=u(0x16, 1, 1, 30, 5))
    add("pref_hr_off", "parse_pref", packet=u(0x16, 1, 2, 10, 5))
    add("pref_spo2", "parse_pref", packet=u(0x2C, 1, 1, 0x1E))
    add("pref_stress_off", "parse_pref", packet=u(0x36, 1, 0))
    add("pref_hrv", "parse_pref", packet=u(0x38, 1, 1))
    add("pref_temp", "parse_pref", packet=u(0x3A, 3, 1, 1))
    add("pref_not_a_pref", "parse_pref", packet=u(0x43, 0xFF))

    # random fuzz (must not raise)
    for i in range(10):
        add(f"fuzz_steps_{i}", "parse_steps", packets=[bytes(rnd.randint(0, 255) for _ in range(rnd.randint(0, 20)))
                                                       for _ in range(3)])
        add(f"fuzz_sleep_{i}", "parse_sleep", now=NOW,
            frame=frame(0x27, bytes(rnd.randint(0, 255) for _ in range(rnd.randint(0, 60)))))
    return v


def private(db_path):
    """Vectors from real captures: grouped exactly as ingest.py replays them."""
    db = sqlite3.connect(db_path)
    batches = []
    for synced_at, label, stored, batch in db.execute(
            "SELECT synced_at, label, hex, COALESCE(batch, -id) FROM raw_packets ORDER BY id"):
        key = (batch if batch > 0 else (synced_at, label), synced_at, label)
        if not batches or batches[-1][0] != key:
            batches.append([key, synced_at, label, []])
        # BLOB rows (since 2026-12) hold the bytes; older rows hold spaced hex text.
        batches[-1][3].append(bytes(stored) if isinstance(stored, bytes) else bytes.fromhex(stored))
    v = []
    for i, (_k, synced_at, label, pk) in enumerate(batches):
        kind, _, arg = label.partition(":")
        at = datetime.fromisoformat(synced_at)
        if kind == "steps":
            v.append({"name": f"real_{i}_{label}", "func": "parse_steps", "args": {"packets": pk}})
        elif kind in ("hr", "hrv", "stress"):
            func = {"hr": "parse_hr_log", "hrv": "parse_hrv", "stress": "parse_stress"}[kind]
            v.append({"name": f"real_{i}_{label}", "func": func, "args": {"packets": pk, "day": datetime.fromisoformat(arg)}})
        elif kind == "big":
            v.append({"name": f"real_{i}_{label}_reassemble", "func": "reassemble_bigdata", "args": {"packets": pk}})
            for j, f in enumerate(P.reassemble_bigdata(pk)):
                func = {0x2A: "parse_spo2", 0x25: "parse_temperature", 0x27: "parse_sleep"}.get(f[1])
                if func:
                    v.append({"name": f"real_{i}_{label}_{j}", "func": func, "args": {"frame": f, "now": at}})
    return v


def write(vectors, out_dir: Path):
    out_dir.mkdir(parents=True, exist_ok=True)
    by_func = {}
    for vec in vectors:
        by_func.setdefault(vec["func"], []).append(
            {"name": vec["name"], "args": enc(vec["args"]), "expect": run(vec["func"], vec["args"])})
    for func, items in by_func.items():
        (out_dir / f"{func}.json").write_text(json.dumps(items, indent=1) + "\n")
    return sum(len(x) for x in by_func.values()), sorted(by_func)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--private", action="store_true")
    a = ap.parse_args()
    if a.private:
        n, funcs = write(private(ROOT / "ring.db"), ROOT / "tests" / "vectors-private")
    else:
        n, funcs = write(synthetic(random.Random(2030)), ROOT / "tests" / "vectors")
    print(f"wrote {n} vectors for {len(funcs)} functions: {', '.join(funcs)}")
