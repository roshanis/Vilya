"""Write the RingProtocol golden file: request bytes, CRC values, checksums and V2 reassembly cases.

  python tools/make_protocol_golden.py          # writes ios/RingKit/Tests/Golden/protocol.json
  python tools/make_protocol_golden.py --check  # exits 1 when the file is out of date

Written from docs/PROTOCOL.md alone (sections 2-8), separately from the Swift code, so the Swift
tests compare two independent readings of the document. Every value is synthetic (fixed seed);
no ring data is read. This file builds bytes for comparison only and never talks to a ring.
"""
import argparse
import calendar
import json
import random
import sys
from datetime import date, datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "ios" / "RingKit" / "Tests" / "Golden" / "protocol.json"
SEED = 7

SETTING_IDS = {"heartRate": 0x16, "spo2": 0x2C, "stress": 0x36, "hrv": 0x38, "temperature": 0x3A}
V2_TYPES = {"temperature": 0x25, "sleep": 0x27, "spo2": 0x2A}
LIVE_KINDS = {"heartRate": 0x01, "spo2": 0x03}


def hexs(bs):
    return " ".join(f"{b:02X}" for b in bs)


def checksum(bs):
    """PROTOCOL.md section 2: the sum of bytes 0-14, low 8 bits."""
    return sum(bs[:15]) & 0xFF


def uart(cid, payload):
    """A 16-byte UART packet: id, payload padded with 00, checksum."""
    assert len(payload) <= 14
    bs = [cid] + list(payload) + [0] * (14 - len(payload))
    return bs + [checksum(bs)]


def crc16_modbus(bs):
    """CRC-16/MODBUS: init FFFF, reflected polynomial A001."""
    crc = 0xFFFF
    for b in bs:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ 0xA001 if crc & 1 else crc >> 1
    return crc


def frame(type_byte, payload):
    """PROTOCOL.md section 3: BC, type, length u16 LE, CRC u16 LE, payload."""
    n, crc = len(payload), crc16_modbus(payload)
    return [0xBC, type_byte, n & 0xFF, n >> 8, crc & 0xFF, crc >> 8] + list(payload)


def bcd(v):
    return (v // 10) << 4 | v % 10


def encode(cmd):
    """Bytes for one command description, or None when PROTOCOL.md does not allow the arguments."""
    kind = cmd["command"]
    if kind == "battery":
        return uart(0x03, [])
    if kind == "stress":
        return uart(0x37, [])
    if kind in ("activity", "hrv"):
        d = cmd["days_ago"]
        if not 0 <= d <= 6:
            return None
        if kind == "activity":
            return uart(0x43, [d, 0x0F, 0x00, 0x5F, 0x01])
        return uart(0x39, list(d.to_bytes(4, "little")))
    if kind == "hrLog":
        y, m, d = (int(x) for x in cmd["day"].split("-"))
        seconds = calendar.timegm(date(y, m, d).timetuple())
        if not 0 <= seconds <= 0xFFFFFFFF:
            return None
        return uart(0x15, list(seconds.to_bytes(4, "little")))
    if kind == "settingsRead":
        cid = SETTING_IDS[cmd["kind"]]
        return uart(cid, [0x03, 0x01] if cmd["kind"] == "temperature" else [0x01])
    if kind == "settingsWrite":
        cid, on = SETTING_IDS[cmd["kind"]], cmd["enabled"]
        if cmd["kind"] == "heartRate":
            minutes = cmd["interval"]
            if minutes not in range(5, 61, 5):
                return None
            return uart(cid, [0x02, 1 if on else 2, minutes])
        if cmd["kind"] == "temperature":
            return uart(cid, [0x03, 0x02, 1 if on else 0])
        return uart(cid, [0x02, 1 if on else 0])
    if kind == "setTime":
        t = datetime.strptime(cmd["time"], "%Y-%m-%dT%H:%M:%S")
        if not 2000 <= t.year <= 2099:
            return None
        fields = [t.year - 2000, t.month, t.day, t.hour, t.minute, t.second]
        return uart(0x01, [bcd(v) for v in fields] + [1 if cmd["language"] == "english" else 0])
    if kind == "v2":
        t = cmd["type"]
        return frame(V2_TYPES[t], [0x02] if t == "temperature" else [0xFF])
    if kind == "liveStart":
        return uart(0x69, [0x01, 0x01] if cmd["kind"] == "heartRate" else [0x03, 0x25])
    if kind == "liveStop":
        return uart(0x6A, [LIVE_KINDS[cmd["kind"]], 0x00, 0x00])
    raise ValueError(kind)


def command_cases():
    cases = [{"command": "battery"}, {"command": "stress"}]
    cases += [{"command": "activity", "days_ago": d} for d in (-1, 0, 1, 3, 6, 7)]
    cases += [{"command": "hrv", "days_ago": d} for d in (-1, 0, 2, 6, 7, 300)]
    cases += [{"command": "hrLog", "day": d} for d in
              ("1969-12-31", "1970-01-01", "2024-02-29", "2026-11-09", "2026-11-15", "2106-02-07", "2106-02-08")]
    cases += [{"command": "settingsRead", "kind": k} for k in SETTING_IDS]
    for k in SETTING_IDS:
        if k == "heartRate":
            cases += [{"command": "settingsWrite", "kind": k, "enabled": on, "interval": m}
                      for on, m in ((True, 5), (True, 10), (False, 30), (True, 60), (True, 0), (True, 7), (True, 65))]
        else:
            cases += [{"command": "settingsWrite", "kind": k, "enabled": on} for on in (True, False)]
    cases += [{"command": "setTime", "time": t, "language": lang} for t, lang in (
        ("2026-11-15T22:00:05", "english"), ("2000-01-01T00:00:00", "chinese"),
        ("2099-12-31T23:59:59", "english"), ("2024-02-29T12:34:56", "english"),
        ("1999-12-31T23:59:59", "english"), ("2100-01-01T00:00:00", "english"))]
    cases += [{"command": "v2", "type": t} for t in V2_TYPES]
    cases += [{"command": c, "kind": k} for c in ("liveStart", "liveStop") for k in LIVE_KINDS]
    out = []
    for case in cases:
        bs = encode(case)
        entry = dict(case)
        entry["characteristic"] = "v2Write" if case["command"] == "v2" else "uartWrite"
        entry["hex"] = None if bs is None else hexs(bs)
        out.append(entry)
    return out


def reassembly_cases(rng):
    """Streams of frames (one with a broken CRC) and stray bytes, split at random points."""
    cases = []
    for _ in range(12):
        parts, frames = [], []
        garbage = [rng.choice([b for b in range(256) if b != 0xBC]) for _ in range(rng.choice((0, 0, 3)))]
        stream = list(garbage)
        for _ in range(rng.randint(1, 4)):
            t = rng.choice(list(V2_TYPES.values()) + [0x31])
            payload = [rng.randrange(256) for _ in range(rng.choice((0, 1, 2, 7, 50, 120, 300)))]
            fr = frame(t, payload)
            if payload and rng.random() < 0.25:
                fr[6] ^= 0x01  # break the CRC
                frames.append({"corrupt": True, "type": t,
                               "declared_crc": fr[4] | fr[5] << 8, "computed_crc": crc16_modbus(fr[6:])})
            else:
                frames.append({"corrupt": False, "type": t, "payload": hexs(payload)})
            stream += fr
        cuts = sorted(rng.sample(range(1, len(stream)), min(len(stream) - 1, rng.randint(0, 6))))
        last = 0
        for c in cuts + [len(stream)]:
            parts.append(hexs(stream[last:c]))
            last = c
        cases.append({"chunks": parts, "discarded": len(garbage), "frames": frames})
    return cases


def build():
    rng = random.Random(SEED)
    checksums = []
    for _ in range(24):
        body = [rng.randrange(256) for _ in range(15)]
        checksums.append(hexs(body + [checksum(body)]))
    crcs = [{"payload": hexs(list(b"123456789")), "crc": crc16_modbus(list(b"123456789"))}]
    for n in (0, 1, 1, 2, 5, 16, 49, 50, 64, 255):
        payload = [rng.randrange(256) for _ in range(n)]
        crcs.append({"payload": hexs(payload), "crc": crc16_modbus(payload)})
    return {
        "about": "Synthetic RingProtocol golden values from docs/PROTOCOL.md. "
                 "Regenerate with tools/make_protocol_golden.py.",
        "seed": SEED,
        "commands": command_cases(),
        "checksums": checksums,
        "crc16": crcs,
        "reassembly": reassembly_cases(rng),
    }


def render():
    return json.dumps(build(), indent=1) + "\n"


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--check", action="store_true", help="exit 1 if the golden file is out of date")
    args = ap.parse_args(argv)
    text = render()
    if args.check:
        current = OUT.read_text() if OUT.exists() else ""
        if current != text:
            print(f"{OUT.relative_to(ROOT)} is out of date; run tools/make_protocol_golden.py")
            return 1
        return 0
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(text)
    print(f"wrote {OUT.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
