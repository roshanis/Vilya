"""Unified CLI entry point for Vilya (Roshi Ring) on macOS.

Wraps the existing scripts under one memorable command without changing or breaking any
individual script:
  ./vilya demo [--open]            build synthetic demo dashboard (no ring needed)
  ./vilya pin                      pin the ring this Mac may sync
  ./vilya sync [args...]           sync ring -> ring.db -> backup -> dashboard
  ./vilya dashboard [args...]      rebuild dashboard.html from ring.db
  ./vilya doctor                   read-only setup check (safe to paste in bug reports)
  ./vilya backup [args...]         run verified gzipped local + iCloud backup
  ./vilya export [args...]         export readings, sleep, battery & scores to CSV
  ./vilya note [args...]           manage morning note settings / status
  ./vilya import-phone <path>      add-only import of a phone backup (.db or .db.gz)
  ./vilya probe [--json]           sanitized environment report (no paths, names, or readings)
  ./vilya settings [NAME VALUE]    show or change the Mac's settings (ring logging, iCloud copy)
"""
from __future__ import annotations

import argparse
import importlib.metadata
import json
import platform
from pathlib import Path
import sqlite3
import subprocess
import sys

MAC = Path(__file__).resolve().parent
HERE = MAC.parent
SCRIPTS = HERE / "scripts"


def _python_bin() -> str:
    venv_py = HERE / ".venv" / "bin" / "python"
    return str(venv_py) if venv_py.exists() else sys.executable


def _run(cmd: list[str]) -> int:
    return subprocess.run(cmd, cwd=HERE).returncode


def _pkg_version(name: str) -> str | None:
    try:
        return importlib.metadata.version(name)
    except importlib.metadata.PackageNotFoundError:
        return None


def probe_report() -> dict:
    """Return a sanitized environment summary safe to paste into a GitHub issue or compatibility report.

    Never reads ring.db, backups, ring-pin.local.json, logs, or home-folder paths.
    """
    return {
        "os": platform.system(),
        "os_release": platform.release(),
        "machine": platform.machine(),
        "python": platform.python_version(),
        "sqlite": sqlite3.sqlite_version,
        "bleak": _pkg_version("bleak"),
    }


def _cmd_demo(args: list[str]) -> int:
    open_after = "--open" in args
    rest = [a for a in args if a != "--open"]
    rc = _run([_python_bin(), str(MAC / "build_dashboard.py"), "--demo", *rest])
    if rc == 0 and open_after and platform.system() == "Darwin":
        _run(["open", str(HERE / "demo-dashboard.html")])
    return rc


def _cmd_sync(args: list[str]) -> int:
    if args:
        return _run([_python_bin(), str(MAC / "ring_sync.py"), *args])
    return _run(["zsh", str(SCRIPTS / "ring_sync.sh")])


def _cmd_pin(args: list[str]) -> int:
    return _run([_python_bin(), str(MAC / "read_connected.py"), "--pin", *args])


def _cmd_dashboard(args: list[str]) -> int:
    return _run([_python_bin(), str(MAC / "build_dashboard.py"), *args])


def _cmd_doctor(args: list[str]) -> int:
    return _run([_python_bin(), str(MAC / "doctor.py"), *args])


def _cmd_backup(args: list[str]) -> int:
    return _run(["zsh", str(SCRIPTS / "backup_db.sh"), *args])


def _cmd_export(args: list[str]) -> int:
    return _run([_python_bin(), str(MAC / "export_csv.py"), *args])


def _cmd_note(args: list[str]) -> int:
    return _run([_python_bin(), str(MAC / "morning_note.py"), *args])


def _cmd_import_phone(args: list[str]) -> int:
    if str(MAC) not in sys.path:
        sys.path.insert(0, str(MAC))
    import import_phone_backup
    return import_phone_backup.main(args)


def _cmd_settings(args: list[str]) -> int:
    if str(MAC) not in sys.path:
        sys.path.insert(0, str(MAC))
    import settings
    return settings.main(args)


def _cmd_probe(args: list[str]) -> int:
    ap = argparse.ArgumentParser(prog="vilya probe", description="Print sanitized environment info.")
    ap.add_argument("--json", dest="as_json", action="store_true", help="Print JSON output")
    parsed = ap.parse_args(args)
    info = probe_report()
    if parsed.as_json:
        print(json.dumps(info, indent=2, sort_keys=True))
    else:
        print("Vilya environment report (sanitized, no personal data or paths):")
        for k, v in info.items():
            print(f"  {k:<12} {v if v is not None else 'not installed'}")
    return 0


COMMANDS = {
    "demo": ("Build synthetic demo dashboard (no ring needed)", _cmd_demo),
    "pin": ("Pin the ring this Mac may sync", _cmd_pin),
    "sync": ("Sync ring history, back up, and update dashboard", _cmd_sync),
    "dashboard": ("Rebuild dashboard.html from ring.db", _cmd_dashboard),
    "doctor": ("Run read-only setup check", _cmd_doctor),
    "backup": ("Create verified gzipped local and iCloud backup", _cmd_backup),
    "export": ("Export readings, sleep, battery, and scores to CSV", _cmd_export),
    "note": ("Manage the morning note", _cmd_note),
    "import-phone": ("Add-only import of a phone backup (.db or .db.gz) into ring.db", _cmd_import_phone),
    "probe": ("Print sanitized environment info for compatibility reports", _cmd_probe),
    "settings": ("Show or change the Mac's settings (ring logging, iCloud copy)", _cmd_settings),
}


def main(argv: list[str] | None = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if not args or args[0] in ("-h", "--help"):
        print("Usage: ./vilya <command> [options]\n\nCommands:")
        for name, (desc, _fn) in COMMANDS.items():
            print(f"  {name:<14} {desc}")
        return 0
    cmd, rest = args[0], args[1:]
    if cmd not in COMMANDS:
        print(f"vilya: unknown command {cmd!r}. Run './vilya --help' for available commands.", file=sys.stderr)
        return 2
    return COMMANDS[cmd][1](rest)


if __name__ == "__main__":
    raise SystemExit(main())
