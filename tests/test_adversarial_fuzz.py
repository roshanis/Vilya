import random
from datetime import datetime
import parsers as P
NOW = datetime(2026, 11, 13, 12, 0)

def _fuzz(fn, gen, n=3000):
    rnd = random.Random(1); errs = {}
    for _ in range(n):
        x = gen(rnd)
        try: fn(x)
        except Exception as e: errs.setdefault(type(e).__name__, x)
    return errs

def pk(cmd):
    return lambda r: [bytes([cmd] + [r.choice([0, 1, 2, 0x12, 0x99, 0xF0, 0xFF, r.randrange(256)]) for _ in range(15)]) for _ in range(r.randrange(1, 5))]
def frame(t):
    def g(r):
        body = bytes(r.randrange(256) for _ in range(r.randrange(0, 120)))
        return bytes([0xBC, t, len(body) & 255, len(body) >> 8, 0, 0]) + body
    return g

def test_fuzz_steps(): assert not _fuzz(P.parse_steps, pk(0x43))
def test_fuzz_stress(): assert not _fuzz(lambda p: P.parse_stress(p, NOW), pk(0x37))
def test_fuzz_hr(): assert not _fuzz(lambda p: P.parse_hr_log(p, NOW), pk(0x15))
def test_fuzz_spo2(): assert not _fuzz(lambda f: P.parse_spo2(f, NOW), frame(0x2a))
def test_fuzz_temp(): assert not _fuzz(lambda f: P.parse_temperature(f, NOW), frame(0x25))
def test_fuzz_sleep(): assert not _fuzz(lambda f: P.parse_sleep(f, NOW), frame(0x27))
def test_short_steps_packet(): P.parse_steps([bytes([0x43, 0x26, 0x11, 0x13])])
def test_short_hr_packet(): P.parse_hr_log([bytes([0x15, 0x00])], NOW)
