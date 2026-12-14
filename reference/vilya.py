"""Command line for the Mac side of Vilya (Roshi Ring).

The iPhone app is the product; on a Mac only the spare manual sync and a few tools are left
(AGENTS.md):
  ./vilya pin                      pin the ring this Mac may sync
  ./vilya sync [args...]           sync ring -> ring.db -> verified local backup
  ./vilya backup                   verified gzipped local backup of ring.db
  ./vilya settings [NAME VALUE]    show or change the ring logging settings the Mac sync writes
  ./vilya probe [--json]           sanitized environment report (no paths, names, or readings)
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


def _cmd_sync(args: list[str]) -> int:
    if args:
        return _run([_python_bin(), str(MAC / "ring_sync.py"), *args])
    return _run(["zsh", str(SCRIPTS / "ring_sync.sh")])


def _cmd_pin(args: list[str]) -> int:
    return _run([_python_bin(), str(MAC / "read_connected.py"), "--pin", *args])


def _cmd_backup(args: list[str]) -> int:
    return _run(["zsh", str(SCRIPTS / "backup_db.sh"), *args])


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
    "pin": ("Pin the ring this Mac may sync", _cmd_pin),
    "sync": ("Sync ring history, then make a verified local backup", _cmd_sync),
    "backup": ("Make a verified gzipped local backup of ring.db", _cmd_backup),
    "probe": ("Print sanitized environment info for compatibility reports", _cmd_probe),
    "settings": ("Show or change the ring logging settings the Mac sync writes", _cmd_settings),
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
