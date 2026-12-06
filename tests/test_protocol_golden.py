"""The RingProtocol golden file is current, and its fixed points match docs/PROTOCOL.md."""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import make_protocol_golden as G  # noqa: E402


def test_golden_file_is_current():
    assert G.OUT.read_text() == G.render(), "run tools/make_protocol_golden.py"
    assert G.main(["--check"]) == 0


def test_documented_v2_requests():
    commands = json.loads(G.render())["commands"]
    v2 = {c["type"]: c["hex"] for c in commands if c["command"] == "v2"}
    assert v2 == {"spo2": "BC 2A 01 00 FF 00 FF", "sleep": "BC 27 01 00 FF 00 FF",
                  "temperature": "BC 25 01 00 3E 81 02"}


def test_crc_check_value_and_checksum():
    assert G.crc16_modbus(list(b"123456789")) == 0x4B37
    assert G.uart(0x03, [])[-1] == 0x03
    assert len(G.uart(0x43, [3, 0x0F, 0x00, 0x5F, 0x01])) == 16


def test_no_never_sent_id_in_golden():
    never = {0x08, 0xFF, 0xC9, 0xCA, 0x7F, 0x80, 0x0F, 0x04, 0xA1, 0x1E}
    for c in json.loads(G.render())["commands"]:
        if c["hex"] and c["characteristic"] == "uartWrite":
            assert int(c["hex"][:2], 16) not in never
