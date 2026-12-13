"""The hand-run tools in tools/ (probe.py, diag.py, unpair_ring.py) connect to the ring pinned on this
Mac, like the sync, unless the person types --name or --address for one run. Without a pin they connect
to no ring. unpair_ring.py releases only the pinned ring and never guesses between two."""
import asyncio
import importlib.util
import json
from pathlib import Path

import pytest

import ring_pin
from ring_pin import RingNotPinned, pick_unpair_target, tool_target

HERE = Path(__file__).resolve().parent.parent
# Made up, and built in pieces so the privacy check never mistakes them for a real ring's.
PIN = {"schema": 1, "address": ":".join(["A0"] * 5 + ["01"]), "name_end": "EE01"}
NAME_A, NAME_B = "R09" + "_EE01", "R09" + "_FF02"


@pytest.fixture
def pin_file(tmp_path, monkeypatch):
    path = tmp_path / "ring-pin.local.json"
    monkeypatch.setattr(ring_pin, "PIN_FILE", path)
    return path


def _load_tool(name):
    spec = importlib.util.spec_from_file_location(f"tool_{name}", HERE / "tools" / f"{name}.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


# ---------- tool_target ----------
def test_with_a_pin_the_tools_use_the_pinned_ring(pin_file):
    pin_file.write_text(json.dumps(PIN))
    assert tool_target(None, None) == ("pinned", None)


def test_without_a_pin_the_tools_connect_to_no_ring(pin_file):
    with pytest.raises(RingNotPinned, match="--name or --address"):
        tool_target(None, None)


def test_a_typed_name_or_address_is_used_for_that_run(pin_file):
    assert tool_target("R0", None) == ("name", "R0")
    assert tool_target(None, "0000-1111") == ("address", "0000-1111")


def test_a_broken_pin_is_reported_not_skipped(pin_file):
    pin_file.write_text("{not a pin")
    with pytest.raises(RingNotPinned, match="cannot be used"):
        tool_target(None, None)


# ---------- probe.py and diag.py go through it ----------
def test_probe_connects_to_the_pinned_ring(pin_file, monkeypatch):
    pin_file.write_text(json.dumps(PIN))
    probe = _load_tool("probe")
    seen = object()

    async def pinned():
        return seen

    async def no_scan(**_kw):
        raise AssertionError("must not scan by name")

    monkeypatch.setattr(probe, "connected_ring", pinned)
    monkeypatch.setattr(probe.BleakScanner, "discover", no_scan)
    assert asyncio.run(probe.find_address(None, None)) is seen


def test_probe_without_a_pin_stops_before_bluetooth(pin_file, monkeypatch):
    probe = _load_tool("probe")

    async def never():
        raise AssertionError("must not look for a ring")

    monkeypatch.setattr(probe, "connected_ring", never)
    with pytest.raises(SystemExit, match="No ring is pinned"):
        asyncio.run(probe.find_address(None, None))


def test_diag_without_a_pin_stops_before_bluetooth(pin_file, monkeypatch):
    diag = _load_tool("diag")

    async def never():
        raise AssertionError("must not look for a ring")

    monkeypatch.setattr(diag, "connected_ring", never)
    with pytest.raises(SystemExit, match="No ring is pinned"):
        asyncio.run(diag.main(None))


def test_diag_with_a_pin_uses_the_pinned_ring(pin_file, monkeypatch):
    pin_file.write_text(json.dumps(PIN))
    diag = _load_tool("diag")
    asked = []

    async def pinned():
        asked.append(True)
        return None  # not found: diag says so and stops

    monkeypatch.setattr(diag, "connected_ring", pinned)
    asyncio.run(diag.main(None))
    assert asked == [True]


# ---------- unpair_ring.py: only the pinned ring ----------
A, B = object(), object()
PEERS = [(A, NAME_A, "11111111-2222-3333-4444-555555555555"),
         (B, NAME_B, "66666666-7777-8888-9999-000000000000")]


def test_unpair_takes_the_pinned_ring_by_this_macs_identifier():
    pin = {**PIN, "mac_peripheral_id": "66666666-7777-8888-9999-000000000000"}
    assert pick_unpair_target(PEERS, pin)[0] is B


def test_unpair_takes_the_pinned_ring_by_its_name_end():
    assert pick_unpair_target(PEERS, PIN)[0] is A


def test_unpair_leaves_everything_when_the_pinned_ring_is_not_held():
    pin = {**PIN, "name_end": "0000"}
    ring, why = pick_unpair_target(PEERS, pin)
    assert ring is None and "not the pinned one" in why


def test_unpair_without_a_pin_takes_the_only_ring_and_never_guesses_between_two():
    assert pick_unpair_target(PEERS[:1], None)[0] is A
    ring, why = pick_unpair_target(PEERS, None)
    assert ring is None and "refusing to guess" in why


def test_unpair_with_nothing_held_does_nothing():
    ring, why = pick_unpair_target([], PIN)
    assert ring is None and "Nothing to do" in why
