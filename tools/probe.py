"""Read-only Colmi ring probe.

1. Connects to the ring pinned on this Mac (ring-pin.local.json, the same ring the sync uses).
   --name or --address choose another ring for this run only.
2. Dumps every GATT service/characteristic and reads readable ones
   (device info: hardware + firmware).
3. Subscribes to EVERY notify/indicate characteristic, incl. the Colmi UART
   (6E40FFF0) and any vendor services.
4. Sends one read-only request: today's steps (cmd 0x43).
5. Logs every raw notification with a timestamp for --seconds (default 60).
   Anything arriving after the steps reply settles is "unsolicited": those
   packets are the hook for gestures / touch / camera-shutter events.

Writes nothing to the ring except the steps query. No settings, no firmware.

Possible side effect on macOS: reading a protected characteristic can make
macOS pair with a device. Once paired, macOS treats the ring as an input device
("mouse") and holds the Bluetooth link whenever the ring is in range. That
pairing was seen during development; whether this probe caused it is not
established. So by default the probe lists the ring's HID service (0x1812) but
neither reads nor subscribes to it. --all also reads it, with that risk.

Usage:
  .venv/bin/python tools/probe.py                       # the pinned ring
  .venv/bin/python tools/probe.py --all                 # also read the HID service (may pair, see above)
  .venv/bin/python tools/probe.py --name R09_XXXX       # a ring chosen by name, this run only
  .venv/bin/python tools/probe.py --address <CoreBluetooth UUID>
"""
import argparse
import asyncio
import time
from datetime import datetime
from pathlib import Path

import sys
sys.path.insert(0, str(__import__("pathlib").Path(__file__).resolve().parent.parent / "reference"))
from read_connected import connected_ring, guard_writes  # noqa: E402
from ring_pin import RingNotPinned, tool_target  # noqa: E402
from bleak import BleakClient, BleakScanner

UART_RX = "6e400002-b5a3-f393-e0a9-e50e24dcca9e"  # write
STEPS_TODAY = bytearray(b"\x43\x00\x0f\x00\x5f\x01" + b"\x00" * 9)
STEPS_TODAY.append(sum(STEPS_TODAY) & 0xFF)

CMD_NAMES = {
    0x03: "battery", 0x15: "hr_log", 0x16: "hr_settings", 0x1E: "realtime_hr",
    0x43: "steps", 0x48: "sport_realtime", 0x69: "realtime_reading",
    0x73: "notify/push", 0x02: "camera?", 0x01: "set_time",
}


HID_SERVICE = "00001812-0000-1000-8000-00805f9b34fb"  # Bluetooth "Human Interface Device"


def is_hid_service(uuid: str) -> bool:
    u = str(uuid).lower()
    return u == HID_SERVICE or u in ("1812", "0x1812")


def ts() -> str:
    return datetime.now().strftime("%H:%M:%S.%f")[:-3]


async def find_address(name: str | None, address: str | None):
    """The pinned ring by default; a typed --address or --name for this run only."""
    try:
        how, value = tool_target(name, address)
    except RingNotPinned as e:
        raise SystemExit(str(e))
    if how == "address":
        return value
    if how == "pinned":
        dev = await connected_ring()
        if dev is None:
            raise SystemExit("the pinned ring was not found: is it charged, near the Mac and not connected to a phone?")
        return dev
    print(f"[{ts()}] scanning for name starting with {name!r} ...")
    devices = await BleakScanner.discover(timeout=10)
    for d in devices:
        if d.name and d.name.startswith(name):
            print(f"[{ts()}] found {d.name} at {d.address}")
            return d.address
    raise SystemExit(f"no device named {name!r} found")


async def main(args: argparse.Namespace) -> None:
    addr = await find_address(args.name, args.address)
    log_path = Path(__file__).with_name(f"probe-{datetime.now():%Y%m%d-%H%M%S}.log")
    with log_path.open("w") as log:
        def out(line: str) -> None:
            print(line)
            log.write(line + "\n")
            log.flush()

        async with BleakClient(addr) as client:
            guard_writes(client)  # safety rail: allow-listed packets only
            out(f"[{ts()}] connected to {getattr(addr, 'name', None) or addr}")
            notify_chars = []
            for svc in client.services:
                out(f"SERVICE {svc.uuid}  {svc.description}")
                if is_hid_service(svc.uuid) and not args.all:
                    out("  (HID service: not read and not subscribed to, as reading it may make macOS pair "
                        "with the ring as a mouse; --all reads it)")
                    continue
                for ch in svc.characteristics:
                    props = ",".join(ch.properties)
                    value = ""
                    if "read" in ch.properties:
                        try:
                            raw = await client.read_gatt_char(ch)
                            value = f"  = {raw!r}"
                        except Exception as e:  # some reads are auth-gated
                            value = f"  (read failed: {e})"
                    out(f"  CHAR {ch.uuid}  [{props}]  {ch.description}{value}")
                    if "notify" in ch.properties or "indicate" in ch.properties:
                        notify_chars.append(ch)

            counts: dict[str, int] = {}
            t0 = time.monotonic()
            quiet_after = [None]  # monotonic time when we stop expecting replies

            def make_handler(uuid: str):
                def handler(_ch, data: bytearray) -> None:
                    counts[uuid] = counts.get(uuid, 0) + 1
                    cmd = data[0] if data else None
                    label = CMD_NAMES.get(cmd, "?") if uuid.startswith("6e400003") else ""
                    tag = "UNSOLICITED " if quiet_after[0] and time.monotonic() > quiet_after[0] else ""
                    out(f"[{ts()}] +{time.monotonic() - t0:6.2f}s {tag}{uuid[:8]} cmd=0x{cmd:02x} {label:<16} {data.hex(' ')}"
                        if cmd is not None else f"[{ts()}] {uuid[:8]} <empty>")
                return handler

            for ch in notify_chars:
                try:
                    await client.start_notify(ch, make_handler(ch.uuid))
                    out(f"[{ts()}] subscribed {ch.uuid}")
                except Exception as e:
                    out(f"[{ts()}] subscribe FAILED {ch.uuid}: {e}")

            out(f"[{ts()}] sending today's-steps query {STEPS_TODAY.hex(' ')}")
            await client.write_gatt_char(UART_RX, STEPS_TODAY, response=False)
            await asyncio.sleep(5)
            quiet_after[0] = time.monotonic()
            out(f"[{ts()}] steps reply window over; listening {args.seconds}s for unsolicited packets "
                "(tap / swipe / rotate the ring now if you want to test gestures)")
            await asyncio.sleep(args.seconds)
            out(f"[{ts()}] done. notifications per characteristic: {counts or 'none'}")
    print(f"log written to {log_path}")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--name", help="choose a ring by the start of its name, this run only (default: the pinned ring)")
    p.add_argument("--address")
    p.add_argument("--seconds", type=float, default=60)
    p.add_argument("--all", action="store_true",
                   help="also read and subscribe to the HID service (may make macOS pair with the ring as a mouse)")
    asyncio.run(main(p.parse_args()))
