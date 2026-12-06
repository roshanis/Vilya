"""RingKit's RingDecode golden files (ios/RingKit/Tests/RingDecodeTests/Golden) match what parsers.py
decodes today. Regenerate with tools/make_decode_golden.py after a deliberate change to parsers.py,
tests/vectors or docs/DECODER-NOTES.md."""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import make_decode_golden as G  # noqa: E402


def test_decode_golden_files_are_up_to_date():
    files = {
        "vectors.json": G.vector_cases(),
        "decoder_notes.json": G.note_cases(),
        "extras.json": G.extra_cases(),
        "random.json": G.random_cases(),
    }
    for name, cases in files.items():
        path = G.OUT / name
        assert path.exists(), f"missing {path}: run tools/make_decode_golden.py"
        assert path.read_text() == G.dump(cases), f"{name} is out of date: run tools/make_decode_golden.py"


def test_decode_golden_files_hold_no_identifiers():
    for path in sorted(G.OUT.glob("*.json")):
        text = path.read_text(encoding="utf-8")
        assert not re.search(r"(?i)\b[0-9a-f]{2}(:[0-9a-f]{2}){5}\b", text), path   # MAC address
        assert not re.search(r"R0\d_[0-9A-Fa-f]{4}", text), path                        # ring name
        assert "/Users/" not in text and "@" not in text, path
