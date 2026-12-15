"""Write the RingDecode golden files for the Swift package (ios/RingKit).

  python tools/make_decode_golden.py           # write ios/RingKit/Tests/RingDecodeTests/Golden/*.json
  python tools/make_decode_golden.py --check   # exit 1 if the stored files differ from a fresh run

Every expected output comes from running parsers.py. The inputs are synthetic only:

- vectors.json        every case in tests/vectors/*.json (synthetic, see docs/PROVENANCE.md); the
                      stored expectation is checked against parsers.py before it is written
- decoder_notes.json  every distinguishing input in docs/DECODER-NOTES.md (all 41 rows), read from
                      the table and evaluated with the `uart`/`frame` builders the notes describe
- extras.json         hand-made sweeps (temperature and SpO2 rounding, slot edges, date edges)
- random.json         seeded random inputs (random.Random(7)) shaped like ring replies, for a
                      differential check of the whole decoder

Real ring data (ring.db, backups, exports, logs, tests/vectors-private/) is never read.
"""
import argparse
import ast
import json
import operator
import random
import re
import sys
from datetime import date, datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "reference"))
import parsers as P  # noqa: E402

OUT = ROOT / "ios" / "RingKit" / "Tests" / "RingDecodeTests" / "Golden"
VECTORS = ROOT / "tests" / "vectors"
NOTES = ROOT / "docs" / "DECODER-NOTES.md"

CALL = {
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
# Positional argument names of each function, for calls recorded from the notes.
ARGS = {
    "parse_steps": ["packets"], "reassemble_bigdata": ["packets"],
    "parse_hr_log": ["packets", "day"], "parse_stress": ["packets", "day"], "parse_hrv": ["packets", "day"],
    "parse_spo2": ["frame", "now"], "parse_temperature": ["frame", "now"], "parse_sleep": ["frame", "now"],
    "parse_pref": ["packet"],
}


# ------------------------------------------------------------ JSON form


def dec(x):
    """The JSON form of tests/vectors back to Python values."""
    if isinstance(x, dict) and set(x) == {"hex"}:
        return bytes.fromhex(x["hex"])
    if isinstance(x, dict) and set(x) == {"dt"}:
        return datetime.fromisoformat(x["dt"])
    if isinstance(x, list):
        return [dec(v) for v in x]
    if isinstance(x, dict):
        return {k: dec(v) for k, v in x.items()}
    return x


def norm(x):
    """Python values to the JSON form: bytes -> {"hex"}, datetimes and dates -> {"dt"}, tuples -> lists."""
    if isinstance(x, (bytes, bytearray)):
        return {"hex": bytes(x).hex(" ")}
    if isinstance(x, datetime):
        return {"dt": x.isoformat(timespec="minutes")}
    if isinstance(x, date):
        return {"dt": datetime(x.year, x.month, x.day).isoformat(timespec="minutes")}
    if isinstance(x, (list, tuple)):
        return [norm(v) for v in x]
    if isinstance(x, dict):
        return {k: norm(v) for k, v in x.items()}
    return x


def run(func, args):
    """{"result": ...} or {"raises": "<exception name>"} for one call."""
    try:
        return {"result": norm(CALL[func](args))}
    except Exception as error:  # parse_pref's ValueError is part of the contract
        return {"raises": type(error).__name__}


def case(name, func, args):
    return {"name": name, "func": func, "args": norm(args), "expect": run(func, args)}


# ------------------------------------------------------------ builders (DECODER-NOTES notation)


def uart(*data: int) -> bytes:
    """A 16-byte UART packet: command + payload, zero padded, checksum in byte 15."""
    body = bytes(data) + bytes(15 - len(data))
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


# ------------------------------------------------------------ sources


def vector_cases():
    cases = []
    for path in sorted(VECTORS.glob("*.json")):
        for vec in json.loads(path.read_text()):
            func = path.stem
            got = run(func, dec(vec["args"]))
            if got != vec["expect"]:
                raise SystemExit(f"{path.name}/{vec['name']}: parsers.py no longer matches the stored vector")
            cases.append({"name": f"{func}/{vec['name']}", "func": func, "args": vec["args"], "expect": got})
    return cases


_SAFE_BINOPS = {
    ast.Add: operator.add,
    ast.Sub: operator.sub,
    ast.Mult: operator.mul,
    ast.FloorDiv: operator.floordiv,
    ast.Mod: operator.mod,
}
_SAFE_UNARYOPS = {
    ast.UAdd: operator.pos,
    ast.USub: operator.neg,
}


def _safe_eval_expr(expr: str, namespace: dict):
    """Evaluate a small allowlisted AST subset for DECODER-NOTES.md inputs (never calls eval())."""
    tree = ast.parse(expr, mode="eval")

    def walk(node):
        if isinstance(node, ast.Expression):
            return walk(node.body)
        if isinstance(node, ast.Constant):
            return node.value
        if isinstance(node, ast.Name):
            if node.id not in namespace:
                raise RuntimeError(f"disallowed name in DECODER-NOTES expression: {node.id!r}")
            return namespace[node.id]
        if isinstance(node, ast.List):
            return [walk(e) for e in node.elts]
        if isinstance(node, ast.Tuple):
            return tuple(walk(e) for e in node.elts)
        if isinstance(node, ast.UnaryOp) and type(node.op) in _SAFE_UNARYOPS:
            return _SAFE_UNARYOPS[type(node.op)](walk(node.operand))
        if isinstance(node, ast.BinOp) and type(node.op) in _SAFE_BINOPS:
            return _SAFE_BINOPS[type(node.op)](walk(node.left), walk(node.right))
        if isinstance(node, ast.Subscript):
            target = walk(node.value)
            if isinstance(node.slice, ast.Slice):
                lo = None if node.slice.lower is None else walk(node.slice.lower)
                hi = None if node.slice.upper is None else walk(node.slice.upper)
                st = None if node.slice.step is None else walk(node.slice.step)
                return target[slice(lo, hi, st)]
            return target[walk(node.slice)]
        if isinstance(node, ast.Attribute):
            if isinstance(node.value, ast.Name) and node.value.id == "bytes" and node.attr == "fromhex":
                return bytes.fromhex
            raise RuntimeError(f"disallowed attribute access: {ast.dump(node)}")
        if isinstance(node, ast.Call):
            if node.keywords:
                raise RuntimeError(f"keyword arguments not allowed: {expr!r}")
            fn = walk(node.func)
            if not callable(fn):
                raise RuntimeError(f"non-callable in DECODER-NOTES expression: {expr!r}")
            return fn(*(walk(a) for a in node.args))
        raise RuntimeError(f"disallowed AST node {type(node).__name__} in: {expr!r}")

    return walk(tree)


def note_cases():
    """Evaluate every distinguishing input of docs/DECODER-NOTES.md and record each decoder call."""
    cases = []
    rows = 0
    for line in NOTES.read_text(encoding="utf-8").splitlines():
        match = re.match(r"\|\s*(\d+)\s*\|", line)
        if not match:
            continue
        rows += 1
        row = int(match.group(1))
        calls = []

        def recorder(name):
            def call(*positional):
                args = dict(zip(ARGS[name], positional))
                calls.append((name, args))
                return CALL[name](args)
            return call

        namespace = {name: recorder(name) for name in CALL}
        namespace.update(uart=uart, frame=frame, bytes=bytes, datetime=datetime, date=date,
                         d=datetime(2024, 3, 10))
        found = 0
        for span in re.findall(r"`([^`]+)`", line):
            if not span.startswith(tuple(CALL)):
                continue
            found += 1
            try:
                _safe_eval_expr(span, namespace)
            except ValueError:
                pass  # parse_pref raising is recorded below as "raises"
        if not found:
            raise SystemExit(f"DECODER-NOTES row {row}: no input found")
        for index, (name, args) in enumerate(calls):
            cases.append(case(f"note{row:02d}-{index + 1}", name, args))
    if rows != 41:
        raise SystemExit(f"DECODER-NOTES: expected 41 rows, found {rows}")
    return cases


def extra_cases():
    d = datetime(2030, 1, 15)
    cases = []
    # Temperature: every byte value, so the 0.1 rounding is checked for all 255 readings.
    for start in (1, 49, 97, 145, 193, 241):
        values = [v for v in range(start, start + 48) if v <= 255]
        payload = bytes([0, 0]) + bytes(values) + bytes(48 - len(values))
        cases.append(case(f"temperature_all_values_{start}", "parse_temperature",
                          {"frame": frame(0x25, payload), "now": d}))
    # SpO2: every sum parity and halves that round to even (96.5 -> 96, 97.5 -> 98).
    pairs = [(95, 98), (96, 97), (97, 98), (1, 2), (2, 3), (254, 255), (255, 255), (1, 1), (0, 9), (9, 0)]
    pairs += [(lo, lo + k) for lo in (60, 61) for k in range(0, 13)]
    for i in range(0, len(pairs), 24):
        chunk = pairs[i:i + 24]
        payload = bytes([1]) + bytes(b for pair in chunk for b in pair) + bytes(2 * (24 - len(chunk)))
        cases.append(case(f"spo2_rounding_{i // 24}", "parse_spo2", {"frame": frame(0x2A, payload), "now": d}))
    # HR slot lengths 1..255 against slots near 24:00.
    for minutes in (1, 3, 5, 7, 11, 13, 17, 29, 60, 97, 255):
        packets = [uart(0x15, 0, 24, minutes)] + [uart(0x15, sub, *range(1 + sub, 14 + sub)) for sub in range(1, 25)]
        cases.append(case(f"hr_slot_minutes_{minutes}", "parse_hr_log", {"packets": packets, "day": d}))
    # Day edges: the first and last representable days.
    for when in (datetime(1, 1, 1), datetime(1, 1, 2), datetime(9999, 12, 31), datetime(9999, 12, 30, 23, 59)):
        tag = f"{when.year}{when.month:02d}{when.day:02d}"   # strftime("%Y") gives "1" on Linux, "0001" on macOS
        cases.append(case(f"edge_spo2_{tag}", "parse_spo2",
                          {"frame": frame(0x2A, bytes([3, 95, 97]) + bytes(46) + bytes([0, 90, 92])), "now": when}))
        cases.append(case(f"edge_temperature_{tag}", "parse_temperature",
                          {"frame": frame(0x25, bytes([2, 0]) + bytes([5]) * 48 + bytes([0, 0]) + bytes([7]) * 48),
                           "now": when}))
        sleep = bytes([2, 0, 8, 0x9F, 5, 0x1E, 0, 2, 0xFF, 3, 0xFF, 1, 6, 30, 0, 20, 0, 5, 10])
        cases.append(case(f"edge_sleep_{tag}", "parse_sleep", {"frame": frame(0x27, sleep), "now": when}))
        cases.append(case(f"edge_stress_{tag}", "parse_stress",
                          {"packets": [uart(0x37, 1, 0x1E, *range(40, 52))], "day": when}))
    # Steps: dates across the BCD range, leap days, and the calorie scale.
    for ymd in ((0x00, 0x01, 0x01), (0x99, 0x12, 0x31), (0x24, 0x02, 0x29), (0x23, 0x02, 0x29), (0x00, 0x02, 0x29),
                (0x1A, 0x01, 0x01), (0x24, 0x00, 0x10), (0x24, 0x13, 0x10), (0x24, 0x04, 0x31), (0x24, 0x03, 0x00)):
        for flag in (0, 1):
            packets = [uart(0x43, 0xF0, 3, flag), uart(0x43, *ymd, 95, 0, 1, 0xFF, 0xFF, 0x34, 0x12, 0xFF, 0xFF),
                       uart(0x43, *ymd, 96, 0, 1, 1, 0, 1, 0, 1, 0)]
            cases.append(case(f"steps_{bytes(ymd).hex()}_{flag}", "parse_steps", {"packets": packets}))
    # Sleep labels for every code 0..255, all on one night.
    stage_bytes = bytes(b for code in range(256) for b in (code, 1))
    for part in range(0, 256, 100):
        chunk = stage_bytes[2 * part:2 * (part + 100)]
        record = bytes([0, 4 + len(chunk), 0x9F, 5, 0x1E, 0]) + chunk
        cases.append(case(f"sleep_labels_{part}", "parse_sleep", {"frame": frame(0x27, bytes([1]) + record), "now": d}))
    # Settings: every command id with each flag value.
    for cmd in range(256):
        cases.append(case(f"pref_{cmd:02x}", "parse_pref", {"packet": uart(cmd, 1, cmd & 3, 30, 5)}))
    for cmd in (0x16, 0x2C, 0x36, 0x38, 0x3A, 0x96):
        for n in range(0, 5):
            cases.append(case(f"pref_{cmd:02x}_len{n}", "parse_pref", {"packet": uart(cmd, 1, 1, 1, 5)[:n]}))
    return cases


# ------------------------------------------------------------ seeded random inputs


def random_cases(count_per_func: int = 120):
    rng = random.Random(7)
    days = [datetime(1, 1, 1), datetime(1, 1, 3), datetime(9999, 12, 31, 12), datetime(9999, 12, 29)]

    def a_day():
        if rng.random() < 0.15:
            return rng.choice(days)
        return datetime(rng.randint(2000, 2099), rng.randint(1, 12), rng.randint(1, 28), rng.randint(0, 23))

    def chop(data: bytes) -> bytes:
        r = rng.random()
        if r < 0.1:
            return data[:rng.randint(0, len(data))]
        if r < 0.15:
            return data + bytes(rng.randint(0, 255) for _ in range(rng.randint(1, 4)))
        return data

    def any_bytes(n):
        return bytes(rng.randint(0, 255) for _ in range(n))

    def bcd(v):
        return (v // 10) << 4 | v % 10

    def series_packet(cmd):
        r = rng.random()
        if r < 0.1:
            return chop(uart(rng.choice([cmd, cmd, 0x15, 0x37, 0x39, 0x43, rng.randint(0, 255)]), *any_bytes(14)))
        if r < 0.2:
            return chop(uart(cmd, 0, rng.randint(0, 30), rng.choice([0, 1, 5, 7, 30, rng.randint(0, 255)])))
        if r < 0.25:
            return chop(uart(cmd, 0xFF))
        sub = rng.choice([1, 1, 2, 3, rng.randint(1, 30), rng.randint(0, 255)])
        values = [rng.choice([0, 0xFF, rng.randint(1, 254), rng.randint(40, 120)]) for _ in range(13)]
        return chop(uart(cmd, sub, *values))

    def steps_packet():
        r = rng.random()
        if r < 0.1:
            return chop(uart(0x43, 0xF0, rng.randint(0, 9), rng.choice([0, 1, 1, 2])))
        if r < 0.15:
            return chop(uart(0x43, 0xFF))
        if r < 0.2:
            return chop(uart(rng.randint(0, 255), *any_bytes(14)))
        if rng.random() < 0.8:
            ymd = [bcd(rng.randint(0, 99)), bcd(rng.randint(1, 12)), bcd(rng.randint(1, 31))]
        else:
            ymd = list(any_bytes(3))
        slot = rng.choice([rng.randint(0, 95), rng.randint(0, 95), rng.randint(90, 255)])
        return chop(uart(0x43, *ymd, slot, rng.randint(0, 9), rng.randint(0, 9), *any_bytes(6)))

    def big_frame(kind):
        if kind == 0x2A:
            blocks = rng.randint(0, 4)
            payload = b"".join(bytes([rng.choice([0, 1, 2, 3, rng.randint(0, 255)])]) +
                               bytes(rng.choice([0, rng.randint(70, 100), rng.randint(0, 255)]) for _ in range(48))
                               for _ in range(blocks))
            payload = payload[:rng.randint(0, len(payload))] if rng.random() < 0.3 else payload
        elif kind == 0x25:
            blocks = rng.randint(0, 4)
            payload = b"".join(bytes([rng.choice([0, 1, 2, rng.randint(0, 255)]), rng.randint(0, 255)]) +
                               bytes(rng.choice([0, rng.randint(100, 180), rng.randint(0, 255)]) for _ in range(48))
                               for _ in range(blocks))
            payload = payload[:rng.randint(0, len(payload))] if rng.random() < 0.3 else payload
        else:
            records = b""
            n = rng.randint(0, 4)
            for _ in range(n):
                stages = bytes(b for _ in range(rng.randint(0, 8))
                               for b in (rng.choice([2, 3, 4, 5, rng.randint(0, 255)]), rng.choice([0, rng.randint(1, 255)])))
                if rng.random() < 0.2:
                    stages += any_bytes(1)
                start = rng.randint(0, 0xFFFF) if rng.random() < 0.05 else rng.choice([rng.randint(0, 1439),
                                                                                      rng.randint(1300, 1439)])
                end = rng.randint(0, 0xFFFF) if rng.random() < 0.05 else rng.choice([rng.randint(0, 1439),
                                                                                    rng.randint(0, 600)])
                length = 4 + len(stages)
                if rng.random() < 0.05:
                    length = rng.randint(0, 255)
                records += bytes([rng.choice([0, 1, 2, 6, rng.randint(0, 255)]), length,
                                  start & 0xFF, start >> 8, end & 0xFF, end >> 8]) + stages
            payload = bytes([rng.choice([n, n, rng.randint(0, 255)])]) + records
            payload = payload[:rng.randint(0, len(payload))] if rng.random() < 0.2 else payload
        out = frame(rng.choice([kind] * 6 + [0x25, 0x27, 0x2A, rng.randint(0, 255)]), payload)
        if rng.random() < 0.15:
            out = out[:rng.randint(0, len(out))]
        if rng.random() < 0.1:
            n = rng.randint(0, 0xFFFF)
            out = out[:2] + bytes([n & 0xFF, n >> 8]) + out[4:] if len(out) >= 4 else out
        return out

    cases = []
    for i in range(count_per_func):
        packets = [steps_packet() for _ in range(rng.randint(0, 8))]
        cases.append(case(f"random_steps_{i}", "parse_steps", {"packets": packets}))
    for func, cmd in (("parse_hr_log", 0x15), ("parse_stress", 0x37), ("parse_hrv", 0x39)):
        for i in range(count_per_func):
            packets = [series_packet(cmd) for _ in range(rng.randint(0, 10))]
            cases.append(case(f"random_{func}_{i}", func, {"packets": packets, "day": a_day()}))
    for func, kind in (("parse_spo2", 0x2A), ("parse_temperature", 0x25), ("parse_sleep", 0x27)):
        for i in range(count_per_func):
            cases.append(case(f"random_{func}_{i}", func, {"frame": big_frame(kind), "now": a_day()}))
    for i in range(count_per_func):
        stream = b"".join(rng.choice([big_frame(rng.choice([0x25, 0x27, 0x2A])), any_bytes(rng.randint(0, 6)),
                                      bytes([0xBC])]) for _ in range(rng.randint(0, 5)))
        chunks, position = [], 0
        while position < len(stream):
            size = rng.randint(1, 40)
            chunks.append(stream[position:position + size])
            position += size
        if rng.random() < 0.1:
            chunks.append(b"")
        cases.append(case(f"random_reassemble_{i}", "reassemble_bigdata", {"packets": chunks}))
    for i in range(count_per_func):
        cmd = rng.choice([0x16, 0x2C, 0x36, 0x38, 0x3A, rng.randint(0, 255)])
        packet = uart(cmd, *any_bytes(14))[:rng.choice([16, 16, rng.randint(0, 16)])]
        cases.append(case(f"random_pref_{i}", "parse_pref", {"packet": packet}))
    return cases


# ------------------------------------------------------------ output


def dump(cases) -> str:
    """One case per line, so diffs stay readable."""
    return "[\n" + ",\n".join(json.dumps(c, ensure_ascii=True, sort_keys=True) for c in cases) + "\n]\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true", help="compare with the stored files instead of writing")
    options = parser.parse_args()
    files = {
        "vectors.json": vector_cases(),
        "decoder_notes.json": note_cases(),
        "extras.json": extra_cases(),
        "random.json": random_cases(),
    }
    stale = []
    for name, cases in files.items():
        text = dump(cases)
        path = OUT / name
        if options.check:
            if not path.exists() or path.read_text() != text:
                stale.append(name)
        else:
            OUT.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
            print(f"{path.relative_to(ROOT)}: {len(cases)} cases")
    if stale:
        print("stale golden files: " + ", ".join(stale), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
