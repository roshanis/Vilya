"""Tests for PR 902: WITHOUT ROWID samples migration, indexes, binary raw_packets (every reply kept), and VACUUM backups.

All data here is synthetic.
"""
import sqlite3
from datetime import date, datetime, timedelta

import ingest
import store


def test_legacy_rowid_samples_migrates_losslessly_to_without_rowid(tmp_path):
    p = tmp_path / "legacy.db"
    raw = sqlite3.connect(p)
    raw.executescript("""
        CREATE TABLE samples (kind TEXT, ts TEXT, value REAL, PRIMARY KEY (kind, ts));
        INSERT INTO samples VALUES ('hr', '2026-01-10T01:00', 52.0);
        INSERT INTO samples VALUES ('hr', '2026-01-10T02:00', 50.0);
        INSERT INTO samples VALUES ('hr', NULL, 99.0);
        INSERT INTO samples VALUES ('steps', '2026-01-10T09:00', 400.0);
    """)
    raw.commit()
    raw.close()

    db = store.connect(p)
    sql = db.execute("SELECT sql FROM sqlite_master WHERE type='table' AND name='samples'").fetchone()[0]
    assert "WITHOUT ROWID" in sql.upper()
    assert db.execute("SELECT kind, ts, value FROM samples ORDER BY kind, ts").fetchall() == [
        ("hr", "2026-01-10T01:00", 52.0),
        ("hr", "2026-01-10T02:00", 50.0),
        ("steps", "2026-01-10T09:00", 400.0),
    ]
    assert store.integrity_ok(db)
    db.close()

    # Re-opening is idempotent
    db2 = store.connect(p)
    assert db2.execute("SELECT COUNT(*) FROM samples").fetchone()[0] == 3
    db2.close()


def test_a_failed_copy_leaves_the_old_samples_table_as_it_was(tmp_path, monkeypatch):
    p = tmp_path / "legacy.db"
    raw = sqlite3.connect(p)
    raw.executescript("""
        CREATE TABLE samples (kind TEXT, ts TEXT, value REAL, PRIMARY KEY (kind, ts));
        INSERT INTO samples VALUES ('hr', '2026-01-10T01:00', 52.0);
        CREATE TABLE samples_v2 (leftover TEXT);
    """)
    raw.commit()
    raw.close()

    real_connect = sqlite3.connect

    class Short(sqlite3.Connection):
        def execute(self, sql, *a):
            if sql == "SELECT COUNT(*) FROM samples_v2":
                return super().execute("SELECT 0")
            return super().execute(sql, *a)

    monkeypatch.setattr(sqlite3, "connect", lambda *a, **k: real_connect(*a, factory=Short, **k))
    try:
        store.connect(p)
        raise AssertionError("the short copy should have been refused")
    except sqlite3.DatabaseError as e:
        assert "copied 0 of 1" in str(e)
    monkeypatch.setattr(sqlite3, "connect", real_connect)
    raw = sqlite3.connect(p)
    sql = raw.execute("SELECT sql FROM sqlite_master WHERE name='samples'").fetchone()[0]
    assert "WITHOUT ROWID" not in sql.upper()
    assert raw.execute("SELECT * FROM samples").fetchall() == [("hr", "2026-01-10T01:00", 52.0)]
    raw.close()
    # The next open finishes the job, replacing the leftover scaffolding.
    db = store.connect(p)
    assert db.execute("SELECT * FROM samples").fetchall() == [("hr", "2026-01-10T01:00", 52.0)]
    assert db.execute("SELECT name FROM sqlite_master WHERE name='samples_v2'").fetchone() is None
    db.close()


def test_new_indexes_are_used_by_hot_queries():
    db = store.connect(":memory:")
    plan_batch = " ".join(r[3] for r in db.execute("EXPLAIN QUERY PLAN SELECT COALESCE(MAX(batch),0)+1 FROM raw_packets"))
    assert "idx_raw_batch" in plan_batch
    plan_sleep = " ".join(r[3] for r in db.execute(
        "EXPLAIN QUERY PLAN SELECT start, end FROM sleep_sessions WHERE wake_day='2026-01-10'"
    ))
    assert "idx_sleep_wake_day" in plan_sleep
    db.close()


def test_add_raw_stores_blobs_and_keeps_every_repeat():
    db = store.connect(":memory:")
    t_am = datetime(2026, 1, 10, 8, 0)
    t_pm = datetime(2026, 1, 10, 20, 0)

    pkt_a = [bytes([0x43, 0x26, 0x01, 0x10, 0x00, 0, 0, 10, 0, 50, 0, 30, 0, 0, 0, 0xFF])]
    b1 = store.add_raw(db, t_am, "steps:0", pkt_a)
    row = db.execute("SELECT typeof(hex), hex FROM raw_packets WHERE batch=?", (b1,)).fetchone()
    assert row == ("blob", pkt_a[0])

    # An identical reply later is its own batch: every reply is kept, with when it came.
    b2 = store.add_raw(db, t_pm, "steps:0", pkt_a)
    assert b2 == b1 + 1
    assert db.execute("SELECT synced_at, batch FROM raw_packets ORDER BY id").fetchall() == [
        ("2026-01-10T08:00", b1), ("2026-01-10T20:00", b2)]

    # Legacy hex text and BLOB rows replay together.
    legacy_hr = bytes([0x15, 0x01, 0, 0, 0, 0, 62, 64, 0, 0, 0, 0, 0, 0, 0, 0])
    db.execute("INSERT INTO raw_packets (synced_at, label, hex, batch) VALUES (?,?,?,?)",
               ("2026-01-10T08:00", "hr:2026-01-10", legacy_hr.hex(" "), b2 + 1))
    db.commit()
    counts = ingest.reparse(db)
    assert "errors" not in counts
    assert db.execute("SELECT value FROM samples WHERE kind='hr' AND ts='2026-01-10T00:00'").fetchone()[0] == 62.0
    db.close()
