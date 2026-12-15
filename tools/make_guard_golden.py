"""Write the guard golden for RingKit's RingGuard: what the current ring_guard.py says about each packet.

  .venv/bin/python tools/make_guard_golden.py          # writes the golden file
  .venv/bin/python tools/make_guard_golden.py --check  # exits 1 if the file is out of date

Runs ring_guard._verdict (never ring_guard.check, so nothing is logged and nothing is sent) over every
command id 0x00-0xFF with each payload in PAYLOADS, plus wrong lengths, bad checksums, the V2 frames
and an unknown channel. Every packet is made here from docs/PROTOCOL.md, by hand; no ring data is
read. The Swift test (ios/RingKit/Tests/RingGuardTests) checks that the phone's guard refuses every
packet that Python refuses.
"""
import argparse
import json
import sys
from calendar import timegm
from datetime import datetime, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "reference"))
import ring_guard  # noqa: E402

OUT = ROOT / "ios" / "RingKit" / "Tests" / "RingGuardTests" / "Golden" / "guard-python.json"

# The host's naive wall clock the time-dependent payloads (0x01 set time, 0x15 day stamp) are made for.
# The Swift test uses the same value as the guard's "now".
NOW = datetime(2026, 3, 14, 9, 26, 53)


def bcd(v: int) -> int:
    return (v // 10) << 4 | v % 10


def clock(t: datetime, language: int = 1) -> list[int]:
    return [bcd(t.year - 2000), bcd(t.month), bcd(t.day), bcd(t.hour), bcd(t.minute), bcd(t.second), language]


def day_stamp(days_ago: int, plus_seconds: int = 0) -> list[int]:
    midnight = datetime(NOW.year, NOW.month, NOW.day) - timedelta(days=days_ago)
    return list((timegm(midnight.timetuple()) + plus_seconds).to_bytes(4, "little"))


def u32(v: int) -> list[int]:
    return list(v.to_bytes(4, "little"))


# Payloads (bytes 1-14; shorter ones are padded with 00). Each is put after every command id.
PAYLOADS = [
    [],                                      # no payload: 0x03, 0x37
    [0x00, 0x0F, 0x00, 0x5F, 0x01],          # 0x43 activity, today
    [0x06, 0x0F, 0x00, 0x5F, 0x01],          # 0x43 activity, 6 days ago
    [0x07, 0x0F, 0x00, 0x5F, 0x01],          # 0x43 day 7: outside 0-6
    [0x02, 0x0F, 0x01, 0x5F, 0x01],          # 0x43 wrong fixed byte
    [0x03, 0x0F, 0x00, 0x5F, 0x01] + [0] * 8 + [0x01],  # 0x43 with a stray last byte
    u32(3),                                  # 0x39 HRV, 3 days ago
    u32(7),                                  # 0x39 day 7
    u32(0x100),                              # 0x39 a high byte set
    day_stamp(2),                            # 0x15 HR log, 2 days ago
    day_stamp(7),                            # 0x15 7 days ago (the oldest allowed)
    day_stamp(9),                            # 0x15 9 days ago
    day_stamp(0, 3600),                      # 0x15 not a midnight
    day_stamp(-1),                           # 0x15 tomorrow
    [0x01],                                  # settings read; 0x6A 01 00 00 (stop HR)
    [0x02, 0x01],                            # settings write on
    [0x02, 0x00],                            # settings write off
    [0x02, 0x01, 0x0A],                      # HR setting on, 10 min
    [0x02, 0x02, 0x3C],                      # HR setting off, 60 min
    [0x02, 0x01, 0x07],                      # HR setting, interval not a step of 5
    [0x02, 0x03, 0x0A],                      # HR setting, bad on/off byte
    [0x03],                                  # settings delete; 0x6A 03 00 00 (stop SpO2)
    [0x04],                                  # unknown settings op
    [0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01],  # read + stray byte
    [0x03, 0x01],                            # 0x3A temperature read
    [0x03, 0x02, 0x01],                      # 0x3A temperature write on
    [0x03, 0x02, 0x00],                      # 0x3A temperature write off
    [0x03, 0x03],                            # 0x3A temperature delete
    [0x03, 0x02, 0x02],                      # 0x3A bad on/off byte
    clock(NOW),                              # 0x01 set time: now
    clock(NOW + timedelta(seconds=110)),     # 0x01 110 s ahead (allowed)
    clock(NOW + timedelta(minutes=5)),       # 0x01 5 min ahead
    clock(NOW, language=0),                  # 0x01 language 0
    clock(NOW, language=2),                  # 0x01 language 2
    [0x26, 0x1A, 0x14, 0x09, 0x26, 0x53, 0x01],  # 0x01 month not BCD
    [0x26, 0x02, 0x30, 0x09, 0x26, 0x53, 0x01],  # 0x01 February 30
    [0x01, 0x01],                            # 0x69 start HR
    [0x03, 0x25],                            # 0x69 start SpO2 (0x69 01 01 start HR is "write on" above)
    [0x04, 0x01],                            # 0x69 kind 4
    [0x01, 0x00, 0x05],                      # 0x6A stop with a stray byte
    [0x33],                                  # 0x1E keep-alive
    [0x02, 0x01, 0x01, 0x05],                # 0x3B gesture write, music, strength 5 (the read 3B 01 01 is above)
    [0x02, 0x01, 0x00, 0x05],                # 0x3B gesture write, off, strength 5
    [0x02, 0x01, 0x03, 0x05],                # 0x3B gesture write, prayer counter (never sent)
    [0xFF] * 14,                             # every byte set
]


def packet(cmd: int, payload: list[int]) -> bytes:
    body = bytes([cmd] + payload + [0] * (14 - len(payload)))
    return body + bytes([sum(body) & 0xFF])


def cases():
    """(channel, packet) pairs, without duplicates, in a fixed order."""
    seen, out = set(), []

    def add(channel, p):
        if (channel, p) not in seen:
            seen.add((channel, p))
            out.append((channel, p))

    payloads = []
    for pl in PAYLOADS:
        if pl not in payloads:
            payloads.append(pl)
    for cmd in range(256):
        for pl in payloads:
            add("uart", packet(cmd, pl))
        good = packet(cmd, [])
        add("uart", good[:15] + bytes([(good[15] + 1) & 0xFF]))   # bad checksum
        add("uart", good[:15])                                     # 15 bytes
        add("uart", good + b"\x00")                                # 17 bytes
    add("uart", b"")
    frames = sorted(ring_guard.V2_ALLOWED)
    for f in frames:
        add("v2", f)
        add("v2", f[:-1])
        add("v2", f + b"\x00")
        for i in range(len(f)):
            add("v2", f[:i] + bytes([f[i] ^ 0x01]) + f[i + 1:])
        add("uart", f)
        add("notify", f)
    add("v2", b"")
    add("v2", packet(0x03, []))
    add("v2", packet(0x43, [0x00, 0x0F, 0x00, 0x5F, 0x01]))
    for p in (packet(0x03, []), packet(0x43, [0x00, 0x0F, 0x00, 0x5F, 0x01]), packet(0x16, [0x01])):
        add("notify", p)
        add("hid", p)
    return out


def build() -> dict:
    reasons, rows = [], []
    index = {}
    for channel, p in cases():
        why = ring_guard._verdict(channel, p)
        if why is None:
            r = -1
        else:
            if why not in index:
                index[why] = len(reasons)
                reasons.append(why)
            r = index[why]
        rows.append([channel, p.hex(), r])
    return {
        "about": "What ring_guard._verdict (Python) says about each packet. Synthetic packets only, made "
                 "by tools/make_guard_golden.py. reason -1 = allowed, otherwise an index into reasons.",
        "now": NOW.isoformat(timespec="seconds"),
        "channels": {"uart": "UART RX 6E400002 (write)", "v2": "V2 DE5BF72A (write)",
                     "notify": "UART TX 6E400003 (notify, never written)", "hid": "any other characteristic"},
        "reasons": reasons,
        "cases": rows,
    }


def render(data: dict) -> str:
    head = {k: v for k, v in data.items() if k != "cases"}
    text = json.dumps(head, indent=1)[:-2]
    lines = ",\n".join("  " + json.dumps(row) for row in data["cases"])
    return text + ',\n "cases": [\n' + lines + "\n ]\n}\n"


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--check", action="store_true", help="only check that the file is up to date")
    args = ap.parse_args(argv)
    text = render(build())
    if args.check:
        if not OUT.exists() or OUT.read_text() != text:
            print(f"{OUT.relative_to(ROOT)} is out of date: run tools/make_guard_golden.py")
            return 1
        return 0
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(text)
    data = json.loads(text)
    allowed = sum(1 for row in data["cases"] if row[2] == -1)
    print(f"wrote {OUT.relative_to(ROOT)}: {len(data['cases'])} packets, {allowed} allowed by Python")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
