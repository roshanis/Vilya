"""List all BLE advertisers for N seconds; flag likely Colmi rings.

Usage: .venv/bin/python tools/scan.py [seconds]
On macOS the "address" is a per-Mac CoreBluetooth UUID, not a MAC.
"""
import asyncio
import sys

from bleak import BleakScanner

COLMI_UART = "6e40fff0-b5a3-f393-e0a9-e50e24dcca9e"
RING_HINTS = ("R0", "R1", "COLMI", "QRING", "RING")


async def main(seconds: float) -> None:
    found = await BleakScanner.discover(timeout=seconds, return_adv=True)
    rows = sorted(found.values(), key=lambda da: -da[1].rssi)
    print(f"{len(rows)} BLE devices seen in {seconds:.0f}s")
    for dev, adv in rows:
        name = adv.local_name or dev.name or ""
        uuids = [u.lower() for u in adv.service_uuids]
        flag = ""
        if COLMI_UART in uuids or any(h in name.upper() for h in RING_HINTS):
            flag = "  <-- likely ring"
        print(f"{adv.rssi:>4} dBm  {dev.address}  {name!r}  svc={uuids} mfr={ {k: v.hex() for k, v in adv.manufacturer_data.items()} }{flag}")


if __name__ == "__main__":
    asyncio.run(main(float(sys.argv[1]) if len(sys.argv) > 1 else 15))
