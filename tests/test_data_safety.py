"""Data safety: no deletes during sync, integrity check, CSV export, demo data."""
import csv
import sqlite3
from datetime import date, datetime

import pytest

import export_csv
import store


@pytest.fixture
def db():
    return store.connect(":memory:")


def test_sync_guard_blocks_deletes_but_allows_upserts(db):
    t = datetime(2026, 11, 14, 3, 0)
    store.upsert_series(db, "hr", [(t, 55)])
    store.add_raw(db, t, "hr:2026-11-14", [bytes(16)])
    with store.no_deletes(db):
        store.upsert_series(db, "hr", [(t, 57)])          # same-timestamp upsert is fine
        store.upsert_series(db, "hr", [(datetime(2026, 11, 14, 3, 30), 54)])
        with pytest.raises(sqlite3.DatabaseError, match="sync may not delete"):
            db.execute("DELETE FROM samples WHERE kind='hr'")
        with pytest.raises(sqlite3.DatabaseError, match="sync may not delete"):
            db.execute("DELETE FROM raw_packets")
    assert db.execute("SELECT value FROM samples WHERE ts='2026-11-14T03:00'").fetchone()[0] == 57
    db.execute("DELETE FROM samples WHERE kind='nothing'")  # guard is lifted afterwards
    assert db.execute("SELECT COUNT(*) FROM samples").fetchone()[0] == 2


def test_integrity_ok(db):
    assert store.integrity_ok(db) is True


def test_export_writes_one_csv_per_type(db, tmp_path):
    store.upsert_series(db, "hr", [(datetime(2026, 11, 14, 3), 55)])
    store.upsert_steps(db, [(datetime(2026, 11, 14, 10), 500, 27390, 300)])
    store.upsert_sleep(db, [{"start": datetime(2026, 11, 13, 23), "end": datetime(2026, 11, 14, 7),
                             "stages": [(datetime(2026, 11, 13, 23), "light", 480)]}])
    store.add_battery(db, datetime(2026, 11, 14, 8), 80, False, "sync-start")
    files = export_csv.export(db, tmp_path, today=date(2026, 11, 14))
    names = {p.name for p in files}
    assert {"hr.csv", "steps.csv", "calories.csv", "sleep_sessions.csv", "sleep_stages.csv",
            "battery.csv", "daily_scores.csv"} <= names
    rows = list(csv.DictReader((tmp_path / "hr.csv").read_text(encoding="utf-8").splitlines()))
    assert rows == [{"timestamp": "2026-11-14T03:00", "value": "55.0"}]
    daily = list(csv.DictReader((tmp_path / "daily_scores.csv").read_text(encoding="utf-8").splitlines()))
    assert daily[-1]["date"] == "2026-11-14" and daily[-1]["sleep_score"] != ""
    battery = list(csv.DictReader((tmp_path / "battery.csv").read_text(encoding="utf-8").splitlines()))
    assert battery[0]["percent"] == "80"


def test_export_daily_scores_starts_from_earliest_sleep_wake_day(db, tmp_path):
    store.upsert_sleep(db, [{"start": datetime(2026, 11, 11, 23), "end": datetime(2026, 11, 12, 7),
                             "stages": [(datetime(2026, 11, 11, 23), "light", 480)]}])
    store.upsert_series(db, "hr", [(datetime(2026, 11, 14, 3), 55)])
    export_csv.export(db, tmp_path, today=date(2026, 11, 14))
    daily = list(csv.DictReader((tmp_path / "daily_scores.csv").read_text(encoding="utf-8").splitlines()))
    assert [r["date"] for r in daily] == ["2026-11-12", "2026-11-13", "2026-11-14"]
    assert daily[0]["sleep_score"] != ""


def test_demo_data_is_synthetic_and_scored(tmp_path):
    import demo_data
    db = demo_data.build(tmp_path / "demo.db", days=10, today=date(2026, 11, 14), seed=1)
    assert db.execute("SELECT COUNT(*) FROM sleep_sessions").fetchone()[0] == 10
    assert db.execute("SELECT COUNT(*) FROM raw_packets").fetchone()[0] == 0  # nothing real
    import build_dashboard as B
    assert '"date": "2026-11-14"' in B.build(db, date(2026, 11, 14))
