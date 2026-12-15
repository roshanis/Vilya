# SPDX-License-Identifier: MIT
"""Hostile-input and boundary tests for parsers.py that need no extra packages.

Written by a reviewer working from docs/PROTOCOL.md, docs/PARSER-INTERFACE.md and
the finished module only. The property-based tests are in test_decoder_fuzz.py."""
import time
from datetime import date, datetime, timedelta

import parsers as p


def uart(*data):
    body = bytes(data) + bytes(15 - len(data))
    return body + bytes([sum(body) & 0xFF])


def frame(kind, payload, n=None):
    """A big-data frame with a zero CRC field; ``n`` overrides the length field."""
    n = len(payload) if n is None else n
    return bytes([0xBC, kind, n & 0xFF, (n >> 8) & 0xFF, 0, 0]) + payload


def check_rows(rows):
    assert isinstance(rows, list)
    for r in rows:
        assert isinstance(r, tuple)
        assert type(r[0]) is datetime and r[0].tzinfo is None
        assert r[0].second == 0 and r[0].microsecond == 0
    ts = [r[0] for r in rows]
    assert ts == sorted(ts)


def gen(seq):
    return (x for x in seq)


def enc_sleep(recs):
    out = bytes([len(recs)])
    for d, s, e, stg in recs:
        body = bytes([s & 0xFF, s >> 8, e & 0xFF, e >> 8]) + b"".join(bytes(x) for x in stg)
        out += bytes([d, len(body)]) + body
    return out


# ---------------------------------------------------------- steps cases

def test_steps_bad_dates():
    for y, m, d in [(0x24, 0x02, 0x30), (0x24, 0x13, 0x01), (0x24, 0x01, 0x00), (0x2A, 1, 1),
                    (0x24, 0x00, 0x01), (0x23, 0x02, 0x29), (0x24, 0x1A, 1)]:
        assert p.parse_steps([uart(0x43, y, m, d, 4, 0, 1, 1, 0, 1, 0, 1, 0)]) == []
    assert len(p.parse_steps([uart(0x43, 0x24, 0x02, 0x29, 95, 0, 1, 1, 0, 1, 0, 1, 0)])) == 1
    assert p.parse_steps([uart(0x43, 0x24, 0x02, 0x29, 96, 0, 1, 1, 0, 1, 0, 1, 0)]) == []
    r = p.parse_steps([uart(0x43, 0x99, 0x12, 0x31, 95, 0, 1, 1, 0, 1, 0, 1, 0)])
    assert r == [(datetime(2099, 12, 31, 23, 45), 1, None, 1)]  # no header: calories unknown


def test_steps_no_data_and_order():
    assert p.parse_steps([uart(0x43, 0xFF)]) == []
    pk = [uart(0x43, 0x24, 3, 0x10, s, 0, 1, 2, 0, 3, 0, 4, 0) for s in (50, 3, 95, 0)]
    pk.insert(2, uart(0x43, 0xF0, 3, 1))
    r = p.parse_steps(gen(pk))
    assert [x[0].hour * 4 + x[0].minute // 15 for x in r] == [0, 3, 50, 95]
    assert all(x[2] == 20 for x in r)


# ---------------------------------------------------------- HR / series

def test_hr_boundaries():
    d = datetime(2024, 2, 29, 23, 59, 59, 999999)
    vals = list(range(1, 255)) * 2
    pk = [uart(0x15, 0, 40, 5), uart(0x15, 1, 0, 0, 0, 0, *vals[:9])]
    for s in range(2, 40):
        pk.append(uart(0x15, s, *vals[9 + 13 * (s - 2):9 + 13 * (s - 1)]))
    r = p.parse_hr_log(gen(pk), d)
    check_rows(r)
    assert r[-1][0] == datetime(2024, 2, 29, 23, 55)
    assert len(r) <= 288
    assert p.parse_hr_log(pk + [uart(0x15, 0xFF)], d) == []
    # missing packet leaves a gap
    r2 = p.parse_hr_log([uart(0x15, 0, 4, 5), uart(0x15, 3, 80)], d)
    assert r2 == [(datetime(2024, 2, 29) + timedelta(minutes=5 * (9 + 13)), 80)]
    assert p.parse_hr_log([uart(0x15, 3, 80)] * 3, date(9999, 12, 31)) == \
        [(datetime(9999, 12, 31) + timedelta(minutes=110), 80)]


def test_stress_slots():
    d = date(2024, 1, 1)
    r = p.parse_stress([uart(0x37, 4, *range(1, 14))], d)
    assert [t for t, _ in r][:10] == [datetime(2024, 1, 1) + timedelta(minutes=30 * k) for k in range(38, 48)]
    assert len(r) == 10
    r = p.parse_hrv([uart(0x39, 1, 0x1E, *range(1, 13)), uart(0x39, 2, *range(20, 33))], d)
    assert [v for _, v in r] == list(range(1, 13)) + list(range(20, 33))


# ------------------------------------------------------------ big data

def test_reassemble_lying_length_and_big():
    assert p.reassemble_bigdata([frame(0x2A, b"\x01\x02", n=5)]) == []
    assert p.reassemble_bigdata([bytes(5) + frame(0x2A, b"")]) == [frame(0x2A, b"")]
    big = bytes(1_000_000)
    t = time.perf_counter()
    assert p.reassemble_bigdata([big, frame(0x27, b"\x00")]) == [frame(0x27, b"\x00")]
    one = frame(0x25, b"")
    assert len(p.reassemble_bigdata([one * 160_000])) == 160_000
    assert len(p.reassemble_bigdata(gen(bytes([b]) for b in one * 20000))) == 20000
    assert time.perf_counter() - t < 10


def test_reassemble_frame_whose_payload_looks_like_a_header():
    inner = bytes([0xBC, 0x25, 0, 0, 0, 0])  # a complete, empty frame as payload
    outer = frame(0x2A, inner)
    assert p.reassemble_bigdata([outer]) == [outer]
    assert p.reassemble_bigdata([outer, frame(0x27, b"\x00")]) == [outer, frame(0x27, b"\x00")]


def test_spo2_days_255_and_bounds():
    blocks = b""
    for d in (255, 200, 7, 1, 0):
        blocks += bytes([d]) + bytes([95, 98]) * 24
    now = datetime(2024, 3, 1, 23, 59, 59, 999999)
    r = p.parse_spo2(frame(0x2A, blocks), now)
    check_rows(r)
    assert len(r) == 5 * 24
    assert r[0][0] == datetime(2024, 3, 1) - timedelta(days=255)
    assert {v for _, v in r} == {96}
    r = p.parse_spo2(frame(0x2A, blocks), datetime(1, 1, 1))
    check_rows(r)
    assert len(r) == 24
    r = p.parse_temperature(frame(0x25, bytes([255, 30]) + bytes([1] * 48)), date(2024, 1, 1))
    check_rows(r)
    assert len(r) == 48 and r[0][1] == 20.1


def test_sleep_edge_lengths():
    now = datetime(2024, 3, 10, 7, 1, 2, 3)
    base = lambda L, extra=b"": bytes([1, 0, L, 10, 0, 20, 0]) + extra
    assert len(p.parse_sleep(frame(0x27, base(4)), now)) == 1
    assert p.parse_sleep(frame(0x27, base(4)), now)[0]["stages"] == []
    assert len(p.parse_sleep(frame(0x27, base(5, b"\x02")), now)) == 1
    for L in (0, 1, 2, 3):
        assert p.parse_sleep(frame(0x27, base(L)), now) == []
    r = p.parse_sleep(frame(0x27, bytes([1, 3, 6]) + (1400).to_bytes(2, "little") + (30).to_bytes(2, "little") + b"\x07\x05"), now)
    assert r[0]["start"] == datetime(2024, 3, 6, 23, 20) and r[0]["end"] == datetime(2024, 3, 7, 0, 30)
    assert r[0]["stages"] == [(datetime(2024, 3, 6, 23, 20), "0x07", 5)]
    assert p.parse_sleep(frame(0x27, b"\x00"), now) == []
    assert p.parse_sleep(frame(0x27, b""), now) == []


# ------------------------------------------------------------ scale / speed

def test_large_inputs_and_speed():
    d = datetime(2024, 3, 10)
    many = [uart(0x43, 0x24, 3, 0x10, i % 96, 0, 1, 1, 0, 1, 0, 1, 0) for i in range(100_000)]
    t = time.perf_counter()
    assert len(p.parse_steps(gen(many))) == 96
    many_hr = [uart(0x15, 1 + i % 39, *([70] * 13)) for i in range(100_000)]
    assert len(p.parse_hr_log(gen(many_hr), d)) == 288
    assert time.perf_counter() - t < 15
    assert p.parse_sleep(frame(0x27, bytes(1_000_000)), d) == []
    assert isinstance(p.parse_spo2(frame(0x2A, bytes([1, 95, 97]) * 20000), d), list)


def _timed(fn, *a):
    best = 1e9
    for _ in range(5):
        t = time.perf_counter()
        fn(*a)
        best = min(best, time.perf_counter() - t)
    return best


def test_one_day_is_fast():
    d = datetime(2024, 3, 10, 12, 34, 56, 789)
    steps = [uart(0x43, 0xF0, 96, 1)] + [uart(0x43, 0x24, 3, 0x10, s, s, 96, 5, 0, 100, 0, 70, 0) for s in range(96)]
    hr = [uart(0x15, 0, 34, 5), uart(0x15, 1, 0, 0, 0, 0, *[70] * 9)] + [uart(0x15, s, *[70] * 13) for s in range(2, 34)]
    stress = [uart(0x37, 0, 5), uart(0x37, 1, 30, *[40] * 12)] + [uart(0x37, s, *[40] * 13) for s in range(2, 5)]
    spo2 = frame(0x2A, b"".join(bytes([k]) + bytes([95, 98]) * 24 for k in range(7, -1, -1)))
    temp = frame(0x25, b"".join(bytes([k, 30]) + bytes([150]) * 48 for k in range(7, -1, -1)))
    sleep = frame(0x27, enc_sleep([(k, 1380, 420, [(2, 60), (3, 60), (4, 60), (5, 60)] * 2) for k in range(7)]))
    for fn, args in [(p.parse_steps, (steps,)), (p.parse_hr_log, (hr, d)), (p.parse_stress, (stress, d)),
                     (p.parse_hrv, ([bytes([0x39]) + x[1:] for x in stress], d)),
                     (p.parse_spo2, (spo2, d)), (p.parse_temperature, (temp, d)), (p.parse_sleep, (sleep, d)),
                     (p.reassemble_bigdata, ([spo2[:20], spo2[20:] + temp + sleep],))]:
        assert _timed(fn, *args) < 0.5, fn.__name__  # generous: CI machines vary


def test_memoryview_inputs_do_not_raise():
    d = datetime(2024, 3, 10)
    mv = memoryview(uart(0x43, 0x24, 3, 0x10, 1, 0, 1, 1, 0, 1, 0, 1, 0))
    assert len(p.parse_steps([mv])) == 1
    assert p.parse_stress([memoryview(uart(0x37, 1, 30, 5))], d)
    f = frame(0x2A, bytes([0, 95, 97]))
    assert p.parse_spo2(memoryview(f), d)
    assert p.reassemble_bigdata([memoryview(f)]) == [f]
