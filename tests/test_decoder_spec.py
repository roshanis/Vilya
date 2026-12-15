# SPDX-License-Identifier: MIT
"""Tests for parsers.py, written from docs/PROTOCOL.md and docs/PARSER-INTERFACE.md.

Deterministic cases only; the property-based tests are in test_decoder_fuzz.py."""

import random
from datetime import datetime, timedelta

import pytest
import parsers as p

DAY = datetime(2026, 3, 10, 17, 45, 12)  # time of day must be ignored
MIDNIGHT = datetime(2026, 3, 10)
NOW = datetime(2026, 3, 10, 9, 30, 41)
YESTERDAY = MIDNIGHT - timedelta(days=1)


# ------------------------------------------------------------ builders


def uart(*data: int) -> bytes:
    """A 16-byte UART packet: command + payload, zero padded, checksum."""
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
    """A big-data frame: marker, type, length, CRC, payload."""
    n, crc = len(payload), crc16_modbus(payload)
    return bytes([0xBC, kind, n & 0xFF, n >> 8, crc & 0xFF, crc >> 8]) + payload


def bcd(value: int) -> int:
    return (value // 10) << 4 | value % 10


def steps_header(scale_flag: int = 0) -> bytes:
    return uart(0x43, 0xF0, 3, scale_flag)


def steps_data(day: datetime, slot: int, idx: int, total: int, cal: int, steps: int, dist: int) -> bytes:
    return uart(0x43, bcd(day.year - 2000), bcd(day.month), bcd(day.day), slot, idx, total,
                cal & 0xFF, cal >> 8, steps & 0xFF, steps >> 8, dist & 0xFF, dist >> 8)


def hr_packets(values: list[int], slot_minutes: int = 5) -> list[bytes]:
    """A full 0x15 reply sequence carrying the given slot values."""
    chunks = [values[:9]] + [values[i:i + 13] for i in range(9, len(values), 13)]
    out = [uart(0x15, 0x00, len(chunks) + 1, slot_minutes)]
    out.append(uart(0x15, 0x01, 0, 0, 0, 0, *chunks[0]))
    for n, chunk in enumerate(chunks[1:], start=2):
        out.append(uart(0x15, n, *chunk))
    return out


def series_packets(cmd: int, values: list[int]) -> list[bytes]:
    """A 0x37/0x39 reply sequence carrying the given 30-minute values."""
    out = [uart(cmd, 0x00, 4), uart(cmd, 0x01, 0x1E, *values[:12])]
    for n, start in enumerate(range(12, len(values), 13), start=2):
        out.append(uart(cmd, n, *values[start:start + 13]))
    return out


def spo2_block(days_ago: int, pairs: dict[int, tuple[int, int]]) -> bytes:
    body = bytearray([days_ago]) + bytes(48)
    for hour, (lo, hi) in pairs.items():
        body[1 + 2 * hour], body[2 + 2 * hour] = lo, hi
    return bytes(body)


def temp_block(days_ago: int, values: dict[int, int]) -> bytes:
    body = bytearray([days_ago, 0x1E]) + bytes(48)
    for half_hour, value in values.items():
        body[2 + half_hour] = value
    return bytes(body)


def sleep_record(days_ago: int, start: int, end: int, stages: list[tuple[int, int]]) -> bytes:
    body = bytes([days_ago, 4 + 2 * len(stages), start & 0xFF, start >> 8, end & 0xFF, end >> 8])
    return body + b"".join(bytes(pair) for pair in stages)


def sleep_frame(*records: bytes, count: int | None = None) -> bytes:
    n = len(records) if count is None else count
    return frame(0x27, bytes([n]) + b"".join(records))


def test_builders_match_documented_requests():
    assert frame(0x2A, b"\xff") == bytes.fromhex("BC2A0100FF00FF")
    assert frame(0x27, b"\xff") == bytes.fromhex("BC270100FF00FF")
    assert frame(0x25, b"\x02") == bytes.fromhex("BC2501003E8102")
    assert crc16_modbus(b"123456789") == 0x4B37
    assert len(uart(0x03)) == 16 and uart(0x03)[15] == 0x03


def test_stages_constant():
    assert p.STAGES == {0x02: "light", 0x03: "deep", 0x04: "rem", 0x05: "awake"}


# ---------------------------------------------------------------- steps


def test_steps_basic_slot_and_fields():
    pk = [steps_header(), steps_data(MIDNIGHT, 1, 0, 2, 0x0203, 0x0405, 0x1234),
          steps_data(MIDNIGHT, 95, 1, 2, 7, 8, 9)]
    assert p.parse_steps(pk) == [
        (MIDNIGHT + timedelta(minutes=15), 0x0405, 0x0203, 0x1234),  # each field uses both bytes
        (MIDNIGHT + timedelta(hours=23, minutes=45), 8, 7, 9),
    ]


def test_steps_calorie_scale_applied_even_when_header_is_late():
    data = steps_data(MIDNIGHT, 0, 0, 1, 500, 1, 1)
    assert p.parse_steps([steps_header(1), data])[0][2] == 5000
    assert p.parse_steps([data, steps_header(1)])[0][2] == 5000
    assert p.parse_steps([steps_header(0), data])[0][2] == 500
    assert p.parse_steps([steps_header(2), data])[0][2] == 500  # only flag value 1 scales


def test_steps_without_any_header_leave_calories_out():
    """Chaos loop finding (docs/CHAOS.md): a lost header must not save calories ten times too small."""
    data = steps_data(MIDNIGHT, 0, 0, 1, 500, 7, 9)
    assert p.parse_steps([data]) == [(MIDNIGHT, 7, None, 9)]
    assert p.parse_steps([data, steps_header(1)])[0][2] == 5000


def test_steps_date_from_packet_not_request_and_sorted():
    other = datetime(2026, 3, 8)
    pk = [steps_header(), steps_data(MIDNIGHT, 4, 0, 2, 1, 2, 3), steps_data(other, 4, 1, 2, 1, 2, 3)]
    assert [r[0] for r in p.parse_steps(pk)] == [other + timedelta(hours=1), MIDNIGHT + timedelta(hours=1)]


@pytest.mark.parametrize("raw", [(0x2A, 0x11, 0x14), (0xA4, 0x03, 0x10), (0x26, 0x1A, 0x14), (0x26, 0xA1, 0x14),
                                 (0x26, 0x13, 0x01), (0x26, 0x02, 0x30)])
def test_steps_corrupt_or_impossible_date_skipped(raw):
    bad = bytearray(steps_data(MIDNIGHT, 2, 0, 2, 1, 1, 1))
    bad[1:4] = bytes(raw)
    good = steps_data(MIDNIGHT, 3, 1, 2, 1, 1, 1)
    assert [r[0] for r in p.parse_steps([bytes(bad), good])] == [MIDNIGHT + timedelta(minutes=45)]


def test_steps_slot_limit():
    assert p.parse_steps([steps_data(MIDNIGHT, 96, 0, 1, 1, 1, 1)]) == []


def test_steps_no_data_foreign_and_short():
    assert p.parse_steps([uart(0x43, 0xFF)]) == []
    assert p.parse_steps([]) == []
    assert p.parse_steps([uart(0x15, 0x26, 0x03, 0x10, 1)]) == []
    assert p.parse_steps([b"", b"\x43", steps_data(MIDNIGHT, 1, 0, 1, 1, 1, 1)[:12]]) == []
    assert len(p.parse_steps([steps_data(MIDNIGHT, 1, 0, 1, 1, 1, 1)[:13]])) == 1


def test_steps_no_data_reply_mixed_with_data_keeps_data():
    assert len(p.parse_steps([uart(0x43, 0xFF), steps_data(MIDNIGHT, 1, 0, 1, 1, 1, 1)])) == 1


def test_steps_duplicates_out_of_order_generator_bytearray():
    a = steps_data(MIDNIGHT, 8, 1, 2, 1, 2, 3)
    b = steps_data(MIDNIGHT, 2, 0, 2, 4, 5, 6)
    rows = p.parse_steps(bytearray(x) for x in [a, steps_header(), a, b])
    assert [r[0].hour for r in rows] == [0, 2]


# ------------------------------------------------------------- hr log


def test_hr_log_slots_and_day_time_ignored():
    values = [60 + i % 30 for i in range(288)]
    rows = p.parse_hr_log(hr_packets(values), DAY)
    assert len(rows) == 288
    assert rows[0] == (MIDNIGHT, 60)
    assert rows[9] == (MIDNIGHT + timedelta(minutes=45), values[9])
    assert rows[-1] == (MIDNIGHT + timedelta(minutes=5 * 287), values[287])
    assert all(r[0].second == 0 and r[0].microsecond == 0 for r in rows)


def test_hr_log_slot_length_from_header_default_and_zero():
    pk = hr_packets([70, 71], slot_minutes=10)
    assert p.parse_hr_log(pk, DAY)[1][0] == MIDNIGHT + timedelta(minutes=10)
    assert p.parse_hr_log(pk[1:], DAY)[1][0] == MIDNIGHT + timedelta(minutes=5)
    assert p.parse_hr_log(pk[1:] + [pk[0]], DAY)[1][0] == MIDNIGHT + timedelta(minutes=10)
    assert p.parse_hr_log([uart(0x15, 0, 2, 0)] + pk[1:], DAY)[1][0] == MIDNIGHT + timedelta(minutes=5)


def test_hr_log_last_non_zero_header_wins():
    data = uart(0x15, 1, 0, 0, 0, 0, 0, 80)  # slot 1
    two = [uart(0x15, 0, 2, 10), uart(0x15, 0, 2, 15)]
    assert p.parse_hr_log(two + [data], DAY) == [(MIDNIGHT + timedelta(minutes=15), 80)]
    assert p.parse_hr_log(two + [uart(0x15, 0, 2, 0), data], DAY) == [(MIDNIGHT + timedelta(minutes=15), 80)]


def test_hr_log_lost_duplicated_out_of_order():
    pk = hr_packets([80] * 9 + [90] * 26)
    shuffled = [pk[3], pk[1], pk[0], pk[3], pk[1]]  # packet 2 lost
    rows = p.parse_hr_log(iter(shuffled), DAY)
    assert len(rows) == 9 + 13
    assert rows[9] == (MIDNIGHT + timedelta(minutes=5 * 22), 90)


def test_hr_log_drops_zero_ff_and_past_midnight():
    assert p.parse_hr_log(hr_packets([0, 0xFF, 75]), DAY) == [(MIDNIGHT + timedelta(minutes=10), 75)]
    rows = p.parse_hr_log(hr_packets([70] * 30, slot_minutes=60), DAY)
    assert len(rows) == 24 and rows[-1][0].hour == 23


def test_hr_log_ff_sub_index_empties_result_and_foreign_ignored():
    pk = hr_packets([70] * 20)
    assert p.parse_hr_log(pk + [uart(0x15, 0xFF)], DAY) == []
    assert p.parse_hr_log([uart(0x15, 0xFF)], DAY) == []
    assert p.parse_hr_log([uart(0x37, 0x01, 0x1E, 50)], DAY) == []


# -------------------------------------------------------- stress / hrv


@pytest.mark.parametrize("cmd, fn", [(0x37, p.parse_stress), (0x39, p.parse_hrv)])
def test_series_slots(cmd, fn):
    values = list(range(1, 52))
    rows = fn(series_packets(cmd, values) + [uart(cmd, 0xFF)], DAY)
    assert len(rows) == 48
    assert rows[0] == (MIDNIGHT, 1)
    assert rows[12] == (MIDNIGHT + timedelta(hours=6), 13)
    assert rows[25] == (MIDNIGHT + timedelta(hours=12, minutes=30), 26)
    assert rows[-1] == (MIDNIGHT + timedelta(hours=23, minutes=30), 48)


@pytest.mark.parametrize("cmd, fn", [(0x37, p.parse_stress), (0x39, p.parse_hrv)])
def test_series_drops_zero_ff_foreign_and_handles_gaps(cmd, fn):
    pk = series_packets(cmd, [0, 0xFF, 40] + [0] * 9 + [30] * 26)
    assert fn([pk[0], pk[1]], DAY) == [(MIDNIGHT + timedelta(hours=1), 40)]
    lost = fn(iter([pk[2], pk[2], uart(0x15, 0x02, 99)]), DAY)
    assert lost[0] == (MIDNIGHT + timedelta(hours=6), 30) and len(lost) == 13
    assert fn([uart(cmd, 0x00, 0x30), uart(cmd, 0xFF)], DAY) == []


@pytest.mark.parametrize("cmd, fn", [(0x37, p.parse_stress), (0x39, p.parse_hrv)])
def test_series_end_packet_does_not_void_result(cmd, fn):
    pk = series_packets(cmd, [50])
    assert fn([uart(cmd, 0xFF)] + pk, DAY) == [(MIDNIGHT, 50)]


# ----------------------------------------------------------- reassembly


def test_reassemble_split_multiple_garbage_and_incomplete():
    f1 = frame(0x2A, bytes(range(30)))
    f2 = frame(0x27, b"\x00")
    stream = b"\x00\x11" + f1 + f2 + frame(0x25, bytes(10))[:9]
    chunks = (bytearray(stream[i:i + 7]) for i in range(0, len(stream), 7))
    assert p.reassemble_bigdata(chunks) == [f1, f2]


def test_reassemble_does_not_check_crc_and_empty_payload():
    broken = bytes([0xBC, 0x27, 1, 0, 0, 0, 0])
    assert p.reassemble_bigdata([broken, frame(0x2A, b"")]) == [broken, frame(0x2A, b"")]
    assert p.reassemble_bigdata([]) == [] and p.reassemble_bigdata([b"\xBC\x2A"]) == []


def test_reassemble_continues_after_the_end_of_a_frame_not_inside_it():
    outer = frame(0x2A, bytes([0xBC, 0x25, 0, 0, 0, 0]))  # the payload is itself a complete empty frame
    assert p.reassemble_bigdata([outer]) == [outer]


# ------------------------------------------------------------------ spo2


def test_spo2_mean_rounding_days_and_zero_dropped():
    payload = spo2_block(1, {3: (95, 98)}) + spo2_block(0, {0: (96, 97), 1: (96, 99), 5: (0, 99), 23: (97, 97)})
    assert p.parse_spo2(frame(0x2A, payload), NOW) == [
        (YESTERDAY + timedelta(hours=3), 96),
        (MIDNIGHT, 96),  # 96.5 rounds to the even number below
        (MIDNIGHT + timedelta(hours=1), 98),  # 97.5 rounds to the even number above
        (MIDNIGHT + timedelta(hours=23), 97),
    ]


def test_spo2_stops_after_today_block():
    payload = spo2_block(0, {5: (90, 92)}) + spo2_block(2, {5: (90, 92)})
    assert p.parse_spo2(frame(0x2A, payload), NOW) == [(MIDNIGHT + timedelta(hours=5), 91)]


def test_spo2_empty_wrong_type_truncated():
    assert p.parse_spo2(frame(0x2A, b""), NOW) == []
    assert p.parse_spo2(frame(0x25, spo2_block(0, {1: (95, 95)})), NOW) == []
    assert p.parse_spo2(frame(0x2A, spo2_block(0, {0: (95, 95), 20: (95, 95)}))[:12], NOW) == [(MIDNIGHT, 95)]


# ----------------------------------------------------------- temperature


def test_temperature_values_halves_and_rounding():
    payload = temp_block(2, {1: 165}) + temp_block(0, {0: 1, 47: 255, 10: 0})
    assert p.parse_temperature(frame(0x25, payload), NOW) == [
        (MIDNIGHT - timedelta(days=2, minutes=-30), 36.5),
        (MIDNIGHT, 20.1),
        (MIDNIGHT + timedelta(hours=23, minutes=30), 45.5),
    ]


def test_temperature_short_payload_and_wrong_type():
    assert p.parse_temperature(frame(0x25, b"\x00\x1e"), NOW) == []
    assert p.parse_temperature(frame(0x25, temp_block(0, {0: 150})[:49]), NOW) == []
    assert p.parse_temperature(frame(0x2A, temp_block(0, {0: 150})), NOW) == []


# ----------------------------------------------------------------- sleep


def test_sleep_crossing_midnight_with_stages():
    rec = sleep_record(0, 1380, 420, [(0x02, 60), (0x03, 0), (0x04, 90), (0x05, 10), (0x0A, 5)])
    [session] = p.parse_sleep(sleep_frame(rec), NOW)
    start = MIDNIGHT - timedelta(hours=1)
    assert session["start"] == start
    assert session["end"] == MIDNIGHT + timedelta(hours=7)
    assert session["stages"] == [
        (start, "light", 60),
        (start + timedelta(minutes=60), "rem", 90),
        (start + timedelta(minutes=150), "awake", 10),
        (start + timedelta(minutes=160), "0x0A", 5),
    ]


def test_sleep_same_day_day_offset_and_order():
    later = sleep_record(0, 60, 300, [(0x03, 240)])
    earlier = sleep_record(2, 30, 200, [(0x02, 170)])
    rows = p.parse_sleep(sleep_frame(later, earlier), NOW)
    assert [r["start"] for r in rows] == [MIDNIGHT - timedelta(days=2, minutes=-30), MIDNIGHT + timedelta(hours=1)]


def test_sleep_start_equal_to_end_stays_on_the_same_day():
    [session] = p.parse_sleep(sleep_frame(sleep_record(0, 10, 10, [])), NOW)
    assert session["start"] == session["end"] == MIDNIGHT + timedelta(minutes=10)


def test_sleep_empty_and_wrong_type():
    good = sleep_record(1, 100, 200, [(0x02, 100)])
    assert p.parse_sleep(frame(0x27, b"\x00"), NOW) == []
    assert p.parse_sleep(frame(0x27, b""), NOW) == []
    assert p.parse_sleep(frame(0x2A, bytes([1]) + good), NOW) == []


@pytest.mark.parametrize("bad", [
    sleep_record(0, 1440, 100, [(2, 10)]),
    sleep_record(0, 100, 1500, [(2, 10)]),
    bytes([0, 2, 1, 0]),  # L < 4
])
def test_sleep_corruption_stops_but_keeps_earlier(bad):
    good = sleep_record(1, 100, 200, [(2, 100)])
    after = sleep_record(0, 300, 400, [(2, 100)])
    result = p.parse_sleep(sleep_frame(good, bad, after), NOW)
    assert [s["start"] for s in result] == [YESTERDAY + timedelta(minutes=100)]


def test_sleep_record_past_payload_end_and_short_count():
    good = sleep_record(1, 100, 200, [(0x02, 100)])
    assert len(p.parse_sleep(sleep_frame(good, good[:-1]), NOW)) == 1
    assert len(p.parse_sleep(sleep_frame(good, count=3), NOW)) == 1


# --------------------------------------------------------------- settings


@pytest.mark.parametrize("packet, expected", [
    (uart(0x16, 0x01, 0x01, 0x0F, 0x05), {"kind": "heart_rate", "enabled": True, "interval_min": 15}),
    (uart(0x16, 0x01, 0x02, 0x05), {"kind": "heart_rate", "enabled": False, "interval_min": 5}),
    (uart(0x2C, 0x01, 0x01, 0x1E), {"kind": "spo2", "enabled": True}),
    (uart(0x2C, 0x01, 0x00), {"kind": "spo2", "enabled": False}),
    (uart(0x36, 0x01, 0x00), {"kind": "stress", "enabled": False}),
    (uart(0x38, 0x01, 0x01), {"kind": "hrv", "enabled": True}),
    (uart(0x3A, 0x03, 0x01, 0x01), {"kind": "temperature", "enabled": True}),
    (uart(0x3A, 0x03, 0x01, 0x00), {"kind": "temperature", "enabled": False}),
])
def test_pref(packet, expected):
    assert p.parse_pref(packet) == expected
    assert p.parse_pref(bytearray(packet)) == expected


@pytest.mark.parametrize("packet", [b"", uart(0x03, 80, 0), uart(0x43, 0xFF), uart(0x96, 1, 1, 5),
                                    b"\x16\x01", b"\x16\x01\x01", b"\x2c\x01", b"\x3a\x03\x01"])
def test_pref_rejects_non_settings(packet):
    with pytest.raises(ValueError):
        p.parse_pref(packet)


# ------------------------------------- regressions: differential classes


def test_c1_truncated_series_data_packet_is_skipped():
    assert p.parse_stress([bytes.fromhex("37011e18")], DAY) == []
    assert p.parse_hr_log([bytes.fromhex("150250")], DAY) == []
    full = uart(0x37, 0x01, 0x1E, 24)
    assert p.parse_stress([full[:15]], DAY) == [(MIDNIGHT, 24)]  # checksum byte not needed
    assert p.parse_stress([full[:14]], DAY) == []  # one value byte short


def test_c2_duplicate_sub_index_keeps_first_valid_value_per_slot():
    pk = [uart(0x37, 1, 0x1E, 0, 50, 60), uart(0x37, 1, 0x1E, 70, 0, 61)]
    assert p.parse_stress(pk, DAY) == [
        (MIDNIGHT, 70), (MIDNIGHT + timedelta(minutes=30), 50), (MIDNIGHT + timedelta(hours=1), 60)]


def test_c3_last_slot_kept_when_slot_length_does_not_divide_day():
    pk = [uart(0x15, 0, 18, 7), uart(0x15, 17, 0, 80)]  # slot 205 starts at 23:55
    assert p.parse_hr_log(pk, DAY) == [(MIDNIGHT + timedelta(hours=23, minutes=55), 80)]


def test_c4_duplicate_steps_slot_keeps_first():
    a = steps_data(MIDNIGHT, 4, 0, 2, 1, 100, 1)
    b = steps_data(MIDNIGHT, 4, 1, 2, 1, 200, 1)
    assert p.parse_steps([steps_header(0), a, b]) == [(MIDNIGHT + timedelta(hours=1), 100, 1, 1)]


def test_c5_repeated_day_block_keeps_first_valid_value():
    spo2 = spo2_block(1, {0: (95, 97)}) + spo2_block(1, {0: (96, 100), 1: (90, 90)})
    assert p.parse_spo2(frame(0x2A, spo2), NOW) == [(YESTERDAY, 96), (YESTERDAY + timedelta(hours=1), 90)]
    temp = temp_block(1, {0: 100, 1: 0}) + temp_block(1, {0: 120, 1: 110})
    assert p.parse_temperature(frame(0x25, temp), NOW) == [
        (YESTERDAY, 30.0), (YESTERDAY + timedelta(minutes=30), 31.0)]


def test_c6_lone_half_hour_value_in_cut_off_block_is_kept():
    payload = temp_block(0, {})[:50] + bytes([1, 0x1E, 121])
    assert p.parse_temperature(frame(0x25, payload), NOW) == [(YESTERDAY, 32.1)]


def test_c7_short_pref_reply_with_its_flag_byte_is_decoded():
    assert p.parse_pref(b"\x2c\x01\x01") == {"kind": "spo2", "enabled": True}
    assert p.parse_pref(b"\x16\x01\x01\x0a") == {"kind": "heart_rate", "enabled": True, "interval_min": 10}


def test_c8_temperature_pref_byte1_not_checked():
    assert p.parse_pref(b"\x3a\x00\x00\x01") == {"kind": "temperature", "enabled": True}


def test_c9a_unrepresentable_start_day_skips_record_and_continues():
    payload = bytes.fromhex("bc270f00d54602000401000000000600000a00020a")
    first = datetime(1, 1, 1)
    assert p.parse_sleep(payload, first) == [
        {"start": first, "end": first + timedelta(minutes=10), "stages": [(first, "light", 10)]}]


def test_c9b_stages_running_past_datetime_max_are_cut():
    payload = bytes.fromhex("bc271300db7101001000000a0002ff02ff02ff02ff02ff02ff")
    last_day = datetime(9999, 12, 31)
    [session] = p.parse_sleep(payload, datetime(9999, 12, 31, 12, 0))
    assert session["start"] == last_day and session["end"] == last_day + timedelta(minutes=10)
    starts = [stage[0] for stage in session["stages"]]
    assert starts == [last_day + timedelta(minutes=255 * i) for i in range(len(starts))]
    assert len(starts) == 6  # the sixth starts at 21:15; only the cursor after it overflows


# ------------------------------------------------------- extreme dates

def test_extreme_dates_and_random_lengths_never_raise():
    rng = random.Random(7)
    for when in (datetime.min, datetime.max):
        for _ in range(200):
            blob = bytes(rng.randrange(256) for _ in range(rng.randrange(80)))
            for kind in (0x25, 0x27, 0x2A):
                f = frame(kind, blob)
                p.parse_spo2(f, when), p.parse_temperature(f, when), p.parse_sleep(f, when)
            p.parse_hr_log([bytes([0x15]) + blob[:15]], when)
            p.parse_stress([bytes([0x37]) + blob[:15]], when)
