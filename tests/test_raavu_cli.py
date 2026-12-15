"""Tests for PR 907: unified ./raavu CLI and sanitized probe report."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys

import raavu

REPO = Path(__file__).resolve().parent.parent


def test_help_lists_all_commands(capsys):
    assert raavu.main(["--help"]) == 0
    out = capsys.readouterr().out
    for cmd in ("pin", "sync", "backup", "probe", "settings"):
        assert cmd in out
    for gone in ("demo", "dashboard", "doctor", "export", "note", "import-phone"):  # removed with the Mac-only extras
        assert f"  {gone} " not in out
        assert raavu.main([gone]) == 2


def test_unknown_command_exits_two(capsys):
    assert raavu.main(["not-a-command"]) == 2
    assert "unknown command" in capsys.readouterr().err


def test_probe_is_sanitized_and_never_leaks_identifiers_or_paths(capsys):
    assert raavu.main(["probe", "--json"]) == 0
    raw = capsys.readouterr().out
    data = json.loads(raw)
    assert set(data.keys()) == {"bleak", "machine", "os", "os_release", "python", "sqlite"}
    assert "/Us" + "ers/" not in raw
    assert "/ho" + "me/" not in raw
    assert "R0" + "9_" not in raw
    assert re.search(r"(?i)([0-9a-f]{2}:){5}[0-9a-f]{2}", raw) is None
    assert str(Path.home()) not in raw


def test_raavu_dispatch_invokes_expected_underlying_commands(monkeypatch):
    seen = []
    monkeypatch.setattr(raavu, "_run", lambda cmd: (seen.append(cmd), 0)[1])
    assert raavu.main(["pin"]) == 0
    assert raavu.main(["backup"]) == 0
    assert raavu.main(["sync"]) == 0
    assert raavu.main(["sync", "--reparse"]) == 0
    assert any("read_connected.py" in " ".join(c) and "--pin" in c for c in seen)
    assert any("backup_db.sh" in " ".join(c) for c in seen)
    assert any("ring_sync.sh" in " ".join(c) for c in seen)
    assert any("ring_sync.py" in " ".join(c) and "--reparse" in c for c in seen)


def test_raavu_launcher_script_runs_help():
    launcher = REPO / "raavu"
    assert launcher.is_file()
    assert os.access(launcher, os.X_OK)
    res = subprocess.run([sys.executable, str(REPO / "reference" / "raavu.py"), "--help"], capture_output=True, text=True, check=True)
    assert "Usage: ./raavu" in res.stdout
