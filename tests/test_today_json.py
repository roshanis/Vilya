"""today.json: the small daily summary the Roshi Ring iPhone app reads (docs/IPHONE.md)."""
import json
import os
import re
import shutil
import subprocess
import sys
from datetime import date, datetime, time
from pathlib import Path

import pytest

import build_dashboard as B
import demo_data
import store

HERE = Path(__file__).resolve().parent.parent
DAY = date(2026, 11, 13)
DAY_KEYS = {"date", "sleep", "readiness", "activity", "calibrating", "steps", "asleep_minutes",
            "sleep_window", "insights"}


def _demo(tmp_path, today=DAY):
    demo_data.build(tmp_path / "demo.db", today=today)
    return store.connect(str(tmp_path / "demo.db"))


def _payload(db, today=DAY, now=None):
    return B.today_payload(B.build_data(db, today, link_csv=False, now=now or datetime.combine(today, time(9))))


def test_shape_is_small_and_fixed(tmp_path):
    p = _payload(_demo(tmp_path))
    assert set(p) == {"schema", "kind", "generated_at", "day", "last_sync", "battery", "note", "days"}
    assert p["schema"] == 1 and p["kind"] == "ring-diary-today"
    assert p["day"] == "2026-11-13" and p["generated_at"] == "2026-11-13T09:00"
    assert len(p["days"]) == B.TODAY_DAYS
    assert [d["date"] for d in p["days"]] == sorted(d["date"] for d in p["days"])
    assert p["days"][-1]["date"] == "2026-11-13"
    for d in p["days"]:
        assert set(d) == DAY_KEYS
        assert set(d["insights"]) == {"sleep", "readiness", "activity"}
        for k in ("sleep", "readiness", "activity"):
            assert d[k] is None or 0 <= d[k] <= 100
    assert set(p["battery"]) == {"percent", "label"}


def test_scores_match_the_dashboard(tmp_path):
    db = _demo(tmp_path)
    data = B.build_data(db, DAY, link_csv=False, now=datetime.combine(DAY, time(9)))
    p = B.today_payload(data)
    want = data["days"][-1]
    got = p["days"][-1]
    assert got["sleep"] == want["sleep"]["score"]
    assert got["readiness"] == want["readiness"]["score"]
    assert got["activity"] == want["activity"]["score"]
    assert got["insights"]["sleep"] == want["insights"]["sleep"]
    assert got["steps"] == want["metrics"]["steps"]


def test_no_raw_series_ring_identity_or_paths(tmp_path):
    text = json.dumps(_payload(_demo(tmp_path)))
    for word in ("intraday", "hypnogram", "baseline", "battery_rates", "link_hours", "instructions", "sent"):
        assert f'"{word}"' not in text
    assert not re.search(r"([0-9A-F]{2}:){5}[0-9A-F]{2}", text, re.I)   # no Bluetooth address
    assert not re.search(r"\bR\d\d_[0-9A-F]{4}\b", text)                  # no ring name
    assert "/Users/" not in text and "/home/" not in text


def test_empty_database_still_gives_today():
    p = _payload(store.connect(":memory:"))
    assert p["days"][-1]["date"] == "2026-11-13"
    assert p["days"][-1]["sleep"] is None and p["last_sync"] is None
    assert p["battery"] == {"percent": None, "label": "unknown"} and p["note"] is None
    json.dumps(p)


def test_last_sync_and_battery():
    db = store.connect(":memory:")
    db.execute("INSERT INTO sync_runs (synced_at, battery) VALUES ('2026-11-13T08:01', 76)")
    p = _payload(db)
    assert p["last_sync"] == "2026-11-13 08:01"
    assert p["battery"] == {"percent": 76, "label": "76%"}


def _morning(db):
    """This morning's page (no fixed clock), as the 08:00 build makes it."""
    return B.today_payload(B.build_data(db, DAY, link_csv=False))


def _note(text="Your ring's sleep record last night was 7h 10m.", source="plain", day=DAY):
    return {"day": day, "facts": {}, "note_values": {}, "plain": text, "fixed": "", "source": source,
            "ai_text": text if source == "ai" else None, "reason": "none"}


def test_this_mornings_note_is_included_with_its_author(tmp_path):
    db = _demo(tmp_path)
    store.save_note(db, _note(source="ai"))
    n = _morning(db)["note"]
    assert n["day"] == "2026-11-13" and n["author"] == "claude"
    assert n["text"].startswith("Your ring's sleep record")
    assert set(n) == {"day", "text", "author", "newer_data"}


def test_a_plain_note_says_plain(tmp_path):
    db = _demo(tmp_path)
    store.save_note(db, _note(source="plain"))
    n = _morning(db)["note"]
    # a stored plain note whose facts differ from now is worked out again, as on the dashboard
    assert n is not None and n["author"] == "plain" and n["text"]


def test_a_note_for_a_fixed_day_page_is_left_out(tmp_path):
    """--today pages are for looking back; the phone only ever gets this morning's note."""
    db = _demo(tmp_path)
    store.save_note(db, _note(source="ai"))
    data = B.build_data(db, DAY, link_csv=False, now=datetime.combine(DAY, time(12)))
    assert data["note"]["fixed_day"] is True
    assert B.today_payload(data)["note"] is None


def test_write_is_atomic_and_valid(tmp_path):
    data = B.build_data(store.connect(":memory:"), DAY, link_csv=False, now=datetime(2026, 11, 13, 9))
    out = tmp_path / "today.json"
    B.write_today_json(data, out)
    assert json.loads(out.read_text())["day"] == "2026-11-13"
    assert [p.name for p in tmp_path.iterdir()] == ["today.json"]   # no temp file left behind


def _run_main(monkeypatch, argv):
    monkeypatch.setattr(sys, "argv", ["build_dashboard.py", *argv])
    B.main()


def test_a_normal_build_writes_today_json_next_to_the_dashboard(tmp_path, monkeypatch):
    db_path = tmp_path / "ring-copy.db"
    store.connect(str(db_path)).close()
    _run_main(monkeypatch, ["--db", str(db_path), "--out", str(tmp_path / "d.html")])
    p = json.loads((tmp_path / "today.json").read_text())
    assert p["day"] == date.today().isoformat()


def test_demo_and_fixed_day_builds_do_not_write_today_json(tmp_path, monkeypatch):
    monkeypatch.setattr(B, "HERE", tmp_path)
    _run_main(monkeypatch, ["--demo"])
    _run_main(monkeypatch, ["--demo", "--today", "2026-03-14"])
    assert not (tmp_path / "today.json").exists()
    db_path = tmp_path / "ring-copy.db"
    store.connect(str(db_path)).close()
    _run_main(monkeypatch, ["--db", str(db_path), "--out", str(tmp_path / "d.html"), "--today", "2026-03-14"])
    assert not (tmp_path / "today.json").exists()


def test_explicit_path_works_for_demo(tmp_path, monkeypatch):
    monkeypatch.setattr(B, "HERE", tmp_path)
    _run_main(monkeypatch, ["--demo", "--today-json", str(tmp_path / "x.json")])
    assert json.loads((tmp_path / "x.json").read_text())["kind"] == "ring-diary-today"


def test_a_failed_today_json_never_stops_the_dashboard(tmp_path, monkeypatch, capsys):
    def boom(*a, **k):
        raise OSError("disk full")
    monkeypatch.setattr(B, "write_today_json", boom)
    db_path = tmp_path / "ring-copy.db"
    store.connect(str(db_path)).close()
    _run_main(monkeypatch, ["--db", str(db_path), "--out", str(tmp_path / "d.html")])
    assert (tmp_path / "d.html").exists()
    assert "today.json not written: disk full" in capsys.readouterr().out


# ---------------------------------------------------------------- backup_db.sh copies it to iCloud

needs_zsh = pytest.mark.skipif(not (shutil.which("zsh") and shutil.which("sqlite3")),
                               reason="zsh and sqlite3 are needed (both are on macOS)")


def _backup_project(tmp_path):
    proj = tmp_path / "proj"
    proj.mkdir()
    shutil.copy(HERE / "scripts" / "backup_db.sh", proj / "backup_db.sh")
    (proj / "mac").mkdir(exist_ok=True)  # backup_db.sh asks mac/settings.py whether the iCloud copy is on
    shutil.copy(HERE / "mac" / "settings.py", proj / "mac" / "settings.py")
    cloud = tmp_path / "cloud"
    cloud.mkdir()
    # A stand-in osascript first on PATH: on a Mac the real one would show the person a real "ring.db
    # failed its integrity check" alert whenever a test reaches that branch (seen 2026-12-08).
    stubs = tmp_path / "stub-bin"
    stubs.mkdir()
    (stubs / "osascript").write_text('#!/bin/sh\necho "$*" >> "$(dirname "$0")/notified.txt"\n')
    (stubs / "osascript").chmod(0o755)
    env = {**os.environ, "RING_ICLOUD_DIR": str(cloud), "HOME": str(tmp_path),
           "PATH": str(stubs) + os.pathsep + os.environ.get("PATH", "")}
    return proj, cloud / "Colmi Ring Backups", env


def _backup(proj, env, *args):
    return subprocess.run([shutil.which("zsh"), str(proj / "backup_db.sh"), *args], cwd=proj, env=env,
                          capture_output=True, text=True, timeout=60)


@needs_zsh
def test_today_only_copies_today_json_and_nothing_else(tmp_path):
    proj, dest, env = _backup_project(tmp_path)
    (proj / "today.json").write_text('{"schema": 1}\n')
    r = _backup(proj, env, "--today-only")
    assert r.returncode == 0, r.stdout + r.stderr
    assert (dest / "today.json").read_text() == '{"schema": 1}\n'
    assert sorted(p.name for p in dest.iterdir()) == ["today.json"]
    assert not (proj / "backups").exists()
    assert "today-ok" in (proj / "logs" / "backup-status.txt").read_text()


@needs_zsh
def test_today_only_without_today_json_is_quiet(tmp_path):
    proj, dest, env = _backup_project(tmp_path)
    r = _backup(proj, env, "--today-only")
    assert r.returncode == 0 and not dest.exists()


@needs_zsh
def test_full_backup_copies_the_database_then_today_json(tmp_path):
    proj, dest, env = _backup_project(tmp_path)
    store.connect(str(proj / "ring.db")).close()
    (proj / "today.json").write_text('{"schema": 1}\n')
    r = _backup(proj, env)
    assert r.returncode == 0, r.stdout + r.stderr
    names = sorted(p.name for p in dest.iterdir())
    assert names == [f"ring-{date.today().isoformat()}.db.gz", "today.json"]


@needs_zsh
def test_a_failed_integrity_check_copies_nothing(tmp_path):
    proj, dest, env = _backup_project(tmp_path)
    (proj / "ring.db").write_bytes(b"not a database")
    (proj / "today.json").write_text('{"schema": 1}\n')
    r = _backup(proj, env)
    assert r.returncode != 0
    assert not dest.exists()


def test_auto_sync_refreshes_the_phone_copy_after_the_note():
    lines = (HERE / "scripts" / "auto_sync.sh").read_text().splitlines()
    rebuild = max(i for i, ln in enumerate(lines) if ln.strip().startswith(".venv/bin/python mac/build_dashboard.py"))
    assert lines[rebuild + 1].strip().startswith("./scripts/backup_db.sh --today-only || true")


def test_manual_sync_refreshes_the_phone_copy_after_the_dashboard():
    text = (HERE / "scripts" / "ring_sync.sh").read_text()
    assert text.index("mac/build_dashboard.py") < text.index("./scripts/backup_db.sh --today-only")


def test_today_json_is_git_ignored():
    assert "today.json" in (HERE / ".gitignore").read_text().split()


def test_the_swift_tests_read_what_the_mac_writes():
    """The iPhone app's tests decode this synthetic file; it must be what build_dashboard.py writes
    today. If this fails, run: .venv/bin/python tools/make_today_fixture.py"""
    sys.path.insert(0, str(HERE / "tools"))
    import make_today_fixture as M
    assert M.FIXTURE.read_text() == M.fixture_text()


def test_only_the_last_7_calendar_days_are_sent(tmp_path):
    """After a week off, older scores must not show up as 'the last 7 days'. build_data leaves out
    days without data, so a gap looks like this."""
    data = B.build_data(_demo(tmp_path), DAY, link_csv=False, now=datetime.combine(DAY, time(9)))
    data["days"] = [d for d in data["days"] if not ("2026-11-01" <= d["date"] < "2026-11-13")]
    assert len(data["days"]) > B.TODAY_DAYS
    dates = [d["date"] for d in B.today_payload(data)["days"]]
    assert dates == ["2026-11-13"]


@needs_zsh
def test_no_today_backs_up_the_database_only(tmp_path):
    proj, dest, env = _backup_project(tmp_path)
    store.connect(str(proj / "ring.db")).close()
    (proj / "today.json").write_text('{"schema": 1}\n')
    r = _backup(proj, env, "--no-today")
    assert r.returncode == 0, r.stdout + r.stderr
    assert sorted(p.name for p in dest.iterdir()) == [f"ring-{date.today().isoformat()}.db.gz"]


@needs_zsh
def test_repeated_copies_leave_one_valid_file_and_no_temp_files(tmp_path):
    proj, dest, env = _backup_project(tmp_path)
    for i in range(3):
        (proj / "today.json").write_text(json.dumps({"schema": 1, "n": i}) + "\n")
        assert _backup(proj, env, "--today-only").returncode == 0
    assert sorted(p.name for p in dest.iterdir()) == ["today.json"]
    assert json.loads((dest / "today.json").read_text()) == {"schema": 1, "n": 2}


def test_each_copy_uses_its_own_temp_file():
    """A copy that timed out may still be running; it must never write into the next run's file."""
    text = (HERE / "scripts" / "backup_db.sh").read_text()
    assert '.today.json.$$.tmp' in text and "pkill -TERM -P $CP" in text


def test_each_database_copy_uses_its_own_temp_file_and_waits_for_a_busy_database():
    """As for today.json: this run's own temp names and the copy itself stopped on an iCloud timeout; and
    every sqlite3 call waits up to 5 s for a sync that is writing."""
    text = (HERE / "scripts" / "backup_db.sh").read_text()
    assert 'TMP="backups/daily/.ring-$DAY.db.$$.tmp"' in text
    assert 'GZTMP="backups/daily/.ring-$DAY.db.gz.$$.tmp"' in text
    assert 'ITMP="$DEST/.$TARGET_NAME.$$.tmp"' in text
    lines = text.splitlines()
    assert "pkill -TERM -P $CP" in next(ln for ln in lines if 'RES="icloud-timeout"' in ln)
    calls = [ln for ln in lines if "sqlite3 " in ln and not ln.lstrip().startswith("#")
             and "command -v sqlite3" not in ln and "The sqlite3 tool is missing" not in ln]  # the check for the tool
    assert len(calls) == 3 and all('sqlite3 -cmd ".timeout 5000"' in ln for ln in calls)


@needs_zsh
def test_a_busy_database_is_waited_for_not_called_damaged(tmp_path):
    """A sync holding the database for a second made the integrity check say "database is locked", which
    the script took for a damaged database: no backup, and a notification that ring.db failed its check."""
    import sqlite3
    import threading
    proj, dest, env = _backup_project(tmp_path)
    store.connect(str(proj / "ring.db")).close()
    busy = sqlite3.connect(proj / "ring.db", isolation_level=None, check_same_thread=False)
    busy.execute("BEGIN EXCLUSIVE")
    release = threading.Timer(1.5, lambda: busy.execute("ROLLBACK"))
    release.start()
    try:
        r = _backup(proj, env, "--no-today")
    finally:
        release.join()
        busy.close()
    assert r.returncode == 0, r.stdout + r.stderr
    assert "integrity: ok" in r.stdout
    assert sorted(p.name for p in dest.iterdir()) == [f"ring-{date.today().isoformat()}.db.gz"]
    assert not (tmp_path / "stub-bin" / "notified.txt").exists()


@needs_zsh
def test_old_temp_files_of_database_copies_are_cleared(tmp_path):
    proj, dest, env = _backup_project(tmp_path)
    store.connect(str(proj / "ring.db")).close()
    local = proj / "backups" / "daily"
    old = [".ring-2026-01-01.db.111.tmp", ".ring-2026-01-01.db.gz.111.tmp", ".ring-2026-01-01.db.tmp"]   # this script's, from runs that stopped
    others = [".ring-phone-2026-01-01.db.tmp", ".ring-phone-2026-01-01.db.gz.tmp",
              ".ring-2026-01-01.db.icloud", ".ring-2026-01-01.db.gz.icloud"]   # never this script's
    fresh = ".ring-2026-01-02.db.gz.222.tmp"   # a copy that may still be running
    for folder in (local, dest):
        folder.mkdir(parents=True)
        for name in old + others + [fresh]:
            (folder / name).write_bytes(b"x")
            if name != fresh:
                os.utime(folder / name, (0, 0))   # long ago
    r = _backup(proj, env, "--no-today")
    assert r.returncode == 0, r.stdout + r.stderr
    today = f"ring-{date.today().isoformat()}.db.gz"
    for folder in (local, dest):
        assert sorted(p.name for p in folder.iterdir()) == sorted(others + [fresh, today])


@needs_zsh
def test_old_temp_files_of_timed_out_copies_are_cleared(tmp_path):
    proj, dest, env = _backup_project(tmp_path)
    dest.mkdir(parents=True)
    old, new = dest / ".today.json.111.tmp", dest / ".today.json.222.tmp"
    old.write_text("{")
    new.write_text("{")
    os.utime(old, (0, 0))   # long ago
    (proj / "today.json").write_text('{"schema": 1}\n')
    assert _backup(proj, env, "--today-only").returncode == 0
    assert not old.exists() and new.exists()   # a copy that may still be running is left alone
