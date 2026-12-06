"""Colmi R09 one-shot: connect, (optionally) sync clock + enable all background
logging, read everything, then watch a window for ring notifications and Mac
input events.

Works whether macOS holds the ring as a HID device (attaches to that link via
CoreBluetooth) or the ring is advertising (falls back to a scan).

Protocol constants: see docs/PROTOCOL.md; docs/PROVENANCE.md says where they come from.

Usage (run from Terminal.app or another app that holds the macOS Bluetooth permission):
  .venv/bin/python read_connected.py --set-time --enable-logging --listen-input --seconds 60
  .venv/bin/python read_connected.py --restore settings-backup-XXXX.json
  .venv/bin/python read_connected.py --pin   (once, by hand: choose the one ring this Mac may sync)
"""
import argparse
import asyncio
import json
import os
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

from bleak import BleakScanner
from bleak.backends.device import BLEDevice
from CoreBluetooth import CBUUID

from colmi_r02_client.client import Client
from colmi_r02_client.packet import make_packet
from colmi_r02_client import steps

import parsers as P
import ring_pin
from ring_pin import (NOT_PINNED, PIN_COMMAND, RING_COMPANY_ID, RING_DATA_PREFIX,  # noqa: F401 (read_connected's names)
                      RingNotPinned, pick_pinned, pin_problem, ring_address)

HERE = Path(__file__).parent
UART_SVC = "6E40FFF0-B5A3-F393-E0A9-E50E24DCCA9E"
UART_TX = "6e400003-b5a3-f393-e0a9-e50e24dcca9e"
V2_SVC = "DE5BF728-D711-4E47-AF26-65E3012A5DC7"
DEVICE_INFO_SVC = "0000180A-0000-1000-8000-00805F9B34FB"
STOP_REALTIME_HR = make_packet(0x6A, bytearray(b"\x01\x00\x00"))


def gatt_services() -> list[str] | None:
    """Services to discover. With RING_GATT_FILTER=1 only the data services are
    discovered, never HID (0x1812), so macOS has no reason to bond the ring as a
    mouse again once the existing bond is removed. Off by default (prepared)."""
    if os.environ.get("RING_GATT_FILTER") == "1":
        return [UART_SVC, V2_SVC, DEVICE_INFO_SVC]
    return None


UART_RX = "6e400002-b5a3-f393-e0a9-e50e24dcca9e"
V2_WRITE = "de5bf72a-d711-4e47-af26-65e3012a5dc7"


def guard_writes(bleak_client) -> None:
    """Route every GATT write through ring_guard (allow-list + tx log). Applied at
    the lowest level, so library calls are covered too."""
    import ring_guard
    raw_write = bleak_client.write_gatt_char

    async def guarded(char, data, response=None):
        uuid = str(getattr(char, "uuid", char)).lower()
        channel = {UART_RX: "uart", V2_WRITE: "v2"}.get(uuid, f"other:{uuid}")
        ring_guard.check(channel, data)
        return await raw_write(char, data, response=response)

    bleak_client.write_gatt_char = guarded


def make_client(dev, record_to=None) -> Client:
    client = Client(dev, record_to=record_to)
    services = gatt_services()
    if services:
        from bleak import BleakClient
        client.bleak_client = BleakClient(dev, services=services)
    guard_writes(client.bleak_client)
    return client


async def realtime_hr_safe(client, timeout: float = 60):
    """Real-time HR that always sends the stop packet, even on timeout, error or
    Ctrl-C, so the optical sensor is never left running."""
    try:
        return await asyncio.wait_for(client.get_realtime_heart_rate(), timeout)
    finally:
        try:
            await client.send_packet(STOP_REALTIME_HR)
        except Exception:  # noqa: BLE001 - link may already be gone
            pass

HR_INTERVAL_MIN = 30  # same as PROFILE in ring_sync.py; a test keeps the two equal
HR_INTERVALS_OK = range(5, 61, 5)  # minutes; docs/PROTOCOL.md records 5 to 60 in steps of 5 (ring_guard.py checks the same)

# name: (cmd, read-subdata, write-subdata builder, parse(reply) -> dict)
PREFS = {
    "heart_rate": (0x16, [0x01], lambda on, mins=HR_INTERVAL_MIN: [0x02, 0x01 if on else 0x02, mins],
                   lambda v: {"enabled": v[2] == 0x01, "interval_min": v[3]}),
    "spo2": (0x2C, [0x01], lambda on: [0x02, 0x01 if on else 0x00],
             lambda v: {"enabled": v[2] == 0x01}),
    "stress": (0x36, [0x01], lambda on: [0x02, 0x01 if on else 0x00],
               lambda v: {"enabled": v[2] == 0x01}),
    "hrv": (0x38, [0x01], lambda on: [0x02, 0x01 if on else 0x00],
            lambda v: {"enabled": v[2] == 0x01}),
    "temperature": (0x3A, [0x03, 0x01], lambda on: [0x03, 0x02, 0x01 if on else 0x00],
                    lambda v: {"enabled": v[3] == 0x01}),
}

UART_NAMES = {0x01: "set_time", 0x02: "BUTTON", 0x03: "battery", 0x15: "hr_log", 0x16: "hr_pref",
              0x2C: "spo2_pref", 0x2F: "packet_size", 0x36: "stress_pref", 0x38: "hrv_pref",
              0x3A: "temp_pref", 0x43: "steps", 0x69: "manual_hr", 0x73: "device_notify"}


def ts() -> str:
    return datetime.now().strftime("%H:%M:%S.%f")[:-3]


KNOWN_ID_FILE = Path(__file__).with_name(".ring_id")

# ---------- the one ring this Mac may sync ----------
# A second ring of the same model can be near the Mac. The Mac's sync connects only to the ring pinned in
# ring-pin.local.json (git-ignored), found by the address in its advertisement (ring_pin.py reads and writes
# the pin file, with no Bluetooth import). Without a pin it connects to no ring. Pinning is done by hand, on
# the Mac: read_connected.py --pin. The pin step only listens to advertisements; it never connects and sends
# nothing to any ring.
PIN_FILE = ring_pin.PIN_FILE
PIN_QUESTION = ("Open Roshi Ring on the phone of the person who wears this ring, look at Ring tab > Your ring, "
                "and type the last 4 characters of the ring's name (the 4 characters after the underscore): ")
RELEASE_STEP = ("run .venv/bin/python tools/unpair_ring.py --unpair in Terminal on this Mac (without --unpair it "
                "only shows what it would do), or remove the ring in System Settings > Bluetooth")


def load_pin(path: Path | None = None) -> dict | None:
    """ring_pin.load_pin, reading PIN_FILE when `path` is None. None without a pin file; RingNotPinned for a
    pin file that cannot be used."""
    return ring_pin.load_pin(PIN_FILE if path is None else path)


def save_pin(pin: dict, path: Path | None = None) -> None:
    """ring_pin.save_pin, writing PIN_FILE when `path` is None."""
    ring_pin.save_pin(pin, PIN_FILE if path is None else path)


class RingSightings:
    """What one scan heard from rings, put together from every advertisement callback. macOS can report a
    device more than once in a scan (its advertising packet, then its scan response), each time with only
    part of the data, and bleak keeps only the last. So the ring addresses each device sent are collected
    over the whole window, with the last name heard. A device that sent two different ring addresses is
    never offered or taken. Pure: fed by bleak's detection_callback(device, advertisement_data)."""

    def __init__(self):
        self._devices, self._addresses, self._names = {}, {}, {}

    def add(self, device, adv) -> None:
        key = str(device.address).upper()
        self._devices[key] = device
        addresses = self._addresses.setdefault(key, set())
        address = ring_address(adv.manufacturer_data)
        if address is not None:
            addresses.add(address)
        name = adv.local_name or device.name
        if name:
            self._names[key] = name

    def found(self) -> list[tuple[object, str, str | None]]:
        """(device, address, last name heard) for each device that sent exactly one ring address."""
        return [(self._devices[key], next(iter(addresses)), self._names.get(key))
                for key, addresses in self._addresses.items() if len(addresses) == 1]

    def mixed(self) -> int:
        """How many devices sent two or more different ring addresses."""
        return sum(1 for addresses in self._addresses.values() if len(addresses) > 1)


async def listen_for_rings(seconds: float) -> RingSightings:
    """Listen to advertisements for `seconds`; shared by the sync and --pin. It only listens: it never
    connects and sends nothing to any ring."""
    heard = RingSightings()
    async with BleakScanner(detection_callback=heard.add):
        await asyncio.sleep(seconds)
    return heard


def name_end_matches(found: list[tuple[str | None, str | None]], typed: str) -> list[int]:
    """Indexes of the (name, address) entries whose name ends with the 4 typed characters, case ignored."""
    end = (typed or "").strip().lower()
    if len(end) != 4:
        return []
    return [i for i, (name, _address) in enumerate(found) if (name or "").strip().lower().endswith(end)]


def pick_by_name_end(found: list[tuple[str | None, str | None]], typed: str) -> int | None:
    """The index of the one entry whose name ends with the typed characters; None for no match or several."""
    matches = name_end_matches(found, typed)
    return matches[0] if len(matches) == 1 else None


async def pin_ring(seconds: float = 10, path: Path | None = None, ask=input) -> None:
    """--pin: choose the one ring this Mac may sync. Only listens to rings advertising nearby and reads
    their name and address from the advertisement; never connects, sends nothing to any ring. The pin is
    written only when the typed last 4 characters of the ring's name match exactly one listed ring."""
    nothing = "Nothing was pinned."
    if not sys.stdin.isatty():
        raise SystemExit("--pin asks you to type part of the ring's name, so run it by hand in Terminal on "
                         f"this Mac: {PIN_COMMAND}. {nothing}")
    path = PIN_FILE if path is None else Path(path)
    print(f"Listening for {seconds:.0f} s to rings near this Mac. Nothing is sent to any ring.")
    from bleak.exc import BleakError
    try:
        heard = await listen_for_rings(seconds)
    except BleakError as e:
        raise SystemExit(f"Bluetooth is not ready on this Mac ({e}). Turn Bluetooth on, allow Terminal in System "
                         f"Settings > Privacy & Security > Bluetooth, and run this again. {nothing}")
    rings = [(name, address) for _dev, address, name in heard.found()]
    if not rings:
        raise SystemExit("No ring is advertising near this Mac. A ring connected to a phone, or held by this "
                         "Mac, does not show up here. Put the ring next to this Mac and make sure no phone is "
                         f"connected to it. If this Mac holds the ring, release it first: {RELEASE_STEP}. "
                         f"Then run this again. {nothing}")
    for i, (_name, address) in enumerate(rings, 1):
        print(f"{i}) a ring whose address ends {address[-5:]}")
    typed = ask(PIN_QUESTION).strip()
    if len(typed) != 4:
        raise SystemExit(f"That was not 4 characters. {nothing} Run this again and type the 4 characters "
                         "after the underscore in the ring's name.")
    index = pick_by_name_end(rings, typed)
    if index is None:
        if len(name_end_matches(rings, typed)) > 1:
            raise SystemExit(f"More than one ring matches. {nothing} Take the other ring away from this Mac "
                             "and run this again.")
        raise SystemExit(f"No ring nearby has a name ending in those characters. {nothing} Check the 4 "
                         "characters on the wearer's phone and run this again.")
    unreadable = False
    try:
        replaced = load_pin(path) is not None
    except RingNotPinned:  # an old pin that cannot be used does not stop a new one
        replaced = False
        unreadable = True
    try:
        save_pin({"schema": 1, "address": rings[index][1], "name_end": typed, "mac_peripheral_id": None}, path)
    except OSError as e:
        raise SystemExit(f"Could not write {path.name} ({e.strerror or e}). {nothing} Check that it is a file "
                         "this Mac's user can write, and run this again.")
    if unreadable:  # said only once the new pin is written
        print(f"The old pin in {path.name} could not be read, so it was replaced.")
    print(f"This Mac now syncs only the ring whose name ends in {typed}."
          + (" This replaces the ring pinned before." if replaced else "")
          + " Nothing was sent to any ring, and the automatic sync was not started.")


def _store_mac_identifier(address: str, identifier: str) -> None:
    """Store this Mac's identifier for the pinned ring (`address`), for the held-link path. It was matched
    by its pinned address, so a new identifier replaces an old one. The pin file is read again first and
    written only if it still pins `address`: a pin changed or removed during this run is left as it is."""
    try:
        current = load_pin()
    except RingNotPinned as e:
        print(f"[{ts()}] did not store this Mac's identifier for the pinned ring: {e}")
        return
    if current is None or current["address"].upper() != address:
        print(f"[{ts()}] the ring pin changed during this run, so this Mac's identifier for the ring was not stored")
        return
    if str(current.get("mac_peripheral_id") or "").upper() == identifier:
        return
    current["mac_peripheral_id"] = identifier
    try:
        save_pin(current)
    except OSError as e:
        print(f"[{ts()}] could not store this Mac's identifier for the pinned ring ({e}); syncing anyway")


async def connected_ring(attempts: int = 4) -> BLEDevice | None:
    """Find the pinned ring, and no other: (1) advertising scan, taking only the ring whose advertised
    address is the pinned one, (2) a link macOS already holds, only to the peripheral whose identifier the
    pin stores. Without a pin it connects to no ring.
    Retries, because after sleep/charging macOS can take ~30 s to reconnect."""
    pin = load_pin()  # first: no pin, or a pin that cannot be used, stops before Bluetooth is touched
    if pin is None:
        raise RingNotPinned(NOT_PINNED)
    from Foundation import NSUUID
    from bleak.exc import BleakError
    scanner = None
    for wait in range(12):  # Bluetooth not ready yet: permission prompt pending, or Mac just woke
        try:
            scanner = BleakScanner()  # just to get bleak's CBCentralManager
            break
        except BleakError as e:
            print(f"[{ts()}] Bluetooth not ready ({e}); waiting 5 s ({wait + 1}/12)")
            await asyncio.sleep(5)
    if scanner is None:
        print(f"[{ts()}] Bluetooth unavailable: allow 'Ring Sync' in System Settings > Privacy & Security > Bluetooth")
        return None
    mgr = scanner._backend._manager.central_manager
    pinned = pin["address"].upper()
    known_id = pin.get("mac_peripheral_id")
    told_unknown_hold = False
    for n in range(1, attempts + 1):
        # 1) Scan first: once the macOS HID bond is gone the ring advertises when idle.
        heard = await listen_for_rings(8)
        seen = [(dev, address) for dev, address, _name in heard.found()]
        if any(address != pinned for _dev, address in seen):
            print(f"[{ts()}] another ring nearby was ignored")
        if heard.mixed():
            print(f"[{ts()}] a device nearby sent two different ring addresses and was ignored")
        d = pick_pinned(seen, pinned)
        if d:
            print(f"[{ts()}] found the pinned ring advertising: {d.name}")
            _store_mac_identifier(pinned, str(d.address).upper())  # the Mac's own identifier, for the fallback
            KNOWN_ID_FILE.write_text(d.address)
            return d
        # 2) Fallback: a link macOS already holds (bonded as a HID device), and only to the pinned ring,
        #    known by the identifier stored when it was last found advertising.
        held = list(mgr.retrieveConnectedPeripheralsWithServices_([CBUUID.UUIDWithString_(UART_SVC)]) or [])
        p = None
        if known_id:
            p = pick_pinned([(p, p.identifier().UUIDString()) for p in held], known_id)
            if p is None:
                known = NSUUID.alloc().initWithUUIDString_(known_id)
                connected = [p for p in mgr.retrievePeripheralsWithIdentifiers_([known]) if p.state() == 2]
                p = pick_pinned([(p, p.identifier().UUIDString()) for p in connected], known_id)
        if p is not None:
            print(f"[{ts()}] system-connected peripheral: {p.name()} {p.identifier().UUIDString()}")
            KNOWN_ID_FILE.write_text(p.identifier().UUIDString())
            return BLEDevice(p.identifier().UUIDString(), p.name(), (p, mgr.delegate()), 0)
        if held and not told_unknown_hold:  # never connected to: it may be another ring
            print(f"[{ts()}] this Mac holds a ring it cannot identify, so it is not used. To release it, {RELEASE_STEP}.")
            told_unknown_hold = True
        print(f"[{ts()}] pinned ring not found yet (attempt {n}/{attempts}); retrying ...")
    return None


class Tap:
    """Wraps Client._handle_tx so we see every UART packet ourselves too."""

    def __init__(self, client: Client):
        self.packets: list[tuple[float, bytes]] = []
        self.live = False
        self.t0 = time.monotonic()
        orig = client._handle_tx

        def wrapped(ch, data: bytearray):
            self.packets.append((time.monotonic(), bytes(data)))
            if self.live:
                name = UART_NAMES.get(data[0], "?")
                print(f"[{ts()}] +{time.monotonic() - self.t0:6.2f}s UART {name:<13} {bytes(data).hex(' ')}"
                      + ("   <-- BUTTON/GESTURE" if data[0] == 0x02 else ""))
            try:
                orig(ch, data)
            except AssertionError:
                pass

        client._handle_tx = wrapped  # must be set before connect() subscribes

    async def request(self, client: Client, cmd: int, sub: list[int], timeout=3.0) -> bytes | None:
        start = len(self.packets)
        await client.send_packet(make_packet(cmd, bytearray(sub)))
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            for _, p in self.packets[start:]:
                if p[0] == cmd or p[0] == (cmd | 0x80):
                    return p
            await asyncio.sleep(0.05)
        return None


async def read_prefs(client, tap) -> dict:
    out = {}
    for name, (cmd, rd, _wr, parse) in PREFS.items():
        r = await tap.request(client, cmd, rd)
        if r is None:
            out[name] = {"error": "no reply"}
        elif r[0] & 0x80:
            out[name] = {"error": "ring rejected (error bit)", "raw": r.hex(" ")}
        else:
            out[name] = {**parse(r), "raw": r.hex(" ")}
    return out


def prefs_problems(wanted) -> list[str]:
    """Reasons why `wanted` must not be written to the ring; empty when it is fine.
    An entry without an "enabled" key (a setting that could not be read when the
    backup was made) is not a problem: write_prefs leaves that setting alone."""
    if not isinstance(wanted, dict):
        return ["it does not hold a settings object"]
    out = []
    for name, val in wanted.items():
        if name not in PREFS:
            continue
        if not isinstance(val, dict):
            out.append(f"{name} is not a settings entry")
        elif "enabled" in val and type(val["enabled"]) is not bool:
            out.append(f'{name}: "enabled" is {val["enabled"]!r}, not true or false')
    return out


def load_backup(path) -> dict:
    """Read a settings backup for --restore. Stops with a short message, before the
    ring is contacted, when the file cannot be read or must not be written."""
    shown, unwritten = str(path), "Nothing was written to the ring."
    if not str(path):
        raise SystemExit(f"--restore: no file name given. {unwritten}")
    try:
        backup = json.loads(Path(path).read_text())
    except OSError as e:
        raise SystemExit(f"{shown}: cannot open this settings backup ({e.strerror or e}). {unwritten}")
    except (ValueError, RecursionError) as e:  # not JSON, not text, or nested too deeply to read
        raise SystemExit(f"{shown}: this is not a settings backup ({e}). {unwritten}")
    problems = prefs_problems(backup)
    if not problems and not any(name in PREFS for name in backup):
        problems = [f"it names none of the settings ({', '.join(PREFS)})"]
    if problems:
        raise SystemExit(f"{shown}: not restored: {'; '.join(problems)}. {unwritten}")
    return backup


async def write_prefs(client, tap, wanted: dict) -> list[str]:
    """Write on/off settings, and the heart-rate interval, to the ring. Returns the
    names of the settings it wrote. Everything is checked before the first packet,
    so a bad entry cannot stop a write half way."""
    problems = prefs_problems(wanted)
    if problems:
        raise ValueError("settings not written: " + "; ".join(problems))
    written = []
    for name, val in wanted.items():
        if name not in PREFS:
            print(f"  {name!r}: not a setting this tool knows ({', '.join(PREFS)}); ignored")
            continue
        if "enabled" not in val:
            print(f"  {name}: no on/off state stored; left as it is")
            continue
        cmd, _rd, wr, _p = PREFS[name]
        sub = wr(val["enabled"])
        if name == "heart_rate":
            iv = val.get("interval_min")
            if type(iv) is int and iv in HR_INTERVALS_OK:
                sub = wr(val["enabled"], iv)
            else:  # never send an interval that docs/PROTOCOL.md does not record, such as 0 or 7
                why = "no interval given" if iv is None else f"stored interval {iv!r} is not one of 5, 10, ... 60 minutes"
                print(f"  heart_rate: {why}; writing {HR_INTERVAL_MIN}")
        await tap.request(client, cmd, sub, timeout=1.5)
        written.append(name)
    return written


async def main(a) -> None:
    # The backup is checked before the ring is contacted. An empty file name is still a restore.
    backup = load_backup(a.restore) if a.restore is not None else None
    dev = await connected_ring()
    if dev is None:
        raise SystemExit("ring not connected to macOS and not advertising")
    stamp = f"{datetime.now():%Y%m%d-%H%M%S}"
    raw = HERE / f"packets-{stamp}.txt"
    client = make_client(dev, record_to=raw)
    tap = Tap(client)
    async with client:
        print(f"[{ts()}] connected to {dev.name}")

        if backup is not None:
            written = await write_prefs(client, tap, backup)
            print(f"[{ts()}] restore from {a.restore}: wrote {', '.join(written) or 'nothing'}. "
                  f"The ring's settings now: {json.dumps(await read_prefs(client, tap))}")
            return

        if a.set_time:
            await client.set_time(datetime.now().replace(tzinfo=timezone.utc))  # local wall clock
            print(f"[{ts()}] ring clock set to {datetime.now():%Y-%m-%d %H:%M:%S}")

        before = await read_prefs(client, tap)
        print(f"[{ts()}] logging settings BEFORE: {json.dumps(before)}")
        if a.enable_logging:
            backup_path = HERE / f"settings-backup-{stamp}.json"
            backup_path.write_text(json.dumps(before, indent=2))
            await write_prefs(client, tap, {n: {"enabled": True, "interval_min": HR_INTERVAL_MIN} for n in PREFS})
            after = await read_prefs(client, tap)
            print(f"[{ts()}] logging settings AFTER:  {json.dumps(after)}")
            for n in PREFS:
                ok = after[n].get("enabled") is True
                print(f"    {n:<12} {'ENABLED' if ok else 'NOT accepted'}  (was {before[n].get('enabled')})")
            print(f"[{ts()}] undo with: .venv/bin/python read_connected.py --restore {backup_path.name}")

        for label, coro in [
            ("device info", client.get_device_info()),
            ("battery", client.get_battery()),
            ("hr log today", client.get_heart_rate_log(datetime.now())),
            ("real-time hr (~30s, wear the ring)", realtime_hr_safe(client)),
        ]:
            try:
                res = await asyncio.wait_for(coro, 60)
                if hasattr(res, "heart_rates_with_times"):
                    pts = [(t.strftime("%H:%M"), hr) for hr, t in res.heart_rates_with_times() if hr]
                    res = f"{len(pts)} readings: {pts}"
                elif type(res).__name__ == "NoData":
                    res = "no data"
                print(f"[{ts()}] {label}: {res}")
            except Exception as e:
                print(f"[{ts()}] {label}: FAILED {type(e).__name__}: {e}")

        await client.send_packet(steps.GET_TODAY_STEPS_PACKET)
        await asyncio.sleep(4)

        # ---- gesture window ----
        bc = client.bleak_client
        counts: dict[str, int] = {}

        def make(uuid):
            def h(_c, data):
                counts[uuid] = counts.get(uuid, 0) + 1
                print(f"[{ts()}] +{time.monotonic() - tap.t0:6.2f}s VENDOR {uuid[:8]} {bytes(data).hex(' ')}")
            return h

        for svc in bc.services:
            for ch in svc.characteristics:
                if ch.uuid.lower() != UART_TX and ({"notify", "indicate"} & set(ch.properties)):
                    try:
                        await bc.start_notify(ch, make(ch.uuid))
                    except Exception as e:
                        print(f"[{ts()}] subscribe failed {ch.uuid}: {e}")

        listener = None
        if a.listen_input:
            from input_listener import InputListener
            prefix = dev.name.split("_")[0] if dev.name else "R0"
            listener = InputListener(a.seconds, out=print, name_prefix=prefix)
            listener.start()
        n0 = len(tap.packets)
        tap.live = True
        print(f"\n[{ts()}] >>> {a.seconds:.0f}s GESTURE WINDOW: tap, double-tap, swipe, rotate the ring now <<<")
        await asyncio.sleep(a.seconds)
        tap.live = False
        if listener:
            listener.join()
        n_btn = sum(1 for _, p in tap.packets[n0:] if p[0] == 0x02)
        print(f"[{ts()}] window over. UART packets: {len(tap.packets) - n0} (button 0x02: {n_btn}); "
              f"vendor notifications: {counts or 'none'}")
        if listener:
            print(f"[{ts()}] {listener.summary()}")

    print(steps_summary(p for _, p in tap.packets))


def steps_summary(packets) -> str:
    """One line about today's steps from the recorded 0x43 replies (decoded by parsers.py)."""
    rows = P.parse_steps(packets)
    if not rows:
        return "steps today: no data yet"
    return (f"steps today: {sum(r[1] for r in rows)} over {len(rows)} 15-min slots, "
            f"calories {sum(r[2] for r in rows)}, distance {sum(r[3] for r in rows)} m")


def run(argv: list[str] | None = None) -> None:
    """Parse the arguments and run --pin (pin_ring) or the one-shot read (main)."""
    ap = argparse.ArgumentParser()
    ap.add_argument("--seconds", type=float, default=60)
    ap.add_argument("--set-time", action="store_true")
    ap.add_argument("--enable-logging", action="store_true",
                    help=f"turn on HR({HR_INTERVAL_MIN}min)/SpO2/stress/HRV/temperature background logging")
    ap.add_argument("--listen-input", action="store_true", help="also log Mac keyboard/mouse/media/HID events")
    ap.add_argument("--restore", metavar="BACKUP_JSON", help="write back a settings backup and exit")
    ap.add_argument("--pin", action="store_true",
                    help="choose the one ring this Mac may sync, by hand, and exit (listens only, sends nothing)")
    a = ap.parse_args(argv)
    try:
        asyncio.run(pin_ring() if a.pin else main(a))
    except RingNotPinned as e:
        raise SystemExit(str(e))


if __name__ == "__main__":
    run()
