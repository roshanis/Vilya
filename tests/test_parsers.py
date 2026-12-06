"""Parser tests. The packets are synthetic and follow the byte layouts written
down in docs/PROTOCOL.md. Two are replies copied from the test ring that hold no
readings: an empty steps reply and a heart-rate settings reply."""
from datetime import datetime

import pytest

import parsers as P

NOW = datetime(2026, 11, 13, 18, 0)


def pkt(*b):
    """16-byte UART packet with checksum."""
    p = bytearray(16)
    p[: len(b)] = bytes(b)
    p[15] = sum(p[:15]) & 0xFF
    return bytes(p)


def big(typ, payload: bytes):
    n = len(payload)
    return bytes([0xBC, typ, n & 0xFF, n >> 8, 0, 0]) + payload


# ---------- steps (0x43) ----------
def test_steps_rows_bcd_date_and_quarter_hour():
    pk = [
        pkt(0x43, 0xF0, 0x05, 0x01),  # header: new calorie protocol
        pkt(0x43, 0x26, 0x11, 0x13, 0x29, 0, 2, 0x10, 0x00, 0xE8, 0x03, 0x20, 0x03),  # 10:15
        pkt(0x43, 0x26, 0x11, 0x13, 0x2A, 1, 2, 0x05, 0x00, 0x64, 0x00, 0x50, 0x00),  # 10:30
    ]
    rows = P.parse_steps(pk)
    assert rows == [
        (datetime(2026, 11, 13, 10, 15), 1000, 160, 800),
        (datetime(2026, 11, 13, 10, 30), 100, 50, 80),
    ]


def test_steps_no_data_reply():
    # empty-history reply copied from the test ring (no readings)
    assert P.parse_steps([pkt(0x43, 0xFF, 0x00, 0x01)]) == []


def test_steps_old_calorie_protocol_not_scaled():
    pk = [pkt(0x43, 0xF0, 0x05, 0x00),
          pkt(0x43, 0x26, 0x11, 0x13, 0x00, 0, 1, 0x07, 0x00, 0x0A, 0x00, 0x00, 0x00)]
    assert P.parse_steps(pk)[0][2] == 7


# ---------- stress (0x37) / HRV (0x39): 30-min slots ----------
@pytest.mark.parametrize("cmd,fn", [(0x37, P.parse_stress), (0x39, P.parse_hrv)])
def test_half_hour_series(cmd, fn):
    day = datetime(2026, 11, 13)
    pk = [
        pkt(cmd, 0x00, 0x05),                # header
        pkt(cmd, 0x01, 0x1E, 40, 0, 55),     # packet 1: data from byte 3 -> 00:00, 01:00
        pkt(cmd, 0x02, 33),                  # packet 2: data from byte 2 -> starts at 12*30 min = 06:00
    ]
    assert fn(pk, day) == [
        (datetime(2026, 11, 13, 0, 0), 40),
        (datetime(2026, 11, 13, 1, 0), 55),
        (datetime(2026, 11, 13, 6, 0), 33),
    ]


def test_half_hour_series_end_marker():
    assert P.parse_stress([pkt(0x37, 0xFF)], datetime(2026, 11, 13)) == []


# ---------- big-data reassembly ----------
def test_reassemble_split_frames():
    frame = big(0x27, bytes(range(30)))
    chunks = [frame[:20], frame[20:]]
    assert P.reassemble_bigdata(chunks) == [frame]


def test_reassemble_two_frames_back_to_back():
    a, b = big(0x25, b"\x01\x02"), big(0x2A, b"\x00")
    assert P.reassemble_bigdata([a, b]) == [a, b]


# ---------- SpO2 (bc 2a): per day: days_ago, then 24 x (min,max) ----------
def test_spo2_hourly_average():
    hours = bytearray(48)
    hours[2 * 3: 2 * 3 + 2] = bytes([95, 99])    # 03:00 -> 97
    hours[2 * 23: 2 * 23 + 2] = bytes([96, 98])  # 23:00 -> 97
    frame = big(0x2A, bytes([1]) + bytes(hours) + bytes([0]) + bytes(48))
    rows = P.parse_spo2(frame, NOW)
    assert rows == [(datetime(2026, 11, 12, 3), 97), (datetime(2026, 11, 12, 23), 97)]


# ---------- temperature (bc 25): days_ago, 0x1e, 24 x (t00, t30); t/10+20 ----------
def test_temperature_half_hourly():
    vals = bytearray(48)
    vals[0] = 150  # 00:00 -> 35.0
    vals[1] = 152  # 00:30 -> 35.2
    payload = bytes([0, 0x1E]) + bytes(vals) + bytes(4)  # >=50 bytes
    rows = P.parse_temperature(big(0x25, payload), NOW)
    assert rows == [(datetime(2026, 11, 13, 0, 0), 35.0), (datetime(2026, 11, 13, 0, 30), 35.2)]


def test_temperature_short_frame_ignored():
    assert P.parse_temperature(big(0x25, b"\x00\x1e"), NOW) == []


# ---------- sleep (bc 27) ----------
def test_sleep_session_crossing_midnight():
    # one day: days_ago=0, dayBytes=4+2*3, start=23:00 (1380), end=06:30 (390)
    stages = bytes([0x02, 120, 0x03, 90, 0x04, 240])  # light 2h, deep 1.5h, REM 4h -> ends 06:30
    day = bytes([0, 4 + len(stages)]) + (1380).to_bytes(2, "little") + (390).to_bytes(2, "little") + stages
    frame = big(0x27, bytes([1]) + day)
    sessions = P.parse_sleep(frame, NOW)
    assert len(sessions) == 1
    s = sessions[0]
    assert s["start"] == datetime(2026, 11, 12, 23, 0)
    assert s["end"] == datetime(2026, 11, 13, 6, 30)
    assert s["stages"] == [
        (datetime(2026, 11, 12, 23, 0), "light", 120),
        (datetime(2026, 11, 13, 1, 0), "deep", 90),
        (datetime(2026, 11, 13, 2, 30), "rem", 240),
    ]


def test_sleep_empty():
    assert P.parse_sleep(big(0x27, b"\x00"), NOW) == []


# ---------- prefs (a settings reply copied from the test ring; no readings) ----------
def test_hr_pref_real_capture():
    assert P.parse_pref(bytes.fromhex("16 01 02 1e 05" + "00" * 10 + "3c")) == \
        {"kind": "heart_rate", "enabled": False, "interval_min": 30}


# ---------- HR log (0x15) ----------
def test_hr_log_slots_use_header_range():
    day = datetime(2026, 11, 13)
    pk = [
        pkt(0x15, 0x00, 0x03, 0x05),                         # 3 packets, 5-min slots
        pkt(0x15, 0x01, 0, 0, 0, 0, 60, 0, 62),              # ts + 9 values
        pkt(0x15, 0x02, *([0] * 12), 70),                    # 13 values -> slot 9..21
    ]
    assert P.parse_hr_log(pk, day) == [
        (datetime(2026, 11, 13, 0, 0), 60),
        (datetime(2026, 11, 13, 0, 10), 62),
        (datetime(2026, 11, 13, 1, 45), 70),
    ]


def test_hr_log_no_data():
    assert P.parse_hr_log([pkt(0x15, 0xFF)], datetime(2026, 11, 13)) == []
