"""Connection diagnostics: where exactly does the ring drop us?

Tries several connection strategies, timing each phase and logging the
disconnect callback. Read-only (only a battery query, cmd 0x03).

Usage: .venv/bin/python tools/diag.py [name]   (default: the ring pinned on this Mac; a name chooses
       a ring by the start of its name, for this run only)
"""
import asyncio
import sys
import time

import bleak
sys.path.insert(0, str(__import__("pathlib").Path(__file__).resolve().parent.parent / "reference"))
from read_connected import connected_ring, guard_writes  # noqa: E402
from ring_pin import RingNotPinned, tool_target  # noqa: E402
from bleak import BleakClient, BleakScanner

UART_SVC = "6e40fff0-b5a3-f393-e0a9-e50e24dcca9e"
UART_RX = "6e400002-b5a3-f393-e0a9-e50e24dcca9e"
UART_TX = "6e400003-b5a3-f393-e0a9-e50e24dcca9e"
DEVINFO = "0000180a-0000-1000-8000-00805f9b34fb"
BATTERY = bytearray(16); BATTERY[0] = 0x03; BATTERY[15] = 0x03

T0 = time.monotonic()


def log(msg: str) -> None:
    print(f"+{time.monotonic() - T0:7.2f}s  {msg}", flush=True)


async def attempt(dev, label: str, services=None) -> None:
    log(f"--- strategy: {label} (services filter={services})")
    gone = asyncio.Event()

    def on_disc(_c):
        log("disconnected callback fired")
        gone.set()

    kw = {"disconnected_callback": on_disc, "timeout": 20}
    if services:
        kw["services"] = services
    client = BleakClient(dev, **kw)
    guard_writes(client)  # safety rail: allow-listed packets only
    t = time.monotonic()
    try:
        await client.connect()
        log(f"connected + discovery done in {time.monotonic() - t:.2f}s")
        for s in client.services:
            log(f"  svc {s.uuid} ({len(s.characteristics)} chars)")
        if client.services.get_service(UART_SVC):
            got = asyncio.Event()

            def on_tx(_c, data):
                log(f"  TX {data.hex(' ')}")
                if len(data) >= 3 and data[0] == 0x03:
                    log(f"  battery = {data[1]}%  charging={bool(data[2])}")
                got.set()

            await client.start_notify(UART_TX, on_tx)
            log("  subscribed TX; sending battery query")
            await client.write_gatt_char(UART_RX, BATTERY, response=False)
            try:
                await asyncio.wait_for(got.wait(), 5)
            except asyncio.TimeoutError:
                log("  no reply within 5s")
    except Exception as e:
        log(f"FAILED after {time.monotonic() - t:.2f}s: {type(e).__name__}: {e}")
    finally:
        if client.is_connected:
            try:
                await client.disconnect()
                log("clean disconnect")
            except Exception as e:
                log(f"disconnect error: {type(e).__name__}: {e}")
    await asyncio.sleep(3)


async def main(name: str | None) -> None:
    log(f"bleak {bleak.__version__ if hasattr(bleak, '__version__') else '?'}")
    try:
        how, _ = tool_target(name, None)
    except RingNotPinned as e:
        raise SystemExit(str(e))
    if how == "pinned":
        log("looking for the ring pinned on this Mac")
        dev = await connected_ring()
    else:
        log(f"scanning for {name}")
        dev = await BleakScanner.find_device_by_filter(lambda d, _a: (d.name or "").startswith(name), timeout=15)
    if not dev:
        log("not found (asleep, or held by phone)")
        return
    log(f"found {dev.address}")
    await attempt(dev, "UART only", [UART_SVC])
    await attempt(dev, "UART + device info", [UART_SVC, DEVINFO])
    await attempt(dev, "full discovery (what colmi_r02_client does)")


if __name__ == "__main__":
    asyncio.run(main(sys.argv[1] if len(sys.argv) > 1 else None))
