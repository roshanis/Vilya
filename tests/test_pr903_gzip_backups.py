"""Tests for PR 903: gzip backup copies (.db.gz) and skipping unchanged backups."""

from datetime import date, datetime
import gzip
import os
import shutil
import sqlite3
import subprocess
from pathlib import Path
import pytest

import store

HERE = Path(__file__).resolve().parent.parent
needs_zsh = pytest.mark.skipif(shutil.which("zsh") is None, reason="backup_db.sh needs zsh")


def _backup_project(tmp_path):
    proj = tmp_path / "proj"
    proj.mkdir()
    script = proj / "backup_db.sh"
    shutil.copy2(HERE / "scripts" / "backup_db.sh", script)
    script.chmod(0o755)
    (proj / "mac").mkdir()  # backup_db.sh asks mac/settings.py whether the iCloud copy is on
    shutil.copy2(HERE / "mac" / "settings.py", proj / "mac" / "settings.py")
    cloud = tmp_path / "icloud"
    cloud.mkdir()
    # Keep backup_db.sh tests from ever posting a real macOS notification if an error branch runs.
    stubs = tmp_path / "stub-bin"
    stubs.mkdir()
    (stubs / "osascript").write_text('#!/bin/sh\necho "$*" >> "$(dirname "$0")/notified.txt"\n')
    (stubs / "osascript").chmod(0o755)
    env = {
        **os.environ,
        "RING_ICLOUD_DIR": str(cloud),
        "PATH": str(stubs) + os.pathsep + os.environ.get("PATH", ""),
    }
    return proj, cloud / "Colmi Ring Backups", env


def _run_backup(proj, env, *args):
    return subprocess.run(
        ["zsh", str(proj / "backup_db.sh"), *args],
        cwd=proj,
        env=env,
        capture_output=True,
        text=True,
        timeout=30,
    )


@needs_zsh
def test_backup_writes_valid_gzipped_sqlite_copy(tmp_path):
    proj, dest, env = _backup_project(tmp_path)
    db = store.connect(str(proj / "ring.db"))
    store.upsert_series(db, "hr", [(datetime(2026, 11, 18, 8, 0), 61.0)])
    db.commit()
    db.close()

    r = _run_backup(proj, env, "--no-today")
    assert r.returncode == 0, r.stdout + r.stderr
    today_name = f"ring-{date.today().isoformat()}.db.gz"
    local_gz = proj / "backups" / "daily" / today_name
    cloud_gz = dest / today_name
    assert local_gz.is_file()
    assert cloud_gz.is_file()
    assert local_gz.read_bytes() == cloud_gz.read_bytes()
    # Decompresses to a valid SQLite DB with our row intact.
    raw = gzip.decompress(local_gz.read_bytes())
    assert raw[:16] == b"SQLite format 3\x00"
    assert len(local_gz.read_bytes()) < len(raw)
    restored = tmp_path / "restored.db"
    restored.write_bytes(raw)
    con = sqlite3.connect(restored)
    assert con.execute("PRAGMA integrity_check").fetchone() == ("ok",)
    assert con.execute("SELECT value FROM samples WHERE kind='hr'").fetchall() == [(61.0,)]
    con.close()


@needs_zsh
def test_backup_skips_writing_when_database_is_unchanged(tmp_path):
    proj, dest, env = _backup_project(tmp_path)
    db = store.connect(str(proj / "ring.db"))
    store.upsert_series(db, "hr", [(datetime(2026, 11, 18, 8, 0), 62.0)])
    db.commit()
    db.close()

    r1 = _run_backup(proj, env, "--no-today")
    assert r1.returncode == 0, r1.stdout + r1.stderr
    today_name = f"ring-{date.today().isoformat()}.db.gz"
    local_gz = proj / "backups" / "daily" / today_name
    cloud_gz = dest / today_name
    # Set deterministic past mtimes so a rewrite would be immediately detectable.
    os.utime(local_gz, (1_700_000_000, 1_700_000_000))
    os.utime(cloud_gz, (1_700_000_000, 1_700_000_000))

    r2 = _run_backup(proj, env, "--no-today")
    assert r2.returncode == 0, r2.stdout + r2.stderr
    assert "icloud-unchanged" in r2.stdout
    assert int(local_gz.stat().st_mtime) == 1_700_000_000
    assert int(cloud_gz.stat().st_mtime) == 1_700_000_000
    assert "local-unchanged icloud-unchanged" in (proj / "logs" / "backup-status.txt").read_text()

    # If iCloud is missing the file (e.g. previous upload failed), unchanged local still syncs to iCloud.
    cloud_gz.unlink()
    r3 = _run_backup(proj, env, "--no-today")
    assert r3.returncode == 0, r3.stdout + r3.stderr
    assert cloud_gz.is_file()
    assert "icloud-ok" in r3.stdout

    # Adding a new reading triggers a fresh write to both local and iCloud.
    db = store.connect(str(proj / "ring.db"))
    store.upsert_series(db, "hr", [(datetime(2026, 11, 18, 8, 30), 65.0)])
    db.commit()
    db.close()
    r4 = _run_backup(proj, env, "--no-today")
    assert r4.returncode == 0, r4.stdout + r4.stderr
    assert "icloud-ok" in r4.stdout
    assert int(local_gz.stat().st_mtime) > 1_700_000_000


@needs_zsh
def test_backup_skips_new_day_file_when_previous_day_matches(tmp_path):
    proj, dest, env = _backup_project(tmp_path)
    db = store.connect(str(proj / "ring.db"))
    store.upsert_series(db, "hr", [(datetime(2026, 11, 18, 8, 0), 63.0)])
    db.commit()
    db.close()

    # Run once, then rename today's copy to an earlier day to simulate running again on a later day
    # without wearing the ring.
    assert _run_backup(proj, env, "--no-today").returncode == 0
    today_name = f"ring-{date.today().isoformat()}.db.gz"
    prev_name = "ring-2026-01-01.db.gz"
    (proj / "backups" / "daily" / today_name).rename(proj / "backups" / "daily" / prev_name)
    (dest / today_name).rename(dest / prev_name)

    r = _run_backup(proj, env, "--no-today")
    assert r.returncode == 0, r.stdout + r.stderr
    assert "icloud-unchanged" in r.stdout
    assert sorted(p.name for p in (proj / "backups" / "daily").iterdir()) == [prev_name]
    assert sorted(p.name for p in dest.iterdir()) == [prev_name]
