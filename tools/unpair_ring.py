"""Remove macOS's Bluetooth bond with the Colmi ring (the "mouse" link that keeps
the ring connected, and probably drains its battery). Run it yourself from
Terminal.app; it changes your Mac's Bluetooth pairings:

    .venv/bin/python tools/unpair_ring.py            # dry run: shows what it would do
    .venv/bin/python tools/unpair_ring.py --unpair   # actually remove the ring's bond

Only a peripheral that (a) is named R0x_/R1x_ AND (b) offers the Colmi UART
service is touched. Keyboards, mice, headphones and watches can't match both.
Method: CoreBluetooth's pairing agent (private, undocumented API). Every call
is checked with respondsToSelector_ first; if it's absent nothing happens and
the fallback is printed (Homebrew's blueutil, which you install yourself).
"""
import argparse
import asyncio
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "mac"))
from bleak import BleakScanner  # noqa: E402
from CoreBluetooth import CBUUID  # noqa: E402

UART = "6E40FFF0-B5A3-F393-E0A9-E50E24DCCA9E"
BLUEUTIL_FALLBACK = (
    "  brew install blueutil\n"
    "  blueutil --paired --format json   # find the ring by NAME\n"
    "  blueutil --unpair <the ring's address>"
)


def hid_entries() -> int:
    out = subprocess.run(["/usr/sbin/ioreg", "-r", "-c", "IOHIDDevice", "-l"], capture_output=True, text=True).stdout
    return sum(1 for line in out.splitlines() if '"Product" = "R0' in line or '"Product" = "R1' in line)


async def main(do_unpair: bool) -> None:
    scanner = BleakScanner()
    mgr = scanner._backend._manager.central_manager
    await asyncio.sleep(1)
    connected = mgr.retrieveConnectedPeripheralsWithServices_([CBUUID.UUIDWithString_(UART)]) or []
    peers = [p for p in connected if (p.name() or "").startswith(("R0", "R1"))]
    print(f"HID entries for the ring before: {hid_entries()}")
    if not peers:
        print("No system-held ring found (already unpaired, out of range, or asleep). Nothing to do.")
        return
    if len(peers) > 1:
        print(f"{len(peers)} rings match; refusing to guess. Names: {[p.name() for p in peers]}")
        return
    ring = peers[0]
    print(f"Target: {ring.name()} (CoreBluetooth id {ring.identifier().UUIDString()})")
    if not mgr.respondsToSelector_("sharedPairingAgent"):
        print("This macOS has no pairing agent API. Fallback (you run these):\n" + BLUEUTIL_FALLBACK)
        return
    agent = mgr.sharedPairingAgent()
    paired = agent.isPeerPaired_(ring) if agent and agent.respondsToSelector_("isPeerPaired:") else "unknown"
    print(f"Paired according to CoreBluetooth: {paired}")
    if not do_unpair:
        print("Dry run. Re-run with --unpair to remove this ring's bond.")
        return
    if not agent or not agent.respondsToSelector_("unpairPeer:"):
        print("unpairPeer: not available on this macOS. Fallback (you run these):\n" + BLUEUTIL_FALLBACK)
        return
    try:
        agent.unpairPeer_(ring)
    except Exception as e:  # noqa: BLE001
        print(f"unpairPeer failed: {type(e).__name__}: {e}")
        return
    await asyncio.sleep(10)
    still = agent.isPeerPaired_(ring) if agent.respondsToSelector_("isPeerPaired:") else "unknown"
    print(f"After unpair: paired={still}, HID entries={hid_entries()}")
    print("If HID entries are still > 0, use the blueutil fallback; then run ./vilya sync to test a filtered sync.")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--unpair", action="store_true")
    asyncio.run(main(ap.parse_args().unpair))
