from datetime import datetime

import store


def test_link_csv_import_idempotent(tmp_path):
    db = store.connect(":memory:")
    f = tmp_path / "link.csv"
    f.write_text("2026-01-10T08:00,1\n2026-01-10T08:05,0\ngarbage\n")
    assert store.import_link_csv(db, f) == 2
    store.import_link_csv(db, f)
    assert store.link_samples(db, datetime(2026, 1, 1)) == [(datetime(2026, 1, 10, 8, 0), 1),
                                                            (datetime(2026, 1, 10, 8, 5), 0)]
    assert store.import_link_csv(db, tmp_path / "missing.csv") == 0


def test_link_csv_unknown_and_device_count(tmp_path):
    db = store.connect(":memory:")
    f = tmp_path / "link.csv"
    f.write_text("2026-01-10T08:00,1,7\n2026-01-10T08:05,,0\n2026-01-10T08:10,0,6\nbad,1,3\n")
    assert store.import_link_csv(db, f) == 3
    assert db.execute("SELECT linked, hid_devices FROM link_log ORDER BY ts").fetchall() == [(1, 7), (None, 0), (0, 6)]


def test_old_two_column_link_log_is_migrated(tmp_path):
    import sqlite3
    p = tmp_path / "old.db"
    old = sqlite3.connect(p)
    old.execute("CREATE TABLE link_log (ts TEXT PRIMARY KEY, linked INTEGER)")
    old.execute("INSERT INTO link_log VALUES ('2026-01-10T08:00', 1)")
    old.commit()
    old.close()
    db = store.connect(str(p))
    f = tmp_path / "l.csv"
    f.write_text("2026-01-10T08:05,0,9\n")
    assert store.import_link_csv(db, f) == 1
    assert db.execute("SELECT linked, hid_devices FROM link_log ORDER BY ts").fetchall() == [(1, None), (0, 9)]
