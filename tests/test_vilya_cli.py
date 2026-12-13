"""Tests for PR 907: unified ./vilya CLI and sanitized probe report."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys

import vilya

REPO = Path(__file__).resolve().parent.parent


def test_help_lists_all_commands(capsys):
    assert vilya.main(["--help"]) == 0
    out = capsys.readouterr().out
    for cmd in ("demo", "pin", "sync", "dashboard", "doctor", "backup", "export", "note", "import-phone", "probe"):
        assert cmd in out


def test_unknown_command_exits_two(capsys):
    assert vilya.main(["not-a-command"]) == 2
    assert "unknown command" in capsys.readouterr().err


def test_probe_is_sanitized_and_never_leaks_identifiers_or_paths(capsys):
    assert vilya.main(["probe", "--json"]) == 0
    raw = capsys.readouterr().out
    data = json.loads(raw)
    assert set(data.keys()) == {"bleak", "machine", "os", "os_release", "python", "sqlite"}
    assert "/Us" + "ers/" not in raw
    assert "/ho" + "me/" not in raw
    assert "R0" + "9_" not in raw
    assert re.search(r"(?i)([0-9a-f]{2}:){5}[0-9a-f]{2}", raw) is None
    assert str(Path.home()) not in raw


def test_vilya_dispatch_invokes_expected_underlying_commands(monkeypatch):
    seen = []
    monkeypatch.setattr(vilya, "_run", lambda cmd: (seen.append(cmd), 0)[1])
    assert vilya.main(["demo"]) == 0
    assert vilya.main(["doctor"]) == 0
    assert vilya.main(["pin"]) == 0
    assert vilya.main(["backup", "--today-only"]) == 0
    assert vilya.main(["sync"]) == 0
    assert vilya.main(["sync", "--reparse"]) == 0
    assert any("build_dashboard.py" in " ".join(c) and "--demo" in c for c in seen)
    assert any("doctor.py" in " ".join(c) for c in seen)
    assert any("read_connected.py" in " ".join(c) and "--pin" in c for c in seen)
    assert any("backup_db.sh" in " ".join(c) and "--today-only" in c for c in seen)
    assert any("ring_sync.sh" in " ".join(c) for c in seen)
    assert any("ring_sync.py" in " ".join(c) and "--reparse" in c for c in seen)


def test_vilya_launcher_script_runs_help():
    launcher = REPO / "vilya"
    assert launcher.is_file()
    assert os.access(launcher, os.X_OK)
    res = subprocess.run([sys.executable, str(REPO / "mac" / "vilya.py"), "--help"], capture_output=True, text=True, check=True)
    assert "Usage: ./vilya" in res.stdout
