"""Regression tests for PR 901 bug fixes and query/write efficiency.

All data here is synthetic.
"""
import asyncio
import functools
import shutil
import subprocess
from datetime import date, datetime, timedelta
from pathlib import Path

import pytest

import build_dashboard
import export_csv
import note_facts
import ring_sync
import store

REPO = Path(__file__).resolve().parent.parent


def _seed_days(db, end_day: date, count: int) -> None:
    start_day = end_day - timedelta(days=count - 1)
    for offset in range(count):
        day = start_day + timedelta(days=offset)
        dt0 = datetime(day.year, day.month, day.day, 0, 0)
        s_start = dt0 - timedelta(minutes=50)
        s_end = dt0 + timedelta(hours=6, minutes=40)
        store.upsert_sleep(db, [{
            "start": s_start,
            "end": s_end,
            "stages": [(s_start, "light", 240), (s_start + timedelta(minutes=240), "deep", 120),
                       (s_start + timedelta(minutes=360), "rem", 90)],
        }])
        store.upsert_series(db, "hr", [(dt0 + timedelta(hours=h), 54 + (offset % 5) + h) for h in range(6)])
        store.upsert_series(db, "temp", [(dt0 + timedelta(hours=h), 36.1 + (offset % 3) * 0.1) for h in range(1, 5)])
        store.upsert_series(db, "steps", [(dt0 + timedelta(hours=9), 4000 + offset * 100)])


def test_upsert_series_batch_and_duplicate_timestamps_keep_past_samples():
    db = store.connect(":memory:")
    t0 = datetime(2026, 1, 10, 8, 0)
    t1 = datetime(2026, 1, 10, 8, 5)
    # Unique-timestamp batch path
    store.upsert_series(db, "hr", [(t0, 60), (t1, 62)])
    store.upsert_series(db, "hr", [(t0, 64), (t1, 62)])
    assert db.execute("SELECT ts, value FROM samples WHERE kind='hr' ORDER BY ts").fetchall() == [
        ("2026-01-10T08:00", 64.0), ("2026-01-10T08:05", 62.0),
    ]
    assert db.execute("SELECT ts, value, why FROM past_samples ORDER BY ts, value").fetchall() == [
        ("2026-01-10T08:00", 60.0, "replaced"),
    ]
    # Duplicate timestamp within the same batch must still preserve every intermediate real value
    store.upsert_series(db, "hr", [(t0, 68), (t0, 72)])
    assert db.execute("SELECT value FROM samples WHERE kind='hr' AND ts='2026-01-10T08:00'").fetchone()[0] == 72.0
    assert db.execute("SELECT value FROM past_samples WHERE kind='hr' AND ts='2026-01-10T08:00' ORDER BY value").fetchall() == [
        (60.0,), (64.0,), (68.0,),
    ]
    db.close()


def test_upsert_sleep_skips_delete_and_reinsert_for_identical_night():
    db = store.connect(":memory:")
    s0 = datetime(2026, 1, 9, 23, 15)
    s1 = datetime(2026, 1, 10, 6, 45)
    night = {"start": s0, "end": s1, "stages": [(s0, "light", 300), (s0 + timedelta(minutes=300), "deep", 150)]}
    store.upsert_sleep(db, [night])

    writes = []
    db.set_trace_callback(lambda sql: writes.append(sql) if sql.lstrip().upper().startswith(("DELETE", "INSERT")) else None)
    store.upsert_sleep(db, [night])
    db.set_trace_callback(None)

    assert writes == []
    assert store.sleep_for_day(db, date(2026, 1, 10))["start"] == s0
    assert db.execute("SELECT COUNT(*) FROM past_sleep").fetchone()[0] == 0
    db.close()


def test_note_facts_with_shared_metrics_matches_direct_db_and_cuts_queries():
    db = store.connect(":memory:")
    today = date(2026, 2, 15)
    _seed_days(db, today, 32)

    direct = note_facts.compute(db, today)
    metrics_for = functools.cache(lambda d: store.day_metrics(db, d))
    shared = note_facts.compute(db, today, metrics_for=metrics_for)
    assert shared == direct

    # Standalone compute breaks once 14 valid prior nights have both HR and temp
    hr_queries = []
    db.set_trace_callback(lambda sql: hr_queries.append(sql) if "FROM samples WHERE kind='hr'" in sql else None)
    note_facts.compute(db, today)
    db.set_trace_callback(None)
    # 1 for tonight + 14 prior nights (not all 28)
    assert len(hr_queries) == 15
    db.close()


def test_build_dashboard_and_export_csv_query_counts_stay_low(tmp_path):
    db = store.connect(":memory:")
    today = date(2026, 2, 20)
    _seed_days(db, today, 40)

    dash_sql = []
    db.set_trace_callback(dash_sql.append)
    data = build_dashboard.build_data(db, today, days=14, link_csv=False, now=datetime(2026, 2, 20, 9, 0))
    db.set_trace_callback(None)
    assert len(data["days"]) == 14
    assert len(dash_sql) < 700

    csv_sql = []
    db.set_trace_callback(csv_sql.append)
    files = export_csv.export(db, tmp_path / "out", today=today)
    db.set_trace_callback(None)
    assert any(p.name == "daily_scores.csv" for p in files)
    # Cached day_metrics: 40 days + 35-day lookback = ~75 days * ~9 queries << 40 * 35 * 9
    assert len(csv_sql) < 900
    db.close()


def test_uart_incremental_cursor_collects_only_matching_packets():
    class FakeClient:
        def __init__(self, tap):
            self.tap = tap

        async def send_packet(self, _pkt):
            self.tap.packets.append((0.0, bytes([0x99, 0x01])))
            self.tap.packets.append((0.1, bytes([0x43, 0x01, 0x02])))
            self.tap.packets.append((0.2, bytes([0x43 | 0x80, 0xFF])))

    class FakeTap:
        def __init__(self):
            self.packets = [(0.0, bytes([0x43, 0xAA]))]  # older packet before this request

    tap = FakeTap()
    client = FakeClient(tap)
    got = asyncio.run(ring_sync.uart(client, tap, 0x43, [0x00], settle=0.05, max_wait=0.5))
    assert got == [bytes([0x43, 0x01, 0x02]), bytes([0x43 | 0x80, 0xFF])]


def test_auto_sync_sets_busy_timeout_and_filters_null_battery():
    text = (REPO / "scripts" / "auto_sync.sh").read_text(encoding="utf-8")
    assert text.count("PRAGMA busy_timeout=5000;") == 2
    assert "WHERE percent IS NOT NULL" in text
    if shutil.which("zsh"):
        res = subprocess.run([shutil.which("zsh"), "-n", str(REPO / "scripts" / "auto_sync.sh")], capture_output=True, text=True)
        assert res.returncode == 0, res.stderr
