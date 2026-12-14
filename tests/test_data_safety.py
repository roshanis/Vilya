"""Data safety: no deletes during sync, integrity check, CSV export, demo data."""
import sqlite3
from datetime import date, datetime

import pytest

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


def test_demo_data_is_synthetic_and_scored(tmp_path):
    import demo_data
    db = demo_data.build(tmp_path / "demo.db", days=10, today=date(2026, 11, 14), seed=1)
    assert db.execute("SELECT COUNT(*) FROM sleep_sessions").fetchone()[0] == 10
    assert db.execute("SELECT COUNT(*) FROM raw_packets").fetchone()[0] == 0  # nothing real
    import build_dashboard as B
    assert B.build_data(db, date(2026, 11, 14))["days"][-1]["date"] == "2026-11-14"
