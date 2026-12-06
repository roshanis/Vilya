"""The phone guard's golden file matches what ring_guard.py says today.

If ring_guard.py changes, regenerate it: .venv/bin/python tools/make_guard_golden.py
(and the Swift RingGuard tests then check the phone's guard against the new answers)."""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import make_guard_golden as M  # noqa: E402


def test_golden_is_up_to_date():
    assert M.OUT.read_text() == M.render(M.build()), "run tools/make_guard_golden.py"


def test_golden_covers_every_id_and_the_forbidden_ones_are_refused():
    data = json.loads(M.OUT.read_text())
    uart = [bytes.fromhex(h) for ch, h, _ in data["cases"] if ch == "uart"]
    assert {p[0] for p in uart if len(p) == 16} == set(range(256))
    for ch, h, r in data["cases"]:
        p = bytes.fromhex(h)
        if ch == "uart" and len(p) == 16 and p[0] in (0x08, 0xFF, 0xC9, 0xCA, 0x7F, 0x80, 0x04, 0x0F, 0xA1):
            assert r != -1, h
        if ch not in ("uart", "v2"):
            assert r != -1, h


def test_generator_reads_no_ring_data():
    text = (ROOT / "tools" / "make_guard_golden.py").read_text()
    for word in ("ring.db", "backups", "exports", "vectors-private", "sqlite3", "read_connected", "ring_sync"):
        assert word not in text
