"""backup_db.sh: verified gzip copies (.db.gz) in backups/daily, skipping unchanged copies. Local only:
the iCloud Drive copy was removed with the Mac-only extras (AGENTS.md)."""

from datetime import date, datetime
import gzip
import os
import shutil
import sqlite3
import subprocess
import threading
from pathlib import Path
import pytest

import store

HERE = Path(__file__).resolve().parent.parent
needs_zsh = pytest.mark.skipif(not (shutil.which("zsh") and shutil.which("sqlite3")),
                               reason="backup_db.sh needs zsh and sqlite3 (both are on macOS)")


def _backup_project(tmp_path):
    """A made-up project with the script, a HOME holding an empty iCloud Drive folder (nothing may go
    there), and stand-ins for osascript and open first on PATH (nothing may be shown to the person)."""
    proj = tmp_path / "proj"
    (proj / "scripts").mkdir(parents=True)
    shutil.copy2(HERE / "scripts" / "backup_db.sh", proj / "scripts" / "backup_db.sh")
    home = tmp_path / "home"
    cloud = home / "Library" / "Mobile Documents" / "com~apple~CloudDocs"
    cloud.mkdir(parents=True)
    stubs = tmp_path / "stub-bin"
    stubs.mkdir()
    for tool in ("osascript", "open"):
        (stubs / tool).write_text('#!/bin/sh\necho "$*" >> "$(dirname "$0")/notified.txt"\n')
        (stubs / tool).chmod(0o755)
    env = {**os.environ, "HOME": str(home), "PATH": str(stubs) + os.pathsep + os.environ.get("PATH", "")}
    return proj, cloud, env


def _run_backup(proj, env, *args):
    return subprocess.run(["zsh", str(proj / "scripts" / "backup_db.sh"), *args], cwd=proj, env=env,
                          capture_output=True, text=True, timeout=30)


def _seeded(proj):
    """A ring.db with one made-up reading: a database with no readings is never backed up."""
    db = store.connect(str(proj / "ring.db"))
    store.upsert_series(db, "hr", [(datetime(2026, 11, 18, 8, 0), 61.0)])
    db.commit()
    db.close()


def _local(proj):
    return proj / "backups" / "daily"


@needs_zsh
def test_backup_writes_valid_gzipped_sqlite_copy_and_nothing_to_icloud(tmp_path):
    proj, cloud, env = _backup_project(tmp_path)
    db = store.connect(str(proj / "ring.db"))
    store.upsert_series(db, "hr", [(datetime(2026, 11, 18, 8, 0), 61.0)])
    db.commit()
    db.close()

    r = _run_backup(proj, env)
    assert r.returncode == 0, r.stdout + r.stderr
    local_gz = _local(proj) / f"ring-{date.today().isoformat()}.db.gz"
    assert local_gz.is_file()
    assert list(cloud.iterdir()) == []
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
    proj, cloud, env = _backup_project(tmp_path)
    db = store.connect(str(proj / "ring.db"))
    store.upsert_series(db, "hr", [(datetime(2026, 11, 18, 8, 0), 62.0)])
    db.commit()
    db.close()

    assert _run_backup(proj, env).returncode == 0
    local_gz = _local(proj) / f"ring-{date.today().isoformat()}.db.gz"
    os.utime(local_gz, (1_700_000_000, 1_700_000_000))  # a rewrite would show at once

    r2 = _run_backup(proj, env)
    assert r2.returncode == 0, r2.stdout + r2.stderr
    assert "local-unchanged" in r2.stdout
    assert int(local_gz.stat().st_mtime) == 1_700_000_000
    assert "local-unchanged" in (proj / "logs" / "backup-status.txt").read_text()

    db = store.connect(str(proj / "ring.db"))  # a new reading gives a fresh copy
    store.upsert_series(db, "hr", [(datetime(2026, 11, 18, 8, 30), 65.0)])
    db.commit()
    db.close()
    r3 = _run_backup(proj, env)
    assert r3.returncode == 0, r3.stdout + r3.stderr
    assert "local-ok" in r3.stdout
    assert int(local_gz.stat().st_mtime) > 1_700_000_000


@needs_zsh
def test_backup_skips_new_day_file_when_previous_day_matches(tmp_path):
    proj, cloud, env = _backup_project(tmp_path)
    _seeded(proj)
    assert _run_backup(proj, env).returncode == 0
    prev_name = "ring-2026-01-01.db.gz"
    (_local(proj) / f"ring-{date.today().isoformat()}.db.gz").rename(_local(proj) / prev_name)
    r = _run_backup(proj, env)
    assert r.returncode == 0, r.stdout + r.stderr
    assert sorted(p.name for p in _local(proj).iterdir()) == [prev_name]


@needs_zsh
def test_a_failed_integrity_check_copies_nothing_and_shows_nothing(tmp_path):
    proj, cloud, env = _backup_project(tmp_path)
    (proj / "ring.db").write_bytes(b"not a database")
    r = _run_backup(proj, env)
    assert r.returncode == 2
    assert "INTEGRITY CHECK FAILED" in r.stdout
    assert not (proj / "backups").exists() and list(cloud.iterdir()) == []
    assert not (tmp_path / "stub-bin" / "notified.txt").exists()  # the message is in the output only


@needs_zsh
def test_a_busy_database_is_waited_for_not_called_damaged(tmp_path):
    """A sync holding the database for a second made the integrity check say "database is locked", which
    the script took for a damaged database."""
    proj, cloud, env = _backup_project(tmp_path)
    _seeded(proj)
    busy = sqlite3.connect(proj / "ring.db", isolation_level=None, check_same_thread=False)
    busy.execute("BEGIN EXCLUSIVE")
    release = threading.Timer(1.5, lambda: busy.execute("ROLLBACK"))
    release.start()
    try:
        r = _run_backup(proj, env)
    finally:
        release.join()
        busy.close()
    assert r.returncode == 0, r.stdout + r.stderr
    assert "integrity: ok" in r.stdout
    assert sorted(p.name for p in _local(proj).iterdir()) == [f"ring-{date.today().isoformat()}.db.gz"]


def test_each_copy_uses_its_own_temp_file_and_waits_for_a_busy_database():
    text = (HERE / "scripts" / "backup_db.sh").read_text()
    assert 'TMP="backups/daily/.ring-$DAY.db.$$.tmp"' in text
    assert 'GZTMP="backups/daily/.ring-$DAY.db.gz.$$.tmp"' in text
    lines = text.splitlines()
    calls = [ln for ln in lines if "sqlite3 " in ln and not ln.lstrip().startswith("#")
             and "command -v sqlite3" not in ln and "The sqlite3 tool is missing" not in ln]
    assert len(calls) == 5 and all('sqlite3 -cmd ".timeout 5000"' in ln for ln in calls)


@needs_zsh
def test_old_temp_files_of_database_copies_are_cleared(tmp_path):
    proj, cloud, env = _backup_project(tmp_path)
    _seeded(proj)
    local = _local(proj)
    old = [".ring-2026-01-01.db.111.tmp", ".ring-2026-01-01.db.gz.111.tmp", ".ring-2026-01-01.db.tmp"]
    others = [".ring-phone-2026-01-01.db.tmp", ".ring-phone-2026-01-01.db.gz.tmp",
              ".ring-2026-01-01.db.icloud", ".ring-2026-01-01.db.gz.icloud"]   # never this script's
    fresh = ".ring-2026-01-02.db.gz.222.tmp"   # a copy that may still be running
    local.mkdir(parents=True)
    for name in old + others + [fresh]:
        (local / name).write_bytes(b"x")
        if name != fresh:
            os.utime(local / name, (0, 0))   # long ago
    r = _run_backup(proj, env)
    assert r.returncode == 0, r.stdout + r.stderr
    today = f"ring-{date.today().isoformat()}.db.gz"
    assert sorted(p.name for p in local.iterdir()) == sorted(others + [fresh, today])


def _archive(proj):
    files = sorted(_local(proj).glob("ring-*.db.gz"))
    assert len(files) == 1
    return files[0], files[0].read_bytes()


@needs_zsh
@pytest.mark.parametrize("args", [["--today-only"], ["--no-today"], ["anything"]])
def test_an_argument_is_refused_before_anything_is_touched(tmp_path, args):
    """Codex review on PR 64: the old --today-only fell through and replaced a good copy with an empty one."""
    proj, cloud, env = _backup_project(tmp_path)
    db = store.connect(str(proj / "ring.db"))
    store.upsert_series(db, "hr", [(datetime(2026, 11, 18, 8, 0), 61.0)])
    db.commit()
    db.close()
    assert _run_backup(proj, env).returncode == 0
    path, before = _archive(proj)
    (proj / "ring.db").rename(proj / "ring.db.aside")  # as in Codex's run: the source moved away
    r = _run_backup(proj, env, *args)
    assert r.returncode == 2 and "takes no arguments" in r.stdout
    assert not (proj / "ring.db").exists()
    assert path.read_bytes() == before


@needs_zsh
def test_a_missing_or_empty_database_never_replaces_a_good_copy(tmp_path):
    proj, cloud, env = _backup_project(tmp_path)
    db = store.connect(str(proj / "ring.db"))
    store.upsert_series(db, "hr", [(datetime(2026, 11, 18, 8, 0), 61.0)])
    db.commit()
    db.close()
    assert _run_backup(proj, env).returncode == 0
    path, before = _archive(proj)
    (proj / "ring.db").rename(proj / "ring.db.aside")
    r = _run_backup(proj, env)  # missing
    assert r.returncode == 2 and "nothing to back up" in r.stdout
    assert not (proj / "ring.db").exists()  # sqlite3 never got to create one
    (proj / "ring.db").write_bytes(b"")  # empty file
    assert _run_backup(proj, env).returncode == 2
    (proj / "ring.db").unlink()
    sqlite3.connect(proj / "ring.db").execute("PRAGMA user_version=1").connection.close()  # no tables
    r = _run_backup(proj, env)
    assert r.returncode == 2 and "no tables" in r.stdout
    (proj / "ring.db").unlink()
    store.connect(str(proj / "ring.db")).close()  # Codex, second look: tables but no readings yet
    r = _run_backup(proj, env)
    assert r.returncode == 2 and "no readings yet" in r.stdout and "local-ok" not in r.stdout
    assert path.read_bytes() == before
    assert sorted(p.name for p in _local(proj).iterdir()) == [path.name]


@needs_zsh
def test_a_failed_save_is_reported_and_leaves_no_temp_file(tmp_path):
    """Codex review on PR 64: an unchecked final rename logged local-ok with no archive."""
    proj, cloud, env = _backup_project(tmp_path)
    _seeded(proj)
    (tmp_path / "stub-bin" / "mv").write_text("#!/bin/sh\nexit 9\n")
    (tmp_path / "stub-bin" / "mv").chmod(0o755)
    r = _run_backup(proj, env)
    assert r.returncode == 1 and "could not save" in r.stdout and "local-ok" not in r.stdout
    assert list(_local(proj).iterdir()) == []  # no archive and no temp file left
    assert not (proj / "logs" / "backup-status.txt").exists()


@needs_zsh
@pytest.mark.parametrize("kind", ["raw only", "sleep only", "battery only"])
def test_any_kind_of_history_is_backed_up(tmp_path, kind):
    """The no-readings refusal must not skip a database whose only history is raw packets or a night."""
    proj, cloud, env = _backup_project(tmp_path)
    db = store.connect(str(proj / "ring.db"))
    if kind == "raw only":
        db.execute("INSERT INTO raw_packets (synced_at, label, hex) VALUES ('2026-11-18T08:00:00', 'hr', '15')")
    elif kind == "sleep only":
        db.execute("INSERT INTO sleep_sessions VALUES ('2026-11-17T23:00:00', '2026-11-18T07:00:00', '2026-11-18')")
    else:
        db.execute("INSERT INTO battery_log VALUES ('2026-11-18T08:00:00', 80, 0, 'test')")
    db.commit()
    db.close()
    r = _run_backup(proj, env)
    assert r.returncode == 0 and "local-ok" in r.stdout, r.stdout + r.stderr
    _archive(proj)
