"""read_connected.py: the steps summary printed at the end of a run (decoded by
parsers.parse_steps; synthetic packets pin the printed numbers) and what --restore
may write to the ring: a checked backup, real true/false states and only the
heart-rate intervals that docs/PROTOCOL.md records. Also the ring pin: the Mac's sync connects only to
the ring pinned in ring-pin.local.json, and to none without a pin."""
import asyncio
import fnmatch
import inspect
import json
import os
import shutil
import subprocess
import sys
import tempfile
import uuid
from argparse import Namespace
from datetime import datetime
from pathlib import Path
from types import SimpleNamespace

import pytest
from ring_client import make_packet

import read_connected as R
import ring_guard as G
from ring_standin import RingStandIn


def pkt(*b):
    """16-byte UART packet with checksum."""
    p = bytearray(16)
    p[: len(b)] = bytes(b)
    p[15] = sum(p[:15]) & 0xFF
    return bytes(p)


PACKETS = [
    pkt(0x16, 0x01, 0x02, 0x1E),  # a settings reply: not a steps packet, ignored
    pkt(0x43, 0xF0, 0x03, 0x01),  # header: calories x10
    pkt(0x43, 0x26, 0x11, 0x13, 0x29, 0, 3, 0x10, 0x00, 0xE8, 0x03, 0x20, 0x03),  # 10:15
    pkt(0x43, 0x26, 0x11, 0x13, 0x2A, 1, 3, 0x05, 0x00, 0x64, 0x00, 0x50, 0x00),  # 10:30
    pkt(0x43, 0x26, 0x11, 0x13, 0x2B, 2, 3, 0x03, 0x00, 0xFA, 0x00, 0x78, 0x00),  # 10:45
]


def test_steps_summary_numbers():
    assert R.steps_summary(PACKETS) == \
        "steps today: 1350 over 3 15-min slots, calories 240, distance 1000 m"


def test_steps_summary_old_calorie_protocol():
    old = [pkt(0x43, 0xF0, 0x01, 0x00), PACKETS[2]]
    assert R.steps_summary(old) == "steps today: 1000 over 1 15-min slots, calories 16, distance 800 m"


def test_steps_summary_no_data():
    assert R.steps_summary([pkt(0x43, 0xFF, 0x00, 0x01)]) == "steps today: no data yet"
    assert R.steps_summary([]) == "steps today: no data yet"


# ---------- --restore: what may be written to the ring ----------
class _Tap:
    def __init__(self):
        self.sent = []

    async def request(self, client, cmd, sub, timeout=3.0):
        self.sent.append((cmd, list(sub)))


def _restore(backup):
    tap = _Tap()
    asyncio.run(R.write_prefs(None, tap, backup))
    return tap.sent


def test_restore_writes_a_stored_interval_that_the_protocol_notes_record():
    assert _restore({"heart_rate": {"enabled": True, "interval_min": 10}}) == [(0x16, [0x02, 0x01, 10])]
    assert _restore({"heart_rate": {"enabled": True, "interval_min": 5}}) == [(0x16, [0x02, 0x01, 5])]
    assert _restore({"heart_rate": {"enabled": False, "interval_min": 60}}) == [(0x16, [0x02, 0x02, 60])]
    assert list(R.HR_INTERVALS_OK) == [5, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55, 60]


def test_restore_never_writes_an_interval_the_protocol_notes_do_not_record(capsys):
    default = R.HR_INTERVAL_MIN
    for bad in (0, 4, 7, 13, 59, 61, 255, -1, True, "30", 12.5, 30.0, [30], {"minutes": 30}):
        assert _restore({"heart_rate": {"enabled": False, "interval_min": bad}}) == [(0x16, [0x02, 0x02, default])]
        said = capsys.readouterr().out  # the substitution is said out loud
        assert "is not one of 5, 10, ... 60 minutes" in said and f"writing {default}" in said


def test_restore_without_stored_interval_uses_default_and_says_so(capsys):
    default = R.HR_INTERVAL_MIN
    for entry in ({"enabled": True}, {"enabled": True, "interval_min": None}):
        assert _restore({"heart_rate": entry}) == [(0x16, [0x02, 0x01, default])]
        assert f"no interval given; writing {default}" in capsys.readouterr().out


def test_restore_leaves_a_setting_without_a_stored_state_alone(capsys):
    backup = {"spo2": {"error": "no reply"}, "hrv": {"enabled": True, "raw": "38 01 01"}, "not_a_setting": 7}
    assert _restore(backup) == [(0x38, [0x02, 0x01])]
    assert "spo2: no on/off state stored; left as it is" in capsys.readouterr().out


def test_write_prefs_returns_what_it_wrote_and_names_what_it_ignored(capsys):
    backup = {"spo2": {"error": "no reply"}, "hrv": {"enabled": True}, "SPO2": {"enabled": False},
              "heart_rate": {"enabled": False, "interval_min": 15}}
    tap = _Tap()
    assert asyncio.run(R.write_prefs(None, tap, backup)) == ["hrv", "heart_rate"]
    assert tap.sent == [(0x38, [0x02, 0x01]), (0x16, [0x02, 0x02, 15])]
    said = capsys.readouterr().out
    assert "'SPO2': not a setting this tool knows (heart_rate, spo2, stress, hrv, temperature); ignored" in said


BAD_BACKUPS = [
    None, [], "enabled", 7,
    {"heart_rate": {"enabled": True, "interval_min": 30}, "spo2": None},
    {"heart_rate": {"enabled": True, "interval_min": 30}, "spo2": 1},
    {"heart_rate": {"enabled": True, "interval_min": 30}, "spo2": "enabled"},
    {"heart_rate": {"enabled": True, "interval_min": 30}, "spo2": ["enabled"]},
    {"heart_rate": {"enabled": "false", "interval_min": 30}},
    {"heart_rate": {"enabled": 2}},
    {"heart_rate": {"enabled": None}},
    {"hrv": {"enabled": True}, "temperature": {"enabled": "off"}},
    {"stress": {"enabled": 0}},
    {"spo2": {"enabled": 1}},
]


@pytest.mark.parametrize("backup", BAD_BACKUPS, ids=lambda b: json.dumps(b)[:60])
def test_restore_refuses_a_bad_backup_before_anything_is_written(backup):
    assert R.prefs_problems(backup)
    tap = _Tap()
    with pytest.raises(ValueError, match="settings not written"):
        asyncio.run(R.write_prefs(None, tap, backup))
    assert tap.sent == []  # not even the entries before the bad one


def test_load_backup_stops_with_a_message_when_the_file_is_unusable(tmp_path):
    good = tmp_path / "good.json"
    good.write_text(json.dumps({"heart_rate": {"enabled": True, "interval_min": 30}, "spo2": {"error": "no reply"}}))
    assert R.load_backup(good)["heart_rate"]["interval_min"] == 30
    for name, text in (("empty.json", ""), ("broken.json", "{bad"), ("list.json", "[]"),
                       ("flipped.json", '{"spo2": {"enabled": "false"}}'),
                       ("deep.json", '{"heart_rate": ' + "[" * 100000 + "]" * 100000 + "}")):
        (tmp_path / name).write_text(text)
        with pytest.raises(SystemExit, match="Nothing was written to the ring"):
            R.load_backup(tmp_path / name)
    with pytest.raises(SystemExit, match="Nothing was written to the ring"):
        R.load_backup(tmp_path / "missing.json")


@pytest.mark.parametrize("text", ["{}", '{"Heart_Rate": {"enabled": true}, "SPO2": {"enabled": false}}',
                                  '{"settings": {"spo2": {"enabled": false}}}', '{"not_a_setting": 7}'])
def test_load_backup_refuses_a_file_that_names_none_of_the_settings(tmp_path, text):
    (tmp_path / "other.json").write_text(text)
    with pytest.raises(SystemExit, match="it names none of the settings .*Nothing was written to the ring"):
        R.load_backup(tmp_path / "other.json")


def test_restore_checks_the_backup_before_it_looks_for_the_ring(tmp_path, monkeypatch):
    async def no_ring():
        raise AssertionError("the ring was contacted before the backup was checked")

    monkeypatch.setattr(R, "connected_ring", no_ring)
    bad = tmp_path / "bad.json"
    bad.write_text('{"heart_rate": {"enabled": true, "interval_min": 30}, "spo2": null}')
    with pytest.raises(SystemExit, match="spo2 is not a settings entry"):
        asyncio.run(R.main(Namespace(restore=str(bad))))


def test_an_empty_restore_name_is_still_a_restore(monkeypatch):
    async def no_ring():
        raise AssertionError("the ring was contacted")

    monkeypatch.setattr(R, "connected_ring", no_ring)
    with pytest.raises(SystemExit, match=r"--restore: no file name given\. Nothing was written"):
        asyncio.run(R.main(Namespace(restore="")))


class _Client:
    async def __aenter__(self):
        return self

    async def __aexit__(self, *exc):
        return False


def _run_restore(monkeypatch, tmp_path, backup, ring):
    async def found():
        return Namespace(name="ring stand-in")

    monkeypatch.setattr(R, "connected_ring", found)
    monkeypatch.setattr(R, "make_client", lambda dev, record_to=None: _Client())
    monkeypatch.setattr(R, "Tap", lambda client: ring)
    monkeypatch.setattr(R, "HERE", tmp_path)
    (tmp_path / "backup.json").write_text(json.dumps(backup))
    asyncio.run(R.main(Namespace(restore=str(tmp_path / "backup.json"))))


def test_restore_says_which_settings_it_wrote_and_shows_the_ring_afterwards(monkeypatch, tmp_path, capsys):
    ring = RingStandIn(enabled=True, interval_min=30)
    backup = {"heart_rate": {"enabled": False, "interval_min": 10}, "spo2": {"error": "no reply"},
              "hrv": {"enabled": False}}
    _run_restore(monkeypatch, tmp_path, backup, ring)
    assert ring.sent == [(0x16, [0x02, 0x02, 10]), (0x38, [0x02, 0x00])]
    said = capsys.readouterr().out
    assert "wrote heart_rate, hrv. The ring's settings now: " in said
    now = json.loads(said.split("The ring's settings now: ")[1])
    assert now["heart_rate"]["enabled"] is False and now["heart_rate"]["interval_min"] == 10
    assert now["hrv"]["enabled"] is False and now["spo2"]["enabled"] is True  # spo2 was left as it was


def test_restore_says_so_when_it_wrote_nothing(monkeypatch, tmp_path, capsys):
    ring = RingStandIn(enabled=True, interval_min=30)
    _run_restore(monkeypatch, tmp_path, {n: {"error": "no reply"} for n in R.PREFS}, ring)
    assert ring.sent == []
    assert "wrote nothing. The ring's settings now: " in capsys.readouterr().out


def test_every_packet_write_prefs_can_build_passes_the_guard():
    for on in (True, False):
        for iv in list(R.HR_INTERVALS_OK) + [0, 7, None]:  # bad intervals are replaced, so they pass too
            sent = _restore({n: {"enabled": on, "interval_min": iv} for n in R.PREFS})
            assert len(sent) == len(R.PREFS)
            for cmd, sub in sent:
                G.check("uart", make_packet(cmd, bytearray(sub)))


def test_the_sync_profile_passes_the_same_checks():
    from ring_sync import PROFILE
    assert R.prefs_problems(PROFILE) == []
    sent = _restore(PROFILE)
    assert (0x16, [0x02, 0x01, PROFILE["heart_rate"]["interval_min"]]) in sent and len(sent) == len(PROFILE)
    for cmd, sub in sent:
        G.check("uart", make_packet(cmd, bytearray(sub)))


# ---------- the one ring this Mac may sync (ring-pin.local.json) ----------
# Every address, name and identifier below is made up at run time from pieces, so that no file in the
# repository holds anything shaped like a ring's address, name or identifier.
REPO = Path(__file__).resolve().parent.parent


def _address(seed: int) -> str:
    return ":".join(f"{(seed * 16 + i) & 0xFF:02X}" for i in range(6))


def _manufacturer_data(address: str) -> dict:
    return {R.RING_COMPANY_ID: R.RING_DATA_PREFIX + bytes.fromhex(address.replace(":", ""))}


def _end(seed: int) -> str:
    return "".join("abcdefgh"[(seed + i) % 8] for i in range(2)) + str(10 + seed)


def _adv(address=None, name=None, data=None):
    """An advertisement callback's data: the ring's address in its manufacturer data, a name, or both."""
    return SimpleNamespace(manufacturer_data=data if data is not None else
                           (_manufacturer_data(address) if address else {}), local_name=name)


def _ring(seed: int, end: str | None = None):
    """(device, advertisement) for a made-up ring; its name ends with `end` (default: one from the seed)."""
    name = "ring" + "_" + (end or _end(seed))
    dev = SimpleNamespace(name=name, address=str(uuid.uuid4()).upper())
    return dev, _adv(_address(seed), name)


def _scanner(events, manager=None, during=None):
    """A stand-in for bleak's BleakScanner. Each listen hands every (device, advertisement) in `events` to
    the detection callback, in order, as macOS calls it once per packet; `during` runs inside the window."""
    class Scanner:
        listens = []

        def __init__(self, detection_callback=None):
            self._backend = SimpleNamespace(_manager=SimpleNamespace(central_manager=manager))
            self._callback = detection_callback

        async def __aenter__(self):
            type(self).listens.append(len(events))
            assert self._callback is not None, "a listen needs the detection callback"
            for dev, adv in events:
                self._callback(dev, adv)
            if during:
                during()
            return self

        async def __aexit__(self, *exc):
            return None

    return Scanner


class _NoScanner:
    """Fails as soon as anything tries to use Bluetooth."""

    def __init__(self, *args, **kwargs):
        raise AssertionError("Bluetooth was used")

    @staticmethod
    async def discover(*args, **kwargs):
        raise AssertionError("a scan was started")

    @staticmethod
    async def find_device_by_filter(*args, **kwargs):
        raise AssertionError("a scan was started")


class _Peripheral:
    def __init__(self, name, state=2, identifier=None):
        self._id, self._name, self._state = identifier or str(uuid.uuid4()).upper(), name, state

    def identifier(self):
        return SimpleNamespace(UUIDString=lambda: self._id)

    def name(self):
        return self._name

    def state(self):
        return self._state  # 2 is connected


class _Manager:
    """A stand-in for the CoreBluetooth central manager: macOS holds a link to `held` (listed under the
    UART service); `known` are the peripherals it knows by identifier (default: `held`). Identifiers are
    compared without case, as NSUUID does."""

    def __init__(self, held, known=None):
        self.held, self.known = held, held if known is None else known

    def retrieveConnectedPeripheralsWithServices_(self, services):
        return list(self.held)

    def retrievePeripheralsWithIdentifiers_(self, identifiers):
        wanted = {str(i).upper() for i in identifiers}
        return [p for p in self.known if p._id.upper() in wanted]

    def delegate(self):
        return None


@pytest.fixture
def slept(monkeypatch):
    """asyncio.sleep records how long it was asked to wait and returns at once (the listen window)."""
    waits = []

    async def sleep(seconds, result=None):
        waits.append(seconds)
        return result

    monkeypatch.setattr(asyncio, "sleep", sleep)
    return waits


@pytest.fixture
def pin_home(tmp_path, monkeypatch, slept):
    """The pin file and .ring_id in tmp_path; Foundation and CBUUID as stand-ins (Linux has neither)."""
    monkeypatch.setattr(R, "PIN_FILE", tmp_path / "ring-pin.local.json")
    monkeypatch.setattr(R, "KNOWN_ID_FILE", tmp_path / ".ring_id")
    nsuuid = SimpleNamespace(alloc=lambda: SimpleNamespace(initWithUUIDString_=lambda text: text))
    monkeypatch.setitem(sys.modules, "Foundation", SimpleNamespace(NSUUID=nsuuid))
    monkeypatch.setattr(R, "CBUUID", SimpleNamespace(UUIDWithString_=lambda text: text))
    return tmp_path


def _write_pin(path, address, mac_id=None):
    path.write_text(json.dumps({"schema": 1, "address": address, "name_end": "ab12", "mac_peripheral_id": mac_id}))


def test_ring_address_reads_the_manufacturer_data():
    address = _address(3)
    assert R.ring_address(_manufacturer_data(address)) == address
    raw = bytes.fromhex(address.replace(":", ""))
    longer = {R.RING_COMPANY_ID: R.RING_DATA_PREFIX + raw + b"\x00\x01", 0x004C: b"\x02\x15"}
    assert R.ring_address(longer) == address  # extra bytes and other companies' data do not matter


def test_ring_address_ignores_other_data():
    raw = bytes.fromhex(_address(4).replace(":", ""))
    for data in (None, {}, {0x004C: R.RING_DATA_PREFIX + raw}, {R.RING_COMPANY_ID: b"\x00\x00" + raw},
                 {R.RING_COMPANY_ID: R.RING_DATA_PREFIX + raw[:5]}, {R.RING_COMPANY_ID: "text"}):
        assert R.ring_address(data) is None


def test_pick_pinned_takes_only_the_pinned_ring():
    mine, other = object(), object()
    found = [(other, _address(1)), (mine, _address(2)), (object(), None)]
    assert R.pick_pinned(found, _address(2)) is mine
    assert R.pick_pinned(found, _address(2).lower()) is mine
    # Two devices claiming the pinned address: neither is taken.
    assert R.pick_pinned(found + [(object(), _address(2))], _address(2)) is None


def test_pick_pinned_returns_none_when_only_another_ring_is_near():
    assert R.pick_pinned([(object(), _address(1)), (object(), None)], _address(2)) is None
    assert R.pick_pinned([], _address(2)) is None


# What one listen heard: macOS can call back once for the advertising packet and once for the scan
# response, each with part of the data; bleak keeps only the last of them.
def _device(name=None):
    return SimpleNamespace(name=name, address=str(uuid.uuid4()).upper())


def test_sightings_name_first_then_the_address():
    heard, dev = R.RingSightings(), _device()
    heard.add(dev, _adv(name="ring" + "_" + _end(1)))
    heard.add(dev, _adv(_address(1)))
    assert heard.found() == [(dev, _address(1), "ring" + "_" + _end(1))] and heard.mixed() == 0


def test_sightings_address_first_then_a_name_only_callback_is_still_matched():
    heard, dev = R.RingSightings(), _device()
    heard.add(dev, _adv(_address(2)))
    heard.add(dev, _adv(name="ring" + "_" + _end(2)))  # the last callback carries no manufacturer data
    heard.add(dev, _adv())  # nor a name: the last name heard is kept
    assert heard.found() == [(dev, _address(2), "ring" + "_" + _end(2))]
    assert R.pick_pinned([(d, a) for d, a, _n in heard.found()], _address(2)) is dev


def test_sightings_two_addresses_under_one_identifier_are_refused():
    heard, dev, other = R.RingSightings(), _device(), _device()
    heard.add(dev, _adv(_address(3), "ring" + "_" + _end(3)))
    heard.add(other, _adv(_address(4)))
    heard.add(dev, _adv(_address(5)))
    assert heard.found() == [(other, _address(4), None)] and heard.mixed() == 1


def test_sightings_ignore_another_companys_data():
    heard, dev = R.RingSightings(), _device("ring" + "_" + _end(6))
    raw = bytes.fromhex(_address(6).replace(":", ""))
    heard.add(dev, _adv(data={0x004C: R.RING_DATA_PREFIX + raw}))
    assert heard.found() == [] and heard.mixed() == 0
    heard.add(dev, _adv(data={0x004C: b"\x02\x15", R.RING_COMPANY_ID: R.RING_DATA_PREFIX + raw}))
    assert heard.found() == [(dev, _address(6), "ring" + "_" + _end(6))]  # the device's own name


def test_no_pin_raises_before_any_scan(tmp_path, monkeypatch):
    monkeypatch.setattr(R, "PIN_FILE", tmp_path / "ring-pin.local.json")
    monkeypatch.setattr(R, "KNOWN_ID_FILE", tmp_path / ".ring_id")
    monkeypatch.setattr(R, "BleakScanner", _NoScanner)
    with pytest.raises(R.RingNotPinned, match=r"No ring is pinned on this Mac, so it connects to none\..*"
                                              r"\.venv/bin/python mac/read_connected\.py --pin"):
        asyncio.run(R.connected_ring())
    assert not (tmp_path / ".ring_id").exists() and not (tmp_path / "ring-pin.local.json").exists()


BAD_PINS = {
    "empty": "", "not-json": "{bad", "list": "[]", "deep": "[" * 100000 + "]" * 100000,
    "no-schema": json.dumps({"address": _address(5)}),
    "schema-2": json.dumps({"schema": 2, "address": _address(5)}),
    "schema-true": json.dumps({"schema": True, "address": _address(5)}),
    "no-address": json.dumps({"schema": 1}),
    "five-pairs": json.dumps({"schema": 1, "address": _address(5)[:-3]}),
    "seven-pairs": json.dumps({"schema": 1, "address": _address(5) + ":00"}),
    "no-colons": json.dumps({"schema": 1, "address": _address(5).replace(":", "")}),
    "not-hex": json.dumps({"schema": 1, "address": "G" + _address(5)[1:]}),
    "number": json.dumps({"schema": 1, "address": 7}),
    "bad-mac-id": json.dumps({"schema": 1, "address": _address(5), "mac_peripheral_id": "first"}),
    "mac-id-number": json.dumps({"schema": 1, "address": _address(5), "mac_peripheral_id": 1}),
    "name-end-number": json.dumps({"schema": 1, "address": _address(5), "name_end": 1234}),
}
BAD_PIN_TEXT = r"ring-pin\.local\.json: this ring pin cannot be used .*To pin the ring again.*read_connected\.py --pin"


@pytest.mark.parametrize("text", BAD_PINS.values(), ids=BAD_PINS.keys())
def test_a_bad_pin_file_stops_with_a_message_before_any_scan(pin_home, monkeypatch, text):
    pin = pin_home / "ring-pin.local.json"
    pin.write_text(text)
    monkeypatch.setattr(R, "BleakScanner", _NoScanner)
    with pytest.raises(R.RingNotPinned, match=BAD_PIN_TEXT):  # a RuntimeError: ring_sync records the run
        asyncio.run(R.connected_ring())
    assert pin.read_text() == text and not (pin_home / ".ring_id").exists()


def test_a_pin_file_that_cannot_be_read_stops_too(pin_home, monkeypatch):
    (pin_home / "ring-pin.local.json").mkdir()
    monkeypatch.setattr(R, "BleakScanner", _NoScanner)
    with pytest.raises(R.RingNotPinned, match="this ring pin cannot be used"):
        asyncio.run(R.connected_ring())


def test_ring_sync_records_a_bad_pin_as_a_failed_run_with_its_reason(tmp_path, monkeypatch, capsys):
    import ring_sync as S
    import store
    (tmp_path / "ring-pin.local.json").write_text(BAD_PINS["schema-2"])
    monkeypatch.setattr(R, "PIN_FILE", tmp_path / "ring-pin.local.json")
    monkeypatch.setattr(R, "BleakScanner", _NoScanner)
    monkeypatch.setattr(sys, "argv", ["ring_sync.py", "--db", str(tmp_path / "ring.db")])
    with pytest.raises(SystemExit) as stop:
        S.main()
    assert stop.value.code == 1
    rows = store.connect(str(tmp_path / "ring.db")).execute("SELECT status, notes FROM sync_runs").fetchall()
    assert len(rows) == 1 and rows[0][0] == "failed"
    assert json.loads(rows[0][1])["error"].startswith("RingNotPinned: ")
    assert "this ring pin cannot be used" in json.loads(rows[0][1])["error"]
    assert "read_connected.py --pin" in capsys.readouterr().out


def test_load_pin_reads_a_good_pin(tmp_path):
    assert R.load_pin(tmp_path / "missing.json") is None
    mac_id = str(uuid.uuid4())
    _write_pin(tmp_path / "pin.json", _address(6).lower(), mac_id)
    pin = R.load_pin(tmp_path / "pin.json")
    assert pin["address"] == _address(6).lower() and pin["mac_peripheral_id"] == mac_id


def test_the_pin_check_for_auto_sync_only_reads_the_pin(tmp_path):
    import ast
    import ring_pin
    source = (REPO / "mac" / "ring_pin.py").read_text()
    imported = set()
    for node in ast.walk(ast.parse(source)):
        if isinstance(node, ast.Import):
            imported |= {alias.name.split(".")[0] for alias in node.names}
        elif isinstance(node, ast.ImportFrom):
            imported.add((node.module or "").split(".")[0])
    assert imported <= {"json", "os", "re", "sys", "tempfile", "pathlib"}, imported  # nothing for Bluetooth
    copy = tmp_path / "ring_pin.py"
    copy.write_text(source)

    def run():
        done = subprocess.run([sys.executable, "-I", str(copy)], capture_output=True, text=True, cwd=tmp_path,
                              timeout=60)
        return done.returncode, done.stdout + done.stderr

    assert run() == (ring_pin.NO_PIN, "")
    (tmp_path / "ring-pin.local.json").write_text(BAD_PINS["not-json"])
    code, said = run()
    assert code == ring_pin.BAD_PIN and said.count("\n") == 1
    assert said.startswith(f"{tmp_path / 'ring-pin.local.json'}: this ring pin cannot be used (it is not a ring pin)")
    assert said.rstrip().endswith("To pin the ring again, run this in Terminal on this Mac: "
                                  ".venv/bin/python mac/read_connected.py --pin")
    _write_pin(tmp_path / "ring-pin.local.json", _address(7))
    assert run() == (0, "")


def test_the_ring_is_never_chosen_by_name_or_list_position():
    source = inspect.getsource(R.connected_ring)
    assert "peripherals[0]" not in source and "[0]" not in source
    assert 'startswith(("R0", "R1"))' not in source and "startswith" not in source
    assert "find_device_by_filter" not in source
    # The pin check is the first statement, before the Foundation import and any scanner.
    body = source.split('"""', 2)[2].strip().splitlines()
    assert body[0].strip().startswith("pin = load_pin()")
    assert body[1].strip() == "if pin is None:" and body[2].strip() == "raise RingNotPinned(NOT_PINNED)"


def test_connected_ring_takes_only_the_pinned_ring_and_learns_its_mac_identifier(pin_home, monkeypatch, capsys,
                                                                                  slept):
    other, mine = _ring(1), _ring(2)
    _write_pin(pin_home / "ring-pin.local.json", _address(2))
    scanner = _scanner([other, mine], _Manager([]))
    monkeypatch.setattr(R, "BleakScanner", scanner)
    assert asyncio.run(R.connected_ring()) is mine[0]
    pin = json.loads((pin_home / "ring-pin.local.json").read_text())
    assert pin["mac_peripheral_id"] == mine[0].address and pin["address"] == _address(2)
    assert (pin_home / ".ring_id").read_text() == mine[0].address
    said = capsys.readouterr().out
    assert "another ring nearby was ignored" in said and other[0].name not in said
    assert scanner.listens == [2] and slept == [8]  # one listen of 8 s
    assert not list(pin_home.glob(".tmp-*"))


def test_connected_ring_finds_the_pinned_ring_when_the_last_callback_has_no_address(pin_home, monkeypatch):
    mine = _device()
    _write_pin(pin_home / "ring-pin.local.json", _address(2))
    events = [(mine, _adv(_address(2))), (mine, _adv(name="ring" + "_" + _end(2))), (_ring(1)[0], _adv())]
    monkeypatch.setattr(R, "BleakScanner", _scanner(events, _Manager([])))
    assert asyncio.run(R.connected_ring(attempts=1)) is mine


def test_connected_ring_never_takes_a_device_that_sent_two_ring_addresses(pin_home, monkeypatch, capsys):
    dev = _device()
    _write_pin(pin_home / "ring-pin.local.json", _address(2))
    events = [(dev, _adv(_address(2))), (dev, _adv(_address(3)))]
    monkeypatch.setattr(R, "BleakScanner", _scanner(events, _Manager([])))
    assert asyncio.run(R.connected_ring(attempts=1)) is None
    assert "a device nearby sent two different ring addresses and was ignored" in capsys.readouterr().out


def test_connected_ring_never_takes_another_ring(pin_home, monkeypatch, capsys):
    _write_pin(pin_home / "ring-pin.local.json", _address(2))
    stranger = _Peripheral("ring" + "_" + _end(1))
    monkeypatch.setattr(R, "BleakScanner", _scanner([_ring(1), _ring(3)], _Manager([stranger])))
    assert asyncio.run(R.connected_ring(attempts=2)) is None  # no Mac identifier yet: no held link is used
    assert not (pin_home / ".ring_id").exists()
    assert json.loads((pin_home / "ring-pin.local.json").read_text())["mac_peripheral_id"] is None
    assert capsys.readouterr().out.count("this Mac holds a ring it cannot identify") == 1


def test_connected_ring_uses_a_held_link_only_to_the_pinned_ring(pin_home, monkeypatch):
    stranger, mine = _Peripheral("ring" + "_" + _end(1)), _Peripheral("ring" + "_" + _end(2))
    _write_pin(pin_home / "ring-pin.local.json", _address(2), mine._id.lower())
    monkeypatch.setattr(R, "BleakScanner", _scanner([_ring(1)], _Manager([stranger, mine])))
    dev = asyncio.run(R.connected_ring())
    assert dev.address == mine._id and dev.name == mine.name()
    assert (pin_home / ".ring_id").read_text() == mine._id
    monkeypatch.setattr(R, "BleakScanner", _scanner([_ring(1)], _Manager([stranger])))
    assert asyncio.run(R.connected_ring(attempts=1)) is None


def test_a_held_ring_found_by_its_stored_identifier_must_be_connected(pin_home, monkeypatch):
    mine = _Peripheral("ring" + "_" + _end(2))
    same_id_not_connected = _Peripheral("ring" + "_" + _end(2), state=0, identifier=mine._id)
    _write_pin(pin_home / "ring-pin.local.json", _address(2), mine._id.lower())  # stored in lower case
    manager = _Manager([], known=[same_id_not_connected, mine])  # not listed under the UART service
    monkeypatch.setattr(R, "BleakScanner", _scanner([], manager))
    dev = asyncio.run(R.connected_ring(attempts=1))
    assert dev.address == mine._id and dev.details[0] is mine
    monkeypatch.setattr(R, "BleakScanner", _scanner([], _Manager([], known=[same_id_not_connected])))
    assert asyncio.run(R.connected_ring(attempts=1)) is None


def test_a_new_mac_identifier_for_the_pinned_ring_replaces_the_stored_one(pin_home, monkeypatch):
    old_id = str(uuid.uuid4()).upper()
    _write_pin(pin_home / "ring-pin.local.json", _address(2), old_id)
    mine = _ring(2)
    monkeypatch.setattr(R, "BleakScanner", _scanner([_ring(1), mine], _Manager([])))
    assert asyncio.run(R.connected_ring(attempts=1)) is mine[0]
    pin = json.loads((pin_home / "ring-pin.local.json").read_text())
    assert pin["mac_peripheral_id"] == mine[0].address != old_id and pin["address"] == _address(2)


@pytest.mark.parametrize("stored", [False, True], ids=["no-identifier-stored", "stored-identifier-not-held"])
def test_a_held_ring_that_cannot_be_identified_is_never_used_and_is_logged(pin_home, monkeypatch, capsys, stored):
    stranger = _Peripheral("ring" + "_" + _end(1))
    _write_pin(pin_home / "ring-pin.local.json", _address(2), str(uuid.uuid4()) if stored else None)
    monkeypatch.setattr(R, "BleakScanner", _scanner([], _Manager([stranger])))
    assert asyncio.run(R.connected_ring(attempts=3)) is None
    said = capsys.readouterr().out
    assert said.count("this Mac holds a ring it cannot identify, so it is not used. To release it, run "
                      ".venv/bin/python tools/unpair_ring.py --unpair in Terminal on this Mac (without --unpair "
                      "it only shows what it would do), or remove the ring in System Settings > Bluetooth.") == 1
    assert stranger.name() not in said and not (pin_home / ".ring_id").exists()
    # With nothing held, nothing is said about it.
    monkeypatch.setattr(R, "BleakScanner", _scanner([], _Manager([])))
    assert asyncio.run(R.connected_ring(attempts=1)) is None
    assert "cannot identify" not in capsys.readouterr().out


def _moved(path):
    """Move the pin file away (as a person deleting it would), without removing anything."""
    return lambda: os.replace(path, path.with_name("moved-away.json"))


def test_a_repin_made_during_the_scan_is_kept(pin_home, monkeypatch):
    path = pin_home / "ring-pin.local.json"
    _write_pin(path, _address(2))
    repinned = {"schema": 1, "address": _address(3), "name_end": _end(3), "mac_peripheral_id": None}
    monkeypatch.setattr(R, "BleakScanner", _scanner([_ring(2)], _Manager([]),
                                                    during=lambda: R.save_pin(repinned, path)))
    asyncio.run(R.connected_ring(attempts=1))
    assert json.loads(path.read_text()) == repinned  # the new pin is not overwritten with the old one


def test_a_pin_file_removed_during_the_scan_is_not_made_again(pin_home, monkeypatch, capsys):
    path = pin_home / "ring-pin.local.json"
    _write_pin(path, _address(2))
    monkeypatch.setattr(R, "BleakScanner", _scanner([_ring(2)], _Manager([]), during=_moved(path)))
    asyncio.run(R.connected_ring(attempts=1))
    assert not path.exists()
    assert "the ring pin changed during this run" in capsys.readouterr().out


def test_save_pin_writes_through_a_temp_file_of_its_own_and_removes_nothing(tmp_path, monkeypatch):
    path = tmp_path / "ring-pin.local.json"
    leftovers = [tmp_path / ".tmp-ring-pin.local.json", tmp_path / ".tmp-left.local.json"]
    for left in leftovers:  # temp files left by failed writes before
        left.write_text("half a pin")
    used = []
    real_replace = os.replace
    monkeypatch.setattr(os, "replace", lambda src, dst: (used.append(Path(src).name), real_replace(src, dst)))
    pin = {"schema": 1, "address": _address(4), "name_end": _end(4), "mac_peripheral_id": None}
    R.save_pin(pin, path)
    R.save_pin(pin, path)
    assert R.load_pin(path) == pin and all(left.read_text() == "half a pin" for left in leftovers)
    assert len(set(used)) == 2 and all(n.startswith(".tmp-") and n.endswith(".local.json") for n in used)
    assert not {n for n in used} & {left.name for left in leftovers}


def _pin_with(monkeypatch, pin_home, events, typed, terminal=True):
    monkeypatch.setattr(sys, "stdin", SimpleNamespace(isatty=lambda: terminal))
    scanner = _scanner(events)
    monkeypatch.setattr(R, "BleakScanner", scanner)
    asked = []

    def ask(question):
        asked.append(question)
        return typed

    path = pin_home / "ring-pin.local.json"
    asyncio.run(R.pin_ring(path=path, ask=ask))
    return path, asked, scanner


def test_pin_refuses_without_a_terminal(pin_home, monkeypatch):
    monkeypatch.setattr(sys, "stdin", SimpleNamespace(isatty=lambda: False))
    monkeypatch.setattr(R, "BleakScanner", _NoScanner)
    with pytest.raises(SystemExit, match=r"run it by hand in Terminal.*Nothing was pinned\."):
        asyncio.run(R.pin_ring(path=pin_home / "ring-pin.local.json", ask=lambda q: _end(2)))
    assert not (pin_home / "ring-pin.local.json").exists()


def test_one_ring_listed_and_a_wrong_name_typed_pins_nothing(pin_home, monkeypatch, capsys):
    # Only the second person's ring advertises; the end typed is that of the ring that is not here.
    with pytest.raises(SystemExit, match=r"No ring nearby has a name ending in those characters\. Nothing was pinned\."):
        _pin_with(monkeypatch, pin_home, [_ring(1)], _end(2))
    assert not (pin_home / "ring-pin.local.json").exists()
    said = capsys.readouterr().out
    assert "1) a ring whose address ends " + _address(1)[-5:] in said
    assert ("ring" + "_" + _end(1)) not in said  # the full name is never shown


@pytest.mark.parametrize("typed", ["", "b11", "ab111", _end(1)[:3] + "-"])
def test_a_typed_end_that_is_not_4_matching_characters_pins_nothing(pin_home, monkeypatch, typed):
    with pytest.raises(SystemExit, match="Nothing was pinned"):
        _pin_with(monkeypatch, pin_home, [_ring(1)], typed)
    assert not (pin_home / "ring-pin.local.json").exists()


def test_two_rings_matching_the_typed_end_pins_nothing(pin_home, monkeypatch):
    end = _end(1)
    with pytest.raises(SystemExit, match=r"More than one ring matches\. Nothing was pinned\."):
        _pin_with(monkeypatch, pin_home, [_ring(1, end), _ring(2), _ring(3, end.upper())], end)
    assert not (pin_home / "ring-pin.local.json").exists()


def test_no_ring_advertising_pins_nothing_and_says_how_to_release_a_held_ring(pin_home, monkeypatch):
    with pytest.raises(SystemExit) as stop:
        _pin_with(monkeypatch, pin_home, [], _end(1))
    assert stop.value.code == (
        "No ring is advertising near this Mac. A ring connected to a phone, or held by this Mac, does not show up "
        "here. Put the ring next to this Mac and make sure no phone is connected to it. If this Mac holds the "
        "ring, release it first: run .venv/bin/python tools/unpair_ring.py --unpair in Terminal on this Mac "
        "(without --unpair it only shows what it would do), or remove the ring in System Settings > Bluetooth. "
        "Then run this again. Nothing was pinned.")
    assert not (pin_home / "ring-pin.local.json").exists()


def test_a_device_that_sent_two_ring_addresses_is_not_offered(pin_home, monkeypatch, capsys):
    dev = _device()
    events = [(dev, _adv(_address(1), "ring" + "_" + _end(1))), (dev, _adv(_address(2))), _ring(3)]
    with pytest.raises(SystemExit, match="No ring nearby has a name ending in those characters"):
        _pin_with(monkeypatch, pin_home, events, _end(1))
    said = capsys.readouterr().out
    assert "1) a ring whose address ends " + _address(3)[-5:] in said and "2)" not in said


def test_bluetooth_not_ready_pins_nothing_and_says_what_to_do(pin_home, monkeypatch):
    from bleak.exc import BleakError

    class Off:
        def __init__(self, *args, **kwargs):  # bleak's scanner fails when it is made
            raise BleakError("Bluetooth device is turned off")

    monkeypatch.setattr(sys, "stdin", SimpleNamespace(isatty=lambda: True))
    monkeypatch.setattr(R, "BleakScanner", Off)
    with pytest.raises(SystemExit, match=r"Bluetooth is not ready on this Mac.*run this again\. Nothing was pinned\."):
        asyncio.run(R.pin_ring(path=pin_home / "ring-pin.local.json", ask=lambda q: _end(1)))
    assert not (pin_home / "ring-pin.local.json").exists()


def test_the_right_name_end_pins_that_ring(pin_home, monkeypatch, capsys, slept):
    typed = _end(2).upper()
    path, asked, scanner = _pin_with(monkeypatch, pin_home, [_ring(1), _ring(2), _ring(3)], typed)
    assert json.loads(path.read_text()) == {"schema": 1, "address": _address(2), "name_end": typed,
                                            "mac_peripheral_id": None}
    assert R.load_pin(path)["address"] == _address(2)
    assert scanner.listens == [3] and slept == [10]  # one listen of 10 s
    assert len(asked) == 1 and "type the last 4 characters of the ring's name" in asked[0]
    said = capsys.readouterr().out
    assert f"This Mac now syncs only the ring whose name ends in {typed}." in said
    assert "replaces" not in said and "could not be read" not in said
    assert not list(pin_home.glob(".tmp-*"))


def test_the_right_name_end_pins_a_ring_whose_name_and_address_came_apart(pin_home, monkeypatch):
    dev = _device()
    events = [(dev, _adv(_address(2))), (dev, _adv(name="ring" + "_" + _end(2))), _ring(1)]
    path, _asked, _scanner_used = _pin_with(monkeypatch, pin_home, events, _end(2))
    assert json.loads(path.read_text())["address"] == _address(2)


def test_pin_replaces_a_pin_that_cannot_be_used(pin_home, monkeypatch, capsys):
    (pin_home / "ring-pin.local.json").write_text(BAD_PINS["not-json"])
    path, _asked, _scanner_used = _pin_with(monkeypatch, pin_home, [_ring(1), _ring(2)], _end(2))
    assert R.load_pin(path)["address"] == _address(2)
    said = capsys.readouterr().out
    assert "The old pin in ring-pin.local.json could not be read, so it was replaced." in said
    assert f"This Mac now syncs only the ring whose name ends in {_end(2)}." in said


def test_pin_never_says_replaced_when_the_write_fails(pin_home, monkeypatch, capsys):
    (pin_home / "ring-pin.local.json").mkdir()  # cannot be read as a pin, and cannot be replaced by a file
    with pytest.raises(SystemExit, match=r"Could not write ring-pin\.local\.json .*Nothing was pinned\."):
        _pin_with(monkeypatch, pin_home, [_ring(1), _ring(2)], _end(2))
    said = capsys.readouterr().out
    assert "replaced" not in said and "now syncs only" not in said
    assert (pin_home / "ring-pin.local.json").is_dir()  # left as it was


def test_pin_says_when_it_replaces_a_good_pin(pin_home, monkeypatch, capsys):
    _write_pin(pin_home / "ring-pin.local.json", _address(1))
    _pin_with(monkeypatch, pin_home, [_ring(2)], _end(2))
    assert "This replaces the ring pinned before." in capsys.readouterr().out


def test_the_pin_step_only_listens():
    for part in (R.pin_ring, R.listen_for_rings, R.RingSightings):
        source = inspect.getsource(part)
        for word in ("connect(", "Client(", "write_gatt_char", "send_packet", "make_client", "connected_ring",
                     "Tap(", "discover(", "find_device"):
            assert word not in source, (part.__name__, word)
    assert "listen_for_rings(" in inspect.getsource(R.pin_ring)
    assert "listen_for_rings(" in inspect.getsource(R.connected_ring)
    listen = inspect.getsource(R.listen_for_rings)
    assert "BleakScanner(detection_callback=heard.add)" in listen and listen.count("BleakScanner") == 1


def test_the_pin_file_is_git_ignored_and_none_is_committed(tmp_path):
    names = ("ring-pin.local.json", Path(tempfile.mkstemp(dir=tmp_path, prefix=".tmp-", suffix=".local.json")[1]).name)
    git = shutil.which("git") if (REPO / ".git").exists() else None
    if git and subprocess.run([git, "-C", str(REPO), "rev-parse"], capture_output=True).returncode == 0:
        for name in names:  # ask git itself, so a later "!" line in any .gitignore is caught
            ignored = subprocess.run([git, "-C", str(REPO), "check-ignore", "-q", "--no-index", name])
            assert ignored.returncode == 0, name
        tracked = subprocess.run([git, "-C", str(REPO), "ls-files", "--", "*ring-pin*"], capture_output=True,
                                 text=True)
        assert tracked.returncode == 0 and tracked.stdout.strip() == ""  # no pin and no example pin is committed
        return
    patterns = [ln.strip() for ln in (REPO / ".gitignore").read_text().splitlines()
                if ln.strip() and not ln.startswith("#")]
    for name in names:  # without git: the patterns at least cover both names
        assert any(fnmatch.fnmatch(name, p) for p in patterns), name


def test_ring_sync_stops_without_a_pin(tmp_path, monkeypatch):
    import ring_sync as S
    assert S.connected_ring is R.connected_ring
    monkeypatch.setattr(R, "PIN_FILE", tmp_path / "ring-pin.local.json")
    monkeypatch.setattr(R, "BleakScanner", _NoScanner)
    with pytest.raises(R.RingNotPinned):
        asyncio.run(S.sync(None, datetime(2026, 3, 14, 8)))


def test_the_pin_flag_runs_only_the_pin_step(monkeypatch):
    calls = []

    async def pin_ring():
        calls.append("pin_ring")

    async def never(*args, **kwargs):
        raise AssertionError("not the pin step")

    monkeypatch.setattr(R, "pin_ring", pin_ring)
    monkeypatch.setattr(R, "main", never)
    monkeypatch.setattr(R, "connected_ring", never)
    monkeypatch.setattr(R, "BleakScanner", _NoScanner)
    R.run(["--pin"])
    assert calls == ["pin_ring"]


def test_a_hand_run_without_a_pin_says_how_to_pin(tmp_path, monkeypatch):
    async def never(*args, **kwargs):
        raise AssertionError("--pin was not asked for")

    monkeypatch.setattr(R, "PIN_FILE", tmp_path / "ring-pin.local.json")
    monkeypatch.setattr(R, "BleakScanner", _NoScanner)
    monkeypatch.setattr(R, "pin_ring", never)
    with pytest.raises(SystemExit) as stop:
        R.run([])
    assert stop.value.code == R.NOT_PINNED
    assert not (tmp_path / "ring-pin.local.json").exists()


def test_auto_sync_does_not_sync_without_a_usable_pin():
    lines = (REPO / "scripts" / "auto_sync.sh").read_text().splitlines()

    def index(pred):
        return next(i for i, ln in enumerate(lines) if pred(ln))

    selftest = index(lambda ln: '"--note-selftest"' in ln)
    check = index(lambda ln: "ring_pin.py" in ln and not ln.lstrip().startswith("#"))
    none = index(lambda ln: ln.startswith("if [[ $PIN -eq 3 ]]; then echo "))
    bad = index(lambda ln: ln.startswith('if [[ $PIN -eq 4 ]]; then print -r -- "not syncing: $PIN_MSG"'))  # not echo
    done = index(lambda ln: ln.startswith("DONE="))
    sync = index(lambda ln: "ring_sync.py" in ln)
    assert selftest < check < none < bad < done < sync
    assert lines[check] == "PIN_MSG=$(.venv/bin/python mac/ring_pin.py 2>&1); PIN=$?"
    for line in (lines[none], lines[bad]):
        assert line.rstrip().endswith("; exit 0; fi") and "osascript" not in line and ".fails" not in line
    assert "read_connected.py --pin" in lines[none]
    assert "-f ring-pin.local.json" not in "\n".join(lines)  # the pin is read, not only looked for
