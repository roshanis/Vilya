import os
import sys
import types

import pytest

# A value unique to this test run, put into the sleep times of test children, so that a check for
# leftover children never mistakes those of another run started at the same time.
RUN_MARK = str(os.getpid())


def _install_corebluetooth_standin() -> None:
    """read_connected.py does `from CoreBluetooth import CBUUID` at import time.
    CoreBluetooth (pyobjc) exists only on macOS. When it cannot be imported, put a
    minimal stand-in into sys.modules so the pure-Python parts of read_connected
    can be tested on Linux. On macOS the real framework is imported and used."""
    try:
        import CoreBluetooth  # noqa: F401
    except ImportError:
        pass
    else:
        return

    standin = types.ModuleType("CoreBluetooth")
    standin.__doc__ = "Test stand-in for CoreBluetooth (installed by tests/conftest.py)."
    standin.IS_TEST_STANDIN = True

    class CBUUID:
        """Name imported by read_connected; no test calls it."""

    standin.CBUUID = CBUUID
    sys.modules["CoreBluetooth"] = standin


# Runs when pytest loads this file, before any test module imports read_connected.
_install_corebluetooth_standin()


@pytest.fixture(autouse=True)
def _private_tx_log(tmp_path, monkeypatch):
    """Tests must never write to the real logs/ring-tx.log."""
    import ring_guard
    monkeypatch.setattr(ring_guard, "LOG", tmp_path / "ring-tx.log")


@pytest.fixture(autouse=True)
def _no_real_mac_settings_or_clock_note(tmp_path, monkeypatch):
    """Tests must never read the real settings.local.json or write the real .ring-clock.local.json."""
    import ring_sync
    import settings
    monkeypatch.setattr(settings, "SETTINGS_FILE", tmp_path / "settings.local.json")
    monkeypatch.setattr(ring_sync, "CLOCK_FILE", tmp_path / ".ring-clock.local.json")


@pytest.fixture(autouse=True)
def _no_real_link_log(tmp_path, monkeypatch):
    """Tests must never read the real link logger CSV in ~/Library."""
    import store
    monkeypatch.setattr(store, "LINK_CSV", tmp_path / "no-link-log.csv")


@pytest.fixture(autouse=True)
def _no_real_battery_history(tmp_path, monkeypatch):
    """Tests must never read the real archive/battery-history.json."""
    import store
    monkeypatch.setattr(store, "LOG_BATTERY_FILE", tmp_path / "no-battery-history.json")


@pytest.fixture(autouse=True)
def _no_real_morning_note(tmp_path, monkeypatch):
    """Tests must never find the real claude program, use the shared working folder,
    read the real switch, post a notification or open RingSync.app."""
    import morning_note
    import note_ai
    monkeypatch.setattr(note_ai, "CANDIDATES", [])
    monkeypatch.setattr(note_ai, "WORKDIR", tmp_path / "note-workdir")
    monkeypatch.setattr(morning_note, "SETTINGS_FILE", tmp_path / "morning-note.local.json")
    monkeypatch.setattr(morning_note, "SELFTEST_FILE", tmp_path / "note-selftest.json")
    monkeypatch.setattr(morning_note, "CLEAN_SYNC_FILE", tmp_path / "last-clean-autosync.txt")
    monkeypatch.setattr(morning_note, "OSASCRIPT", tmp_path / "no-osascript")
    monkeypatch.setattr(morning_note, "OPEN", tmp_path / "no-open")
    monkeypatch.setattr(morning_note, "APP", tmp_path / "no-RingSync.app")
    monkeypatch.setattr(morning_note, "DB", tmp_path / "no-ring.db")


@pytest.fixture
def fake_claude(tmp_path):
    """A factory: fake_claude(mode, text=None, delay=0, db=None, day=None) installs
    tests/fake_claude.py as tmp_path/bin/claude and returns its path. Pass that path as
    settings["claude_path"]. fake_claude.calls() returns one dict per invocation, with
    the signals it received under "signals"."""
    import json
    from pathlib import Path

    bin_dir = tmp_path / "bin"
    exe = bin_dir / "claude"

    def make(mode, text=None, delay=0, db=None, day=None):
        bin_dir.mkdir(exist_ok=True)
        source = (Path(__file__).parent / "fake_claude.py").read_text(encoding="utf-8")
        body = source.split("\n", 1)[1]
        exe.write_text(f"#!{sys.executable}\n{body}", encoding="utf-8")
        exe.chmod(0o755)
        config = {"mode": mode, "text": text, "delay": delay, "db": str(db) if db else None, "day": day,
                  "mark": RUN_MARK}
        (bin_dir / "fake_claude.json").write_text(json.dumps(config), encoding="utf-8")
        return exe

    def calls():
        log = bin_dir / "calls.jsonl"
        sig_log = bin_dir / "signals.jsonl"
        records = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
        sigs = [json.loads(line) for line in sig_log.read_text().splitlines()] if sig_log.exists() else []
        for r in records:
            r["signals"] = [s["signal"] for s in sigs if s["pid"] == r["pid"]]
        return records

    make.calls = calls
    make.bin = bin_dir
    return make
