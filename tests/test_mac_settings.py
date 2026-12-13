"""The Mac's settings file (settings.local.json) and ./vilya settings: the ring's logging profile and
the iCloud Drive copy of the backups, changed without editing code."""
import asyncio
import json
import os
import shutil
import sqlite3
import subprocess
from datetime import datetime
from pathlib import Path

import pytest

import doctor
import read_connected
import ring_sync as S
import settings
import vilya
from ring_standin import RingStandIn

HERE = Path(__file__).resolve().parent.parent
needs_zsh = pytest.mark.skipif(not (shutil.which("zsh") and shutil.which("sqlite3")),
                               reason="zsh and sqlite3 are needed (both are on macOS)")


@pytest.fixture
def cfg(tmp_path, monkeypatch):
    path = tmp_path / "settings.local.json"
    monkeypatch.setattr(settings, "SETTINGS_FILE", path)
    return path


# ---------- the names and limits match the Bluetooth code ----------
def test_setting_names_and_intervals_match_read_connected():
    assert settings.LOGGING_NAMES == tuple(read_connected.PREFS)
    assert list(settings.HR_INTERVALS_OK) == list(read_connected.HR_INTERVALS_OK)
    assert settings.DEFAULT_LOGGING["heart_rate"]["interval_min"] == read_connected.HR_INTERVAL_MIN


def test_settings_file_is_ignored_by_git():
    out = subprocess.run(["git", "check-ignore", "-q", "settings.local.json"], cwd=HERE)
    assert out.returncode == 0


# ---------- no file: the defaults ----------
def test_without_a_file_the_defaults_are_used(cfg):
    assert settings.logging_profile() == settings.DEFAULT_LOGGING
    assert settings.icloud_backup() is True
    assert "defaults" in settings.show()


# ---------- ./vilya settings NAME VALUE ----------
def test_heart_rate_minutes_on_and_off(cfg):
    assert vilya.main(["settings", "heart-rate", "15"]) == 0
    assert settings.logging_profile()["heart_rate"] == {"enabled": True, "interval_min": 15}
    assert vilya.main(["settings", "heart-rate", "off"]) == 0
    assert settings.logging_profile()["heart_rate"] == {"enabled": False, "interval_min": 15}
    assert vilya.main(["settings", "heart-rate", "on"]) == 0
    assert settings.logging_profile()["heart_rate"] == {"enabled": True, "interval_min": 15}


def test_other_settings_take_on_and_off_and_keep_the_rest(cfg):
    assert settings.main(["spo2", "off"]) == 0
    assert settings.main(["STRESS", "OFF"]) == 0
    profile = settings.logging_profile()
    assert profile["spo2"] == {"enabled": False} and profile["stress"] == {"enabled": False}
    assert profile["hrv"] == {"enabled": True} and profile["heart_rate"]["interval_min"] == 30


@pytest.mark.parametrize("args, said", [
    (["heart-rate", "7"], "5, 10, ... 60"),
    (["heart-rate", "90"], "5, 10, ... 60"),
    (["heart-rate", "fast"], "5, 10, ... 60"),
    (["spo2", "15"], "on or off"),
    (["icloud", "maybe"], "on or off"),
    (["steps", "on"], "is not a setting"),
])
def test_wrong_values_are_refused_and_nothing_is_written(cfg, capsys, args, said):
    assert settings.main(args) == settings.BROKEN
    assert said in capsys.readouterr().err
    assert not cfg.exists()


def test_icloud_off_and_on(cfg, capsys):
    assert settings.main(["icloud", "off"]) == 0
    assert settings.icloud_backup() is False and settings.main(["icloud-check"]) == settings.ICLOUD_OFF
    assert settings.main(["icloud", "on"]) == 0
    assert settings.main(["icloud-check"]) == settings.ICLOUD_ON


def test_reset_goes_back_to_the_defaults(cfg):
    settings.main(["spo2", "off"])
    settings.main(["icloud", "off"])
    assert settings.main(["reset"]) == 0
    assert settings.logging_profile() == settings.DEFAULT_LOGGING and settings.icloud_backup() is True


def test_show_lists_every_setting(cfg, capsys):
    settings.main(["heart-rate", "20"])
    capsys.readouterr()
    assert vilya.main(["settings"]) == 0
    out = capsys.readouterr().out
    assert "every 20 minutes" in out and "icloud" in out and "settings.local.json" in out
    for typed in ("heart-rate", "spo2", "stress", "hrv", "temperature"):
        assert typed in out


def test_settings_is_listed_in_vilya_help(capsys):
    vilya.main(["--help"])
    assert "settings" in capsys.readouterr().out


# ---------- a broken file is reported, never guessed at or overwritten ----------
@pytest.mark.parametrize("text, said", [
    ("{not json", "not valid JSON"),
    ("[1, 2]", "does not hold settings"),
    ('{"schema": 2}', "not 1"),
    ('{"colour": "red"}', "is not a setting"),
    ('{"icloud_backup": "no"}', "must be true or false"),
    ('{"logging": {"heart_rate": {"enabled": true, "interval_min": 7}}}', "5, 10, ... 60"),
    ('{"logging": {"spo2": {"enabled": true, "interval_min": 30}}}', "only for heart_rate"),
])
def test_a_broken_file_is_reported(cfg, capsys, text, said):
    cfg.write_text(text)
    with pytest.raises(settings.SettingsProblem, match=r".*"):
        settings.read_file()
    assert settings.main(["icloud-check"]) == settings.BROKEN
    assert said in capsys.readouterr().err
    assert settings.main(["spo2", "off"]) == settings.BROKEN  # a change never overwrites a broken file
    assert cfg.read_text() == text


# ---------- the sync uses the file ----------
def test_the_sync_writes_the_settings_from_the_file(cfg, tmp_path, monkeypatch, capsys):
    settings.main(["heart-rate", "15"])
    monkeypatch.setattr(S, "HERE", tmp_path)
    ring = RingStandIn(enabled=True, interval_min=30)
    asyncio.run(S.keep_profile(None, ring, datetime(2026, 3, 14, 8, 0, 5)))
    assert (0x16, [0x02, 0x01, 15]) in ring.sent
    assert "verified" in capsys.readouterr().out


def test_a_broken_file_leaves_the_ring_alone(cfg, tmp_path, monkeypatch, capsys):
    cfg.write_text("{not json")
    monkeypatch.setattr(S, "HERE", tmp_path)
    ring = RingStandIn(enabled=False, interval_min=10)
    asyncio.run(S.keep_profile(None, ring, datetime(2026, 3, 14, 8, 0, 5)))
    assert ring.sent == []
    out = capsys.readouterr().out
    assert "not valid JSON" in out and "left as they are" in out


# ---------- backup_db.sh follows the iCloud switch ----------
def _project(tmp_path, settings_text=None):
    proj = tmp_path / "proj"
    (proj / "mac").mkdir(parents=True)
    shutil.copy(HERE / "scripts" / "backup_db.sh", proj / "backup_db.sh")
    shutil.copy(HERE / "mac" / "settings.py", proj / "mac" / "settings.py")
    if settings_text is not None:
        (proj / "settings.local.json").write_text(settings_text)
    db = sqlite3.connect(proj / "ring.db")
    db.execute("CREATE TABLE t (x)")
    db.execute("INSERT INTO t VALUES (1)")
    db.commit()
    db.close()
    (proj / "today.json").write_text("{}")
    cloud = tmp_path / "cloud"
    cloud.mkdir()
    stubs = tmp_path / "stub-bin"
    stubs.mkdir()
    (stubs / "osascript").write_text("#!/bin/sh\nexit 0\n")
    (stubs / "osascript").chmod(0o755)
    env = {**os.environ, "RING_ICLOUD_DIR": str(cloud), "HOME": str(tmp_path),
           "PATH": str(stubs) + os.pathsep + os.environ.get("PATH", "")}
    r = subprocess.run([shutil.which("zsh"), str(proj / "backup_db.sh")], cwd=proj, env=env,
                       capture_output=True, text=True, timeout=60)
    return proj, cloud / "Colmi Ring Backups", r


@needs_zsh
def test_backup_copies_to_icloud_by_default(tmp_path):
    proj, dest, r = _project(tmp_path)
    assert r.returncode == 0, r.stdout + r.stderr
    assert list(dest.glob("ring-*.db.gz")) and (dest / "today.json").exists()


@needs_zsh
def test_backup_with_icloud_off_stays_on_the_mac(tmp_path):
    proj, dest, r = _project(tmp_path, '{"icloud_backup": false}')
    assert r.returncode == 0, r.stdout + r.stderr
    assert list((proj / "backups" / "daily").glob("ring-*.db.gz"))  # the local copy is still made
    assert not dest.exists()  # nothing at all in iCloud Drive, not even today.json
    assert "turned off" in r.stdout
    assert "icloud-off" in (proj / "logs" / "backup-status.txt").read_text()


@needs_zsh
def test_backup_with_a_broken_settings_file_skips_icloud_and_says_why(tmp_path):
    proj, dest, r = _project(tmp_path, "{not json")
    assert r.returncode == 0, r.stdout + r.stderr
    assert list((proj / "backups" / "daily").glob("ring-*.db.gz"))
    assert not dest.exists()
    assert "could not be read" in r.stdout and "not valid JSON" in r.stdout


def test_doctor_calls_icloud_off_ok(tmp_path):
    log = tmp_path / "backup-status.txt"
    log.write_text("2026-03-14 08:01:00 local-ok icloud-off\n")
    folder = tmp_path / "daily"
    folder.mkdir()
    (folder / "ring-2026-03-14.db.gz").write_bytes(b"x")
    lines = doctor.check_backups(folder, log, datetime(2026, 3, 14, 9, 0))
    assert any(level == doctor.OK and what == "iCloud copy" and "turned off" in text for level, what, text in lines)
