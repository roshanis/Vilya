# SPDX-License-Identifier: MIT
"""#129: the setup check reads only, and its output holds no readings, names or ids. Synthetic data only."""
import json
import os
import plistlib
from datetime import datetime, timedelta

import doctor
import store

NOW = datetime(2026, 6, 20, 9, 30)
FAKE_RING = "R09_ZZ99"          # a made-up ring name that must never show
FAKE_VALUE = 73.37              # a made-up reading that must never show


def make_home(tmp_path, synced=NOW - timedelta(hours=2), failed_after=False, backups=("2026-06-19", "2026-06-20"),
              icloud="icloud-ok"):
    db = store.connect(str(tmp_path / "ring.db"))
    db.execute("INSERT INTO samples VALUES ('hr', '2026-06-20T03:00', ?)", (FAKE_VALUE,))
    if synced:
        store.record_run(db, synced, "ok", 64, {"ring": FAKE_RING})
    if failed_after:
        store.record_run(db, synced + timedelta(hours=1), "failed", None, {"error": f"{FAKE_RING} not found"})
    db.commit()
    db.close()
    (tmp_path / "backups" / "daily").mkdir(parents=True)
    for day in backups:
        (tmp_path / "backups" / "daily" / f"ring-{day}.db").write_bytes(b"x")
    (tmp_path / "logs").mkdir()
    if icloud:
        (tmp_path / "logs" / "backup-status.txt").write_text(f"2026-06-20 03:10:00 local-ok {icloud}\n")
    (tmp_path / "today.json").write_text(json.dumps({"x": FAKE_VALUE}))
    stamp = (NOW - timedelta(hours=1)).timestamp()
    os.utime(tmp_path / "today.json", (stamp, stamp))
    agents = tmp_path / "agents"
    agents.mkdir()
    _write_job(agents, tmp_path / "RingSync.app")
    return agents


def _write_job(agents, app):
    """A launchd job as autosync_install.sh writes it, starting `app`."""
    with (agents / f"{doctor.AUTOSYNC_LABEL}.plist").open("wb") as f:
        plistlib.dump({"Label": doctor.AUTOSYNC_LABEL, "ProgramArguments": ["/usr/bin/open", "-g", "-W", str(app)]}, f)


def check(tmp_path, agents):
    lines = doctor.run(tmp_path / "ring.db", home=tmp_path, agents=agents, now=NOW)
    return lines, doctor.report(lines)


def test_a_healthy_setup_is_all_good(tmp_path):
    lines, text = check(tmp_path, make_home(tmp_path))
    assert [s for s, _, _ in lines] == ["OK"] * 7, text
    assert text.endswith("All good.")
    assert "last good sync 2 hours ago" in text
    assert "2 daily copies, newest from 2026-06-20" in text


def test_the_output_holds_no_reading_name_or_path(tmp_path):
    _, text = check(tmp_path, make_home(tmp_path, failed_after=True))
    for secret in (FAKE_RING, "73", "64", str(tmp_path), "not found"):
        assert secret not in text
    assert "1 try failed since" in text


def test_a_missing_database_is_a_problem(tmp_path):
    lines = doctor.run(tmp_path / "ring.db", home=tmp_path, agents=tmp_path, now=NOW)
    assert lines[0] == ("PROBLEM", "Database", "ring.db not found next to the scripts")
    assert not (tmp_path / "ring.db").exists()   # it never creates one


def test_a_damaged_database_is_a_problem(tmp_path):
    (tmp_path / "ring.db").write_bytes(b"not a database" * 100)
    lines = doctor.run(tmp_path / "ring.db", home=tmp_path, agents=tmp_path, now=NOW)
    assert lines[0][0] == "PROBLEM" and lines[0][1] == "Database"


def test_an_old_sync_and_old_backups_are_flagged(tmp_path):
    agents = make_home(tmp_path, synced=NOW - timedelta(days=5), backups=("2026-06-10",), icloud="icloud-timeout")
    lines, text = check(tmp_path, agents)
    found = {name: status for status, name, _ in lines}
    assert found["Last sync"] == "PROBLEM" and found["Backups"] == "CHECK" and found["iCloud copy"] == "CHECK"
    assert "last good sync 5 days ago" in text and "timed out" in text


def test_never_synced_and_no_auto_sync(tmp_path):
    make_home(tmp_path, synced=None, backups=())
    lines = doctor.run(tmp_path / "ring.db", home=tmp_path, agents=tmp_path / "none", now=NOW)
    found = {name: status for status, name, _ in lines}
    assert found["Last sync"] == "PROBLEM" and found["Backups"] == "PROBLEM" and found["Auto sync"] == "CHECK"


def test_it_does_not_change_the_database(tmp_path):
    agents = make_home(tmp_path)
    before = (tmp_path / "ring.db").read_bytes()
    check(tmp_path, agents)
    assert (tmp_path / "ring.db").read_bytes() == before


def test_main_exits_1_on_a_problem(tmp_path, capsys):
    assert doctor.main(["--db", str(tmp_path / "missing.db")]) == 1
    assert "PROBLEM" in capsys.readouterr().out


def test_ago_is_rough():
    assert doctor.ago(NOW - timedelta(minutes=1), NOW) == "1 minute ago"
    assert doctor.ago(NOW - timedelta(hours=47), NOW) == "47 hours ago"
    assert doctor.ago(NOW - timedelta(days=3), NOW) == "3 days ago"
    assert doctor.ago(NOW + timedelta(hours=1), NOW) == "0 minutes ago"


def test_gzip_copies_count_and_an_unchanged_day_is_not_late(tmp_path):
    agents = make_home(tmp_path, backups=("2026-06-10",), icloud=None)
    (tmp_path / "backups" / "daily" / "ring-2026-06-15.db.gz").write_bytes(b"x")
    (tmp_path / "backups" / "daily" / ".ring-2026-06-16.db.gz.123.tmp").write_bytes(b"x")   # not a copy
    (tmp_path / "logs" / "backup-status.txt").write_text(
        "2026-06-15 03:10:00 local-ok icloud-ok\n2026-06-20 03:10:00 local-unchanged icloud-unchanged\n")
    lines, text = check(tmp_path, agents)
    backups = next(ln for ln in lines if ln[1] == "Backups")
    assert backups[0] == "OK", text
    assert "2 daily copies, newest from 2026-06-15, unchanged since" in backups[2]
    assert next(ln for ln in lines if ln[1] == "iCloud copy")[:2] == ("OK", "iCloud copy")
    assert "already there" in text


def test_a_backup_run_long_ago_is_late_even_with_gzip_copies(tmp_path):
    agents = make_home(tmp_path, backups=(), icloud=None)
    (tmp_path / "backups" / "daily" / "ring-2026-06-10.db.gz").write_bytes(b"x")
    (tmp_path / "logs" / "backup-status.txt").write_text("2026-06-10 03:10:00 local-ok icloud-ok\n")
    lines, _ = check(tmp_path, agents)
    assert next(ln for ln in lines if ln[1] == "Backups")[0] == "CHECK"


def test_auto_sync_installed_for_another_folder_is_a_problem_without_naming_it(tmp_path):
    """After the project folder was moved, the launchd job still starts the old place's RingSync.app."""
    agents = tmp_path / "agents"
    agents.mkdir()
    _write_job(agents, tmp_path / "old-place" / "RingSync.app")
    [(level, name, text)] = doctor.check_autosync(agents, tmp_path / "new-place")
    assert level == doctor.PROBLEM and "another folder" in text and "autosync_install.sh" in text
    assert "old-place" not in text and "new-place" not in text  # no paths in the output


def test_auto_sync_for_this_folder_is_ok_and_an_unreadable_job_is_a_check(tmp_path):
    agents = tmp_path / "agents"
    agents.mkdir()
    _write_job(agents, tmp_path / "RingSync.app")
    assert doctor.check_autosync(agents, tmp_path) == [(doctor.OK, "Auto sync", "installed")]
    (agents / f"{doctor.AUTOSYNC_LABEL}.plist").write_text("not a plist")
    assert doctor.check_autosync(agents, tmp_path)[0][0] == doctor.CHECK
