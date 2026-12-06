"""RingKit's end-to-end golden file (ios/RingKit/Tests/RingKitTests/Golden/e2e.json) matches what
the Mac's own ingest, store and scores code makes of the same synthetic reply packets today.
Regenerate with tools/make_e2e_golden.py after a deliberate change to parsers.py, ingest.py,
store.py, scores.py, note_facts.py, battery_stats.py or build_dashboard.day_baseline."""
import re
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import make_e2e_golden  # noqa: E402


@pytest.mark.skipif(sys.version_info < (3, 12), reason="sum() of floats changed in Python 3.12")
def test_e2e_golden_file_is_up_to_date():
    path = make_e2e_golden.OUT
    assert path.exists(), f"missing {path}: run tools/make_e2e_golden.py"
    assert path.read_text(encoding="utf-8") == make_e2e_golden.make(), \
        "e2e.json is out of date: run tools/make_e2e_golden.py"


def test_e2e_golden_file_holds_no_identifiers():
    text = make_e2e_golden.OUT.read_text(encoding="utf-8")
    assert text.startswith('{"about":"Synthetic data only')
    assert not re.search(r"(?i)\b[0-9a-f]{2}(:[0-9a-f]{2}){5}\b", text)   # MAC address
    assert not re.search(r"R0\d_[0-9A-Fa-f]{4}", text)                      # ring name
    assert "/Users/" not in text and "@" not in text


def test_e2e_replies_never_hold_a_command_the_guard_refuses():
    """The golden holds replies only; none starts with an id the phone must never send."""
    import json
    data = json.loads(make_e2e_golden.OUT.read_text(encoding="utf-8"))
    never = {0x08, 0xFF, 0xC9, 0xCA, 0x7F, 0x80, 0x0F, 0x04, 0xA1, 0x1E}
    for label, _at, packets in data["batches"]:
        if label.startswith("big:"):
            continue
        for hexstr in packets:
            assert bytes.fromhex(hexstr)[0] not in never, label
