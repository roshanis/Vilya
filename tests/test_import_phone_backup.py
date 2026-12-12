"""Tests for PR 907: add-only Mac importer for phone backups (.db and .db.gz)."""

from datetime import datetime
import gzip
import json
import sqlite3

import pytest

import import_phone_backup as I
import store


def _make_sample_db(path, *, hr_value=62.0, extra_hr=None, raw_pkt=b"\x43\x01\x02"):
    db = store.connect(str(path))
    rows = [(datetime(2026, 11, 18, 7, 0), hr_value)]
    if extra_hr is not None:
        rows.append((datetime(2026, 11, 18, 7, 30), extra_hr))
    store.upsert_series(db, "hr", rows)
    store.upsert_sleep(
        db,
        [
            {
                "start": datetime(2026, 11, 17, 23, 0),
                "end": datetime(2026, 11, 18, 6, 30),
                "stages": [(datetime(2026, 11, 17, 23, 0), "light", 240), (None, "deep", 210)],
            }
        ],
    )
    store.add_raw(db, datetime(2026, 11, 18, 8, 0), "steps:0", [raw_pkt])
    store.record_run(db, datetime(2026, 11, 18, 8, 0), "ok", 80, {"hr": len(rows)})
    store.add_battery(db, datetime(2026, 11, 18, 8, 0), 80, False, "sync")
    db.commit()
    db.close()


def _gzip_file(src, dst):
    with src.open("rb") as f_in, gzip.GzipFile(dst, "wb", mtime=0) as f_out:
        f_out.write(f_in.read())


def test_import_gzip_and_legacy_db_add_only_and_idempotent(tmp_path):
    phone_db = tmp_path / "ring-phone-2026-11-18.db"
    phone_gz = tmp_path / "ring-phone-2026-11-18.db.gz"
    _make_sample_db(phone_db, hr_value=62.0, extra_hr=66.0)
    _gzip_file(phone_db, phone_gz)

    mac_db = tmp_path / "ring.db"
    # Pre-seed Mac with one conflicting HR reading at 07:00 (must be kept!)
    mac = store.connect(str(mac_db))
    store.upsert_series(mac, "hr", [(datetime(2026, 11, 18, 7, 0), 99.0)])
    mac.commit()
    mac.close()

    # Dry-run counts everything without modifying ring.db
    dry = I.import_backup(mac_db, phone_gz, now=datetime(2026, 11, 19, 9, 0), dry_run=True)
    assert dry["dry_run"] is True
    assert not dry["already_imported"]
    assert dry["tables"]["samples"]["added"] == 1
    assert dry["tables"]["samples"]["conflicts"] == 1
    con = sqlite3.connect(mac_db)
    assert con.execute("SELECT COUNT(*) FROM samples").fetchone() == (1,)
    con.close()

    # Real import merges new rows and keeps conflicting Mac row
    rep = I.import_backup(mac_db, phone_gz, now=datetime(2026, 11, 19, 9, 0))
    assert not rep["already_imported"]
    assert rep["source_name"] == "ring-phone-2026-11-18.db.gz"
    assert rep["tables"]["samples"]["added"] == 1
    assert rep["tables"]["samples"]["conflicts"] == 1
    assert rep["tables"]["sleep_sessions"]["added"] == 1
    assert rep["tables"]["raw_packets"]["added"] == 1

    con = sqlite3.connect(mac_db)
    hr_rows = con.execute("SELECT ts, value FROM samples WHERE kind='hr' ORDER BY ts").fetchall()
    assert hr_rows == [("2026-11-18T07:00", 99.0), ("2026-11-18T07:30", 66.0)]
    ledger = con.execute("SELECT kind, source_name FROM phone_imports").fetchall()
    assert ledger == [("phone-backup", "ring-phone-2026-11-18.db.gz")]
    con.close()

    # Re-importing the exact same .db.gz hits the ledger and writes nothing
    again = I.import_backup(mac_db, phone_gz, now=datetime(2026, 11, 19, 9, 5))
    assert again["already_imported"] is True
    assert again["rows_added"] == 0


def test_import_from_folder_picks_newest_and_prefers_gzip(tmp_path):
    folder = tmp_path / "PhoneBackups"
    folder.mkdir()
    d1 = folder / "ring-phone-2026-11-17.db"
    d2_plain = folder / "ring-phone-2026-11-18.db"
    d2_gz = folder / "ring-phone-2026-11-18.db.gz"
    _make_sample_db(d1, hr_value=55.0)
    _make_sample_db(d2_plain, hr_value=60.0)
    _make_sample_db(tmp_path / "src.db", hr_value=70.0)
    _gzip_file(tmp_path / "src.db", d2_gz)

    assert I.find_newest_phone_backup(folder) == d2_gz
    mac_db = tmp_path / "ring.db"
    rep = I.import_backup(mac_db, folder, now=datetime(2026, 11, 19, 9, 0))
    assert rep["source_name"] == "ring-phone-2026-11-18.db.gz"
    con = sqlite3.connect(mac_db)
    assert con.execute("SELECT value FROM samples WHERE kind='hr'").fetchall() == [(70.0,)]
    con.close()


def test_corrupt_fake_and_self_import_are_refused(tmp_path):
    mac_db = tmp_path / "ring.db"
    _make_sample_db(mac_db)

    with pytest.raises(I.ImportErrorRefused) as e_self:
        I.import_backup(mac_db, mac_db)
    assert e_self.value.code == "same_database"

    fake_gz = tmp_path / "ring-phone-2026-11-19.db.gz"
    fake_gz.write_bytes(b"not gzip at all")
    with pytest.raises(I.ImportErrorRefused) as e_fake:
        I.import_backup(mac_db, fake_gz)
    assert e_fake.value.code == "not_sqlite"

    # Corrupt real gzip stream
    corrupt_gz = tmp_path / "ring-phone-2026-11-20.db.gz"
    raw_gz = gzip.compress(b"hello world" * 100)
    corrupt_gz.write_bytes(raw_gz[:15])
    with pytest.raises(I.ImportErrorRefused) as e_corrupt:
        I.import_backup(mac_db, corrupt_gz)
    assert e_corrupt.value.code == "damaged"

    # CLI returns non-zero cleanly and prints JSON when asked
    assert I.main([str(fake_gz), "--db", str(mac_db)]) == 1
    out_db = tmp_path / "fresh.db"
    src_gz = tmp_path / "valid.db.gz"
    _gzip_file(mac_db, src_gz)
    assert I.main([str(src_gz), "--db", str(out_db), "--json"]) == 0
    assert json.loads(sqlite3.connect(out_db).execute("SELECT counts FROM phone_imports").fetchone()[0])["samples"]["added"] == 1


def test_dry_run_leaves_the_mac_database_exactly_as_it_was(tmp_path):
    phone_db = tmp_path / "ring-phone-2026-11-18.db"
    _make_sample_db(phone_db)
    mac_db = tmp_path / "ring.db"
    store.connect(str(mac_db)).close()
    before = sqlite3.connect(mac_db).execute("SELECT name, sql FROM sqlite_master ORDER BY name").fetchall()
    I.import_backup(mac_db, phone_db, dry_run=True)
    con = sqlite3.connect(mac_db)
    assert con.execute("SELECT name, sql FROM sqlite_master ORDER BY name").fetchall() == before
    con.close()


def test_a_locked_phone_backup_is_refused_by_name_and_by_header(tmp_path):
    mac_db = tmp_path / "ring.db"
    by_name = tmp_path / "ring-phone-2026-11-18.db.gz.locked"
    by_name.write_bytes(b"\x00" * 64)
    by_header = tmp_path / "ring-phone-2026-11-19.db.gz"
    by_header.write_bytes(I.LOCKED_MAGIC + b"\x01" + b"\x00" * 64)
    for path in (by_name, by_header):
        before = path.read_bytes()
        with pytest.raises(I.ImportErrorRefused) as refused:
            I.import_backup(mac_db, path)
        assert refused.value.code == "locked"
        assert path.read_bytes() == before
    assert not mac_db.exists() or sqlite3.connect(mac_db).execute(
        "SELECT name FROM sqlite_master WHERE name='phone_imports'").fetchone() is None


def _reference_tool():
    import importlib.util
    from pathlib import Path
    root = Path(__file__).resolve().parent.parent
    spec = importlib.util.spec_from_file_location("make_import_golden", root / "tools" / "make_import_golden.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _all_rows(path):
    con = sqlite3.connect(path)
    out = {t: con.execute(f"SELECT * FROM {t} ORDER BY 1, 2").fetchall() for t in I.TABLES}
    con.close()
    return out


def test_mac_import_follows_the_same_rules_as_the_phone_import_reference(tmp_path):
    """One set of add-only rules: the Mac importer and the phone's reference importer agree row for row."""
    tool = _reference_tool()
    demo = tmp_path / "src" / "ring-phone-2026-11-10.db"
    demo.parent.mkdir()
    tool.make_demo(demo, tmp_path)
    plus = tmp_path / "src" / "ring-phone-2026-11-11.db"
    tool.make_demo_plus(plus, demo)
    mine, theirs = tmp_path / "mac.db", tmp_path / "phone.db"
    for target in (mine, theirs):
        tool.make_phone_with_rows(target, demo)
    for source in (demo, plus, demo):
        got = I.import_backup(mine, source, now=datetime(2026, 11, 12, 7, 30))
        want = tool.reference_import(theirs, source, "2026-11-12T07:30")
        assert got["already_imported"] == want["already_imported"]
        assert got["tables"] == want["counts"]
        assert _all_rows(mine) == _all_rows(theirs)
