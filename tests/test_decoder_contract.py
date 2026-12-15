# SPDX-License-Identifier: MIT
"""Contract tests: one test per requirement in docs/PARSER-INTERFACE.md and docs/PROTOCOL.md.

Written by a reviewer working from the two documents and the finished module only."""
import struct
from datetime import datetime, timedelta

import pytest

import parsers as P

DAY = datetime(2025, 6, 20, 17, 42, 13)
MID = datetime(2025, 6, 20)


def pkt(*vals):
    body = bytes(vals) + bytes(15 - len(vals))
    return body + bytes([sum(body) & 0xFF])


def bcd(n):
    return (n // 10) << 4 | n % 10


def steps_pkt(y, m, d, slot, idx, total, cal, steps, dist):
    return pkt(0x43, bcd(y), bcd(m), bcd(d), slot, idx, total, *struct.pack("<HHH", cal, steps, dist))


def crc16(data):
    crc = 0xFFFF
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ 0xA001 if crc & 1 else crc >> 1
    return crc


def frame(t, payload):
    return bytes([0xBC, t]) + struct.pack("<HH", len(payload), crc16(payload)) + payload


def gen(items):
    return (x for x in items)


# ---------------------------------------------------------------- names
def test_names_and_stages():
    for name in ["parse_steps", "parse_hr_log", "parse_stress", "parse_hrv", "reassemble_bigdata",
                 "parse_spo2", "parse_temperature", "parse_sleep", "parse_pref"]:
        assert callable(getattr(P, name))
    assert P.STAGES == {0x02: "light", 0x03: "deep", 0x04: "rem", 0x05: "awake"}


# ---------------------------------------------------------------- steps
def test_steps_basic_bcd_slot_scale_generator_bytearray():
    pk = [pkt(0x43, 0xF0, 2, 1), bytearray(steps_pkt(25, 6, 19, 95, 1, 2, 7, 300, 250)),
          steps_pkt(25, 6, 19, 0, 0, 2, 3, 10, 5)]
    out = P.parse_steps(gen(pk))
    assert out == [(datetime(2025, 6, 19, 0, 0), 10, 30, 5), (datetime(2025, 6, 19, 23, 45), 300, 70, 250)]


def test_steps_no_scale():
    out = P.parse_steps([pkt(0x43, 0xF0, 1, 0), steps_pkt(25, 6, 19, 4, 0, 1, 7, 300, 250)])
    assert out == [(datetime(2025, 6, 19, 1, 0), 300, 7, 250)]


def test_steps_skip_nonbcd_and_slot96():
    out = P.parse_steps([pkt(0x43, 0x25, 0x1A, 0x19, 0, 0, 3), steps_pkt(25, 6, 19, 96, 1, 3, 1, 1, 1),
                         steps_pkt(25, 6, 19, 2, 2, 3, 1, 2, 3), pkt(0x15, 0x25, 0x06, 0x19, 3)])
    assert out == [(datetime(2025, 6, 19, 0, 30), 2, None, 3)]  # no header: calories unknown


def test_steps_no_data():
    assert P.parse_steps([pkt(0x43, 0xFF)]) == []


# ---------------------------------------------------------------- hr log
def test_hr_log_layout_gap_dup_default():
    p1 = pkt(0x15, 1, 0, 0, 0, 0, 60, 0, 0, 0, 0, 0, 0, 0, 0xFF)
    p3 = pkt(0x15, 3, *([0] * 12 + [70]))
    out = P.parse_hr_log(gen([pkt(0x15, 0, 4, 5), p1, p1, p3, pkt(0x16, 1, 99)]), DAY)
    # p3 is sub 3: slot 9 + 13 + 12 = 34
    assert out == [(MID, 60), (MID + timedelta(minutes=5 * 34), 70)]
    # no header: default 5
    assert P.parse_hr_log([p3], DAY) == [(MID + timedelta(minutes=170), 70)]


def test_hr_log_header_slot_and_cutoff():
    # 10-minute slots: last slot 143 at 23:50; 144 dropped
    sub = (143 - 9) // 13 + 2  # sub index containing slot 143
    first = 9 + 13 * (sub - 2)
    vals = [0] * 13
    vals[143 - first] = 80
    if 143 - first + 1 < 13:
        vals[143 - first + 1] = 81
    out = P.parse_hr_log([pkt(0x15, 0, 20, 10), pkt(0x15, sub, *vals)], DAY)
    assert out == [(MID + timedelta(minutes=1430), 80)]


def test_hr_log_ff_voids():
    assert P.parse_hr_log([pkt(0x15, 1, 0, 0, 0, 0, 60), pkt(0x15, 0xFF)], DAY) == []


# ---------------------------------------------------------------- stress / hrv
@pytest.mark.parametrize("fn,cmd", [(P.parse_stress, 0x37), (P.parse_hrv, 0x39)])
def test_series_layout(fn, cmd):
    p1 = pkt(cmd, 1, 30, 11, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 12)  # slots 0, 11
    p2 = pkt(cmd, 2, 13, *([0] * 12))  # slot 12
    p4 = pkt(cmd, 4, *([0] * 9), 44, 45, 0xFF, 0)  # slots 38..50: 47 kept, 48 dropped
    out = fn(gen([pkt(cmd, 0, 3), p4, p1, p2, pkt(cmd, 0xFF), pkt(0x43, 1, 1, 1)]), DAY)
    assert out == [(MID, 11), (MID + timedelta(minutes=330), 12), (MID + timedelta(minutes=360), 13),
                   (MID + timedelta(minutes=30 * 47), 44)]


# ---------------------------------------------------------------- reassembly
def test_reassemble():
    f1 = frame(0x2A, bytes(range(1, 30)))
    f2 = frame(0x27, b"\x00")
    stream = b"\x01\x02" + f1 + f2 + frame(0x25, b"\x00\x1e")[:-1]
    chunks = [bytearray(stream[i:i + 7]) for i in range(0, len(stream), 7)]
    assert P.reassemble_bigdata(gen(chunks)) == [f1, f2]
    assert P.reassemble_bigdata([]) == []


# ---------------------------------------------------------------- spo2
def test_spo2():
    blk2 = bytes([2]) + bytes([95, 98]) + bytes(46)
    blk0 = bytes([0]) + bytes([0, 0, 96, 97, 0, 99]) + bytes(42)
    out = P.parse_spo2(frame(0x2A, blk2 + blk0), DAY)
    assert out == [(datetime(2025, 6, 18), 96), (datetime(2025, 6, 20, 1), 96)]
    assert P.parse_spo2(frame(0x25, blk2), DAY) == []
    assert P.parse_spo2(frame(0x2A, b""), DAY) == []


# ---------------------------------------------------------------- temperature
def test_temperature():
    vals = bytes([5, 0]) + bytes(45) + bytes([255])
    out = P.parse_temperature(frame(0x25, bytes([1, 0x1E]) + vals), DAY)
    assert out == [(datetime(2025, 6, 19, 0, 0), 20.5), (datetime(2025, 6, 19, 23, 30), 45.5)]
    for v, exp in [(163, 36.3), (1, 20.1), (77, 27.7)]:
        o = P.parse_temperature(frame(0x25, bytes([0, 0x1E, 0, v]) + bytes(46)), DAY)
        assert o == [(datetime(2025, 6, 20, 0, 30), exp)]
    assert P.parse_temperature(frame(0x25, bytes([0, 0x1E])), DAY) == []
    assert P.parse_temperature(frame(0x25, bytes([0, 0x1E, 5]) + bytes(46)), DAY) == []  # 49 bytes
    assert P.parse_temperature(frame(0x2A, bytes([0, 0x1E, 5]) + bytes(47)), DAY) == []


# ---------------------------------------------------------------- sleep
def rec(days_ago, start, end, stages):
    body = struct.pack("<HH", start, end) + bytes(b for s in stages for b in s)
    return bytes([days_ago, len(body)]) + body


def test_sleep():
    r1 = rec(0, 1380, 420, [(2, 30), (3, 0), (0x0A, 15), (4, 200), (5, 5)])
    r2 = rec(3, 60, 120, [(3, 60)])
    out = P.parse_sleep(frame(0x27, bytes([2]) + r1 + r2), DAY)
    s = datetime(2025, 6, 19, 23, 0)
    assert out == [
        {"start": datetime(2025, 6, 17, 1, 0), "end": datetime(2025, 6, 17, 2, 0),
         "stages": [(datetime(2025, 6, 17, 1, 0), "deep", 60)]},
        {"start": s, "end": datetime(2025, 6, 20, 7, 0),
         "stages": [(s, "light", 30), (s + timedelta(minutes=30), "0x0A", 15),
                    (s + timedelta(minutes=45), "rem", 200), (s + timedelta(minutes=245), "awake", 5)]},
    ]
    assert out[1]["stages"][1][1].lower() == "0x0a"


def test_sleep_stops_keep_earlier():
    good = rec(1, 10, 20, [(2, 10)])
    bad_min = rec(0, 10, 1440, [])
    past_end = rec(0, 10, 20, [(2, 10)])[:-1]
    assert len(P.parse_sleep(frame(0x27, bytes([3]) + good + bad_min + good), DAY)) == 1
    assert len(P.parse_sleep(frame(0x27, bytes([2]) + good + past_end), DAY)) == 1
    assert P.parse_sleep(frame(0x27, b"\x00"), DAY) == []
    assert P.parse_sleep(frame(0x25, bytes([1]) + good), DAY) == []


# ---------------------------------------------------------------- pref
def test_pref():
    assert P.parse_pref(pkt(0x16, 1, 1, 30, 5)) == {"kind": "heart_rate", "enabled": True, "interval_min": 30}
    assert P.parse_pref(pkt(0x16, 1, 2, 60)) == {"kind": "heart_rate", "enabled": False, "interval_min": 60}
    assert P.parse_pref(pkt(0x2C, 1, 1, 0x1E)) == {"kind": "spo2", "enabled": True}
    assert P.parse_pref(pkt(0x36, 1, 0)) == {"kind": "stress", "enabled": False}
    assert P.parse_pref(bytearray(pkt(0x38, 1, 1))) == {"kind": "hrv", "enabled": True}
    assert P.parse_pref(pkt(0x3A, 3, 0, 1)) == {"kind": "temperature", "enabled": True}
    assert P.parse_pref(pkt(0x3A, 3, 1, 0)) == {"kind": "temperature", "enabled": False}
    for bad in [b"", pkt(0x43, 1), pkt(0x96, 1, 1)]:
        with pytest.raises(ValueError):
            P.parse_pref(bad)
