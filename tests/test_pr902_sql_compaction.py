"""Tests for PR 902: WITHOUT ROWID samples migration, indexes, binary/deduped raw_packets, and VACUUM backups.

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


def test_new_indexes_are_used_by_hot_queries():
    db = store.connect(":memory:")
    plan_batch = " ".join(r[3] for r in db.execute("EXPLAIN QUERY PLAN SELECT COALESCE(MAX(batch),0)+1 FROM raw_packets"))
    assert "idx_raw_batch" in plan_batch
    plan_sleep = " ".join(r[3] for r in db.execute(
        "EXPLAIN QUERY PLAN SELECT start, end FROM sleep_sessions WHERE wake_day='2026-01-10'"
    ))
    assert "idx_sleep_wake_day" in plan_sleep
    plan_label = " ".join(r[3] for r in db.execute(
        "EXPLAIN QUERY PLAN SELECT batch FROM raw_packets WHERE label='steps:0' ORDER BY id DESC LIMIT 1"
    ))
    assert "idx_raw_label_id" in plan_label
    db.close()


def test_add_raw_stores_blobs_and_deduplicates_losslessly():
    db = store.connect(":memory:")
    t_am = datetime(2026, 1, 10, 8, 0)
    t_pm = datetime(2026, 1, 10, 20, 0)
    t_next = datetime(2026, 1, 11, 8, 0)

    # 1. Binary BLOB storage
    pkt_a = [bytes([0x43, 0x26, 0x01, 0x10, 0x00, 0, 0, 10, 0, 50, 0, 30, 0, 0, 0, 0xFF])]
    pkt_b = [bytes([0x43, 0x26, 0x01, 0x10, 0x00, 0, 0, 20, 0, 99, 0, 60, 0, 0, 0, 0xFF])]
    b1 = store.add_raw(db, t_am, "steps:0", pkt_a)
    row = db.execute("SELECT typeof(hex), hex FROM raw_packets WHERE batch=?", (b1,)).fetchone()
    assert row == ("blob", pkt_a[0])

    # 2. Identical repeat at later sync minute is deduplicated
    assert store.add_raw(db, t_pm, "steps:0", pkt_a) == b1
    assert db.execute("SELECT COUNT(*) FROM raw_packets WHERE label='steps:0'").fetchone()[0] == 1

    # 3. Changed bytes store a new batch, and flipping back to pkt_a stores again (preserves flip-flop order)
    b2 = store.add_raw(db, t_pm + timedelta(minutes=5), "steps:0", pkt_b)
    assert b2 == b1 + 1
    b3 = store.add_raw(db, t_pm + timedelta(minutes=10), "steps:0", pkt_a)
    assert b3 == b2 + 1

    # 4. big:* labels dedup on same calendar day, but NOT across different calendar days (days_ago is relative)
    big_frame = [bytes([0xBC, 0x2A, 0x02, 0x00, 0x00, 0x00, 0x00, 0x60])]
    bb1 = store.add_raw(db, t_am, "big:spo2", big_frame)
    assert store.add_raw(db, t_pm, "big:spo2", big_frame) == bb1
    bb2 = store.add_raw(db, t_next, "big:spo2", big_frame)
    assert bb2 != bb1

    # 5. Legacy hex text + new binary BLOB mix reparses cleanly together
    legacy_hr = bytes([0x15, 0x01, 0, 0, 0, 0, 62, 64, 0, 0, 0, 0, 0, 0, 0, 0])
    db.execute("INSERT INTO raw_packets (synced_at, label, hex, batch) VALUES (?,?,?,?)",
               ("2026-01-10T08:00", "hr:2026-01-10", legacy_hr.hex(" "), bb2 + 1))
    db.commit()
    counts = ingest.reparse(db)
    assert "errors" not in counts
    assert db.execute("SELECT value FROM samples WHERE kind='hr' AND ts='2026-01-10T00:00'").fetchone()[0] == 62.0
    db.close()
