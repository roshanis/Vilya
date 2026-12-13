"""Pull all history from the ring into ring.db.

Fetches (last 7 days where the ring keeps them): steps, HR log, HRV, stress
(today), SpO2, sleep stages, skin temperature. Raw packets are kept in
raw_packets so parsers can be fixed and re-run later (`--reparse`).

The ring clock is set to local wall time, so all ring timestamps are local.

Run from Terminal.app (Bluetooth): .venv/bin/python mac/ring_sync.py
"""
import argparse
import asyncio
import calendar
import contextlib
import struct
from datetime import datetime, timezone
from pathlib import Path

import json

import ingest
import parsers as P
import store
from ring_client import make_packet
from read_connected import HR_INTERVALS_OK, PREFS, Tap, connected_ring, make_client, read_prefs, ts, write_prefs

# Logging profile (2026-11-14). HR every 30 min still gives ~12 overnight readings for
# resting HR. An earlier profile with HR every 10 min coincided with a fast battery
# drain, but the cause of that drain is not established. SpO2 is on even though the
# ring can't limit it to nights and it is the costliest optical measurement.
# Edit here and rerun ./scripts/ring_sync.sh. "enabled" is True or False. "interval_min" is one of
# 5, 10, ... 60 (docs/PROTOCOL.md). A profile that breaks these rules is not written: the
# sync says so, leaves the ring's settings as they are and still reads the history.
PROFILE = {
    "heart_rate": {"enabled": True, "interval_min": 30},
    "spo2": {"enabled": True},  # costs battery; the ring can't limit SpO2 to nights
    "stress": {"enabled": True},
    "hrv": {"enabled": True},
    "temperature": {"enabled": True},
}
LOW_BATTERY = 20


def profile_problems(profile) -> list[str]:
    """Reasons why a profile must not be written to the ring; empty when it is fine."""
    if not isinstance(profile, dict):
        return ["it is not a dictionary"]
    out = []
    for name, want in profile.items():
        if name not in PREFS:
            out.append(f"{name!r} is not one of {', '.join(PREFS)}")
        elif not isinstance(want, dict) or type(want.get("enabled")) is not bool:
            out.append(f'{name}: "enabled" must be True or False')
        elif name == "heart_rate" and "interval_min" in want and not (
                type(want["interval_min"]) is int and want["interval_min"] in HR_INTERVALS_OK):
            out.append(f'heart_rate: "interval_min" is {want["interval_min"]!r}, not one of 5, 10, ... 60')
        elif name != "heart_rate" and "interval_min" in want:
            out.append(f'{name}: "interval_min" is only for heart_rate')
    return out


def profile_drift(current: dict, profile: dict) -> list[str]:
    """Settings whose on/off state differs from the profile, and heart rate when its interval
    differs while it is on."""
    out = []
    for k, want in profile.items():
        have = current.get(k, {})
        if have.get("enabled") != want["enabled"] or (
                k == "heart_rate" and want["enabled"] and "interval_min" in want
                and have.get("interval_min") != want["interval_min"]):
            out.append(k)
    return out

HERE = Path(__file__).resolve().parent.parent
DB = HERE / "ring.db"
V2_WRITE = "de5bf72a-d711-4e47-af26-65e3012a5dc7"
V2_NOTIFY = "de5bf729-d711-4e47-af26-65e3012a5dc7"
DAYS = 7
BIG = {  # label: (type, request payload after type)
    "spo2": bytes([0xBC, 0x2A, 0x01, 0x00, 0xFF, 0x00, 0xFF]),
    "sleep": bytes([0xBC, 0x27, 0x01, 0x00, 0xFF, 0x00, 0xFF]),
    "temp": bytes([0xBC, 0x25, 0x01, 0x00, 0x3E, 0x81, 0x02]),
}


async def uart(client, tap, cmd, sub, settle=1.5, max_wait=6.0):
    """Send a UART request, collect replies with first byte == cmd until quiet."""
    cursor = len(tap.packets)
    got: list[bytes] = []
    await client.send_packet(make_packet(cmd, bytearray(sub)))
    loop = asyncio.get_running_loop()
    t_end = loop.time() + max_wait
    quiet_since = loop.time()
    wanted = (cmd, cmd | 0x80)
    while loop.time() < t_end:
        if len(tap.packets) > cursor:
            added = False
            for _, p in tap.packets[cursor:]:
                if p and p[0] in wanted:
                    got.append(p)
                    added = True
            cursor = len(tap.packets)
            if added:
                quiet_since = loop.time()
        if got and loop.time() - quiet_since > settle:
            break
        await asyncio.sleep(0.1)
    if len(tap.packets) > cursor:
        for _, p in tap.packets[cursor:]:
            if p and p[0] in wanted:
                got.append(p)
    return got


def _safe(counts, errors, label, fn):
    """Parse+store one batch; a corrupt packet must not abort the whole sync."""
    try:
        for k, v in fn().items():
            counts[k] = counts.get(k, 0) + v
    except Exception as e:  # noqa: BLE001 - raw packets are kept for --reparse
        errors.append(f"{label}: {type(e).__name__}: {e}")


def _keep(db, counts, errors, label, packets):
    """Store raw first (source of truth), then parse. Dated by arrival time."""
    at = datetime.now()
    store.add_raw(db, at, label, packets)
    _safe(counts, errors, label, lambda: ingest.ingest(db, label, packets, at))


async def _battery(client, db, source):
    bat = await client.get_battery()
    store.add_battery(db, datetime.now(), bat.battery_level, bat.charging, source)
    return bat


async def keep_profile(client, tap, started: datetime) -> None:
    """Re-assert the logging profile every sync (a dead battery can reset it).
    A profile that must not be written is reported and the ring's settings are left
    as they are. The sync goes on, so a mistake in PROFILE costs no history."""
    problems = profile_problems(PROFILE)
    if problems:
        print(f"[{ts()}] PROFILE in ring_sync.py was not used: {'; '.join(problems)}. "
              "The ring's logging settings were left as they are.")
        return
    before = await read_prefs(client, tap)
    drift = profile_drift(before, PROFILE)
    if not drift:
        print(f"[{ts()}] logging profile OK")
        return
    backup = HERE / f"settings-backup-{started:%Y%m%d-%H%M%S}.json"
    backup.write_text(json.dumps(before, indent=2))
    await write_prefs(client, tap, PROFILE)
    bad = profile_drift(await read_prefs(client, tap), PROFILE)  # on/off state and the heart-rate interval
    print(f"[{ts()}] logging profile re-applied ({', '.join(drift)}); backup {backup.name}"
          + (f"; NOT accepted: {bad}" if bad else "; verified"))


async def sync(db, started: datetime) -> dict:
    counts, errors = {}, []
    dev = await connected_ring()
    if dev is None:
        raise RuntimeError("ring not found: is it charged and near the Mac?")
    client = make_client(dev)
    tap = Tap(client)
    async with client:
        print(f"[{ts()}] connected to {dev.name}")
        bat = await _battery(client, db, "sync-start")
        print(f"[{ts()}] battery {bat.battery_level}%"
              + (" (charging)" if bat.charging else ""))
        if bat.battery_level < LOW_BATTERY and not bat.charging:
            print(f"\n  BATTERY LOW ({bat.battery_level}%): put the ring on its charger now.\n")

        await keep_profile(client, tap, started)

        for n in range(DAYS):
            # Each day is computed at request time, so crossing midnight mid-sync is safe.
            day = ingest.day_for(n, datetime.now())
            _keep(db, counts, errors, f"steps:{n}", await uart(client, tap, 0x43, [n, 0x0F, 0x00, 0x5F, 0x01]))
            day = ingest.day_for(n, datetime.now())
            _keep(db, counts, errors, f"hr:{day.date()}",
                  await uart(client, tap, 0x15, list(struct.pack("<L", calendar.timegm(day.timetuple())))))
            day = ingest.day_for(n, datetime.now())
            _keep(db, counts, errors, f"hrv:{day.date()}", await uart(client, tap, 0x39, list(struct.pack("<L", n))))

        day = ingest.day_for(0, datetime.now())
        _keep(db, counts, errors, f"stress:{day.date()}", await uart(client, tap, 0x37, []))

        # Big-data V2 channel
        chunks: list[bytes] = []
        bc = client.bleak_client
        await bc.start_notify(V2_NOTIFY, lambda _c, d: chunks.append(bytes(d)))
        props = bc.services.get_characteristic(V2_WRITE).properties
        loop = asyncio.get_running_loop()
        for name, req in BIG.items():
            chunks.clear()
            await bc.write_gatt_char(V2_WRITE, req, response="write" in props)
            last_count = 0
            quiet_since = loop.time()
            for _ in range(60):  # up to 6 s
                await asyncio.sleep(0.1)
                if len(chunks) != last_count:
                    last_count = len(chunks)
                    quiet_since = loop.time()
                frames = P.reassemble_bigdata(chunks)
                if frames:
                    if name == "temp":
                        # R09 sends one V2 frame per day (days_ago 2, 1, 0): wait for today's frame or quiet gap.
                        if any(len(f) > P.FRAME_HEADER_LEN and f[P.FRAME_HEADER_LEN] == 0 for f in frames):
                            await asyncio.sleep(0.3)
                            break
                        if loop.time() - quiet_since >= 1.5:
                            break
                    else:
                        await asyncio.sleep(0.5)
                        break
            _keep(db, counts, errors, f"big:{name}", P.reassemble_bigdata(chunks) or list(chunks))
        # Set the ring's clock ONLY after pulling history so stepping the clock backward
        # (traveling west or DST fall-back) never discards today's unsynced activity data.
        # Local wall clock, written as if UTC so the library doesn't convert it.
        await client.set_time(datetime.now().replace(tzinfo=timezone.utc))
        print(f"[{ts()}] clock set to local time")
        bat_end = await _battery(client, db, "sync-end")
    store.record_run(db, started, "ok", bat_end.battery_level, {**counts, "errors": errors})
    if errors:
        print(f"[{ts()}] parse errors (raw packets kept in ring.db; fix parser then --reparse): {errors}")
    return counts


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default=str(DB))
    ap.add_argument("--reparse", action="store_true", help="rebuild derived data from raw_packets (no Bluetooth)")
    ap.add_argument("--backfill-battery", action="store_true", help="add the 7 pre-battery_log readings (no Bluetooth)")
    a = ap.parse_args()
    with contextlib.closing(store.connect(a.db)) as db:
        if a.backfill_battery:
            print(f"backfilled {store.backfill_battery_from_logs(db)} battery readings from logs")
        if a.reparse:
            print(f"reparsed: {ingest.reparse(db)}")
        if a.reparse or a.backfill_battery:
            return
        started = datetime.now()
        try:
            with store.no_deletes(db):  # the sync can only add or update, never delete
                counts = asyncio.run(sync(db, started))
        except Exception as e:  # record failures too, then exit non-zero for auto_sync.sh
            store.record_run(db, started, "failed", None, {"error": f"{type(e).__name__}: {e}"})
            print(f"[{ts()}] SYNC FAILED: {type(e).__name__}: {e}")
            raise SystemExit(1)
        print(f"[{ts()}] stored: {counts}")


if __name__ == "__main__":
    main()
