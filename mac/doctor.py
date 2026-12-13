# SPDX-License-Identifier: MIT
"""Setup check (#129): is the Mac side readable, and when did it last hear from the ring?

    .venv/bin/python mac/doctor.py            # checks ring.db in the project folder
    .venv/bin/python mac/doctor.py --db PATH

It prints one line per check, OK / CHECK / PROBLEM, and exits 1 when any line is a PROBLEM.
It only reads: ring.db is opened read-only, it never talks to the ring, never writes a file
and never changes a setting. Its output holds no readings, no ring name or address, no
error text and no personal paths, so it can be pasted into a bug report as it is.
"""
import argparse
import plistlib
import sqlite3
import sys
from datetime import datetime, timedelta
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
OK, CHECK, PROBLEM = "OK", "CHECK", "PROBLEM"
# The tables every ring.db must have (store.SCHEMA); a missing one means a damaged or foreign file.
NEEDED_TABLES = ("samples", "sleep_sessions", "sleep_stages", "raw_packets", "sync_runs", "battery_log")
SYNC_LATE = timedelta(hours=24)
SYNC_STALE = timedelta(days=3)
BACKUP_LATE = timedelta(days=2)
LAUNCH_AGENTS = Path.home() / "Library" / "LaunchAgents"
AUTOSYNC_LABEL = "local.colmi-ring.autosync"
LAUNCHER_MARK = b"/RingSync.app/Contents/MacOS/RingSync"  # in scripts/ringsync_launcher.c (APP_TAIL)


def ago(then: datetime, now: datetime) -> str:
    """'12 minutes ago', '5 hours ago', '3 days ago': rough on purpose."""
    s = max(0, int((now - then).total_seconds()))
    if s < 3600:
        n, unit = s // 60, "minute"
    elif s < 2 * 86400:
        n, unit = s // 3600, "hour"
    else:
        n, unit = s // 86400, "day"
    return f"{n} {unit}{'' if n == 1 else 's'} ago"


def _when(text):
    try:
        return datetime.fromisoformat(text)
    except (TypeError, ValueError):
        return None


def check_database(path: Path):
    """(lines, open connection or None)."""
    if not path.exists():
        return [(PROBLEM, "Database", "ring.db not found next to the scripts")], None
    try:
        db = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=5)
        result = db.execute("PRAGMA integrity_check").fetchone()[0]
        tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    except sqlite3.Error:
        return [(PROBLEM, "Database", "ring.db could not be opened or read")], None
    if result != "ok":
        return [(PROBLEM, "Database", "ring.db failed its integrity check; restore from a backup")], db
    missing = [t for t in NEEDED_TABLES if t not in tables]
    if missing:
        return [(PROBLEM, "Database", f"ring.db lacks {len(missing)} of its tables")], db
    return [(OK, "Database", "opens, integrity check ok")], db


def check_sync(db, now: datetime):
    """Last good sync (= the last time the Mac reached the ring and stored its history), and whether a
    try after it failed. Counts and times only: never the error text, which can name the ring."""
    runs = db.execute("SELECT synced_at, COALESCE(status, 'ok') FROM sync_runs").fetchall()
    good = [t for t, s in ((_when(a), b) for a, b in runs) if t and s == "ok"]
    if not good:
        return [(PROBLEM, "Last sync", "the Mac has never synced with the ring")]
    last = max(good)
    failed_after = sum(1 for a, s in runs if s != "ok" and (_when(a) or last) > last)
    status = OK if now - last <= SYNC_LATE else CHECK if now - last <= SYNC_STALE else PROBLEM
    line = f"last good sync {ago(last, now)}"
    if failed_after:
        line += f"; {failed_after} {'try' if failed_after == 1 else 'tries'} failed since"
        status = PROBLEM if status == PROBLEM else CHECK
    return [(status, "Last sync", line)]


def check_ring_link(db, now: datetime):
    """The link logger's last row (optional on the Mac): whether macOS last saw the ring connected."""
    try:
        row = db.execute("SELECT ts, linked FROM link_log ORDER BY ts DESC LIMIT 1").fetchone()
    except sqlite3.Error:
        row = None
    if row is None or _when(row[0]) is None:
        return [(OK, "Ring link", "link logger not set up (optional)")]
    state = {1: "connected", 0: "not connected"}.get(row[1], "unknown")
    return [(OK, "Ring link", f"{state} at the last check, {ago(_when(row[0]), now)}")]


def _backup_day(name: str):
    """The day of a dated Mac backup, "ring-YYYY-MM-DD.db.gz" (since 2026-12) or "ring-YYYY-MM-DD.db"."""
    for suffix in (".db.gz", ".db"):
        if name.startswith("ring-") and name.endswith(suffix) and len(name) == 5 + 10 + len(suffix):
            return _when(name[5:-len(suffix)])
    return None


def check_backups(folder: Path, status_log: Path, now: datetime):
    lines = []
    found = [p.name for p in folder.iterdir()] if folder.is_dir() else []
    days = sorted(d for d in (_backup_day(n) for n in found) if d is not None)
    runs = []
    if status_log.is_file():
        runs = [t for t in status_log.read_text(errors="replace").splitlines() if "local-" in t or "icloud-" in t]
    if not days:
        lines.append((PROBLEM, "Backups", "no daily backup found"))
    else:
        # backup_db.sh writes no new copy on a day the database did not change ("local-unchanged" in the
        # status log), so the newest copy can be old while the backup is up to date.
        same = [t for t in runs if "local-unchanged" in t.split()]
        checked = _when(" ".join(same[-1].split()[:2])) if same else None
        fresh = max(d for d in (checked, days[-1]) if d is not None)
        late = now - fresh > BACKUP_LATE
        text = f"{len(days)} daily copies, newest from {days[-1]:%Y-%m-%d}"
        if checked and checked > days[-1] and checked.date() != days[-1].date():
            text += f", unchanged since (checked {ago(checked, now)})"
        elif late:
            text = f"{len(days)} daily copies, newest from {ago(days[-1], now)}"
        lines.append((CHECK if late else OK, "Backups", text))
    last = next((t for t in reversed(runs) if "icloud-" in t), None)
    if last is None:
        lines.append((CHECK, "iCloud copy", "no iCloud copy recorded"))
    else:
        result = next(w for w in last.split() if w.startswith("icloud-"))
        when = _when(" ".join(last.split()[:2]))
        said = {"icloud-ok": "copied", "icloud-unchanged": "already there", "icloud-timeout": "timed out",
                "icloud-failed": "failed"}.get(result, "unknown")
        tail = f", {ago(when, now)}" if when else ""
        if result == "icloud-off":  # turned off on purpose (./vilya settings icloud off): not a problem
            lines.append((OK, "iCloud copy", f"turned off in the settings{tail}"))
        elif result == "icloud-settings-error":  # settings.local.json could not be used: the copy stopped
            lines.append((CHECK, "iCloud copy", f"skipped because the settings file could not be read{tail} "
                                                "(./vilya settings says why)"))
        else:
            lines.append((OK if result in ("icloud-ok", "icloud-unchanged") else CHECK, "iCloud copy",
                          f"last copy {said}{tail}"))
    return lines


def check_phone_summary(path: Path, now: datetime):
    """today.json, the summary the iPhone app can read from iCloud: only its age."""
    if not path.is_file():
        return [(CHECK, "Phone summary", "today.json not made yet")]
    when = datetime.fromtimestamp(path.stat().st_mtime)
    return [(OK if now - when <= SYNC_LATE else CHECK, "Phone summary", f"today.json updated {ago(when, now)}")]


def check_autosync(agents: Path, home: Path | None = None):
    """Installed or not, and whether it starts the morning sync in this folder. Two ways it can't:
    the launchd job starts the RingSync.app of another folder (the project folder was moved), or the app
    is one built before the scripts moved into scripts/, which starts a file that is gone. Prints no path."""
    plist = agents / f"{AUTOSYNC_LABEL}.plist"
    if not plist.is_file():
        return [(CHECK, "Auto sync", "not installed (./scripts/autosync_install.sh)")]
    if home is not None:
        try:
            with plist.open("rb") as f:
                args = plistlib.load(f).get("ProgramArguments") or []
        except (OSError, plistlib.InvalidFileException, ValueError, AttributeError):
            return [(CHECK, "Auto sync", "installed, but its launchd job cannot be read")]
        if not args or Path(str(args[-1])).resolve() != (home / "RingSync.app").resolve():  # /var vs /private/var
            return [(PROBLEM, "Auto sync", "installed for another folder (moved?): run ./scripts/autosync_install.sh "
                     "in this folder")]
        launcher = home / "RingSync.app" / "Contents" / "MacOS" / "RingSync"
        try:
            binary = launcher.read_bytes()
        except OSError:
            binary = None  # no helper app to read: nothing to say about it here
        # Today's launcher finds the script beside itself (no path in it); an older one holds a full path.
        if binary is not None and LAUNCHER_MARK not in binary \
                and str(home / "scripts" / "auto_sync.sh").encode() not in binary:
            return [(PROBLEM, "Auto sync", "the helper app points at an old place, so the morning sync does nothing "
                                           "(./scripts/autosync_install.sh --rebuild-app)")]
    return [(OK, "Auto sync", "installed")]


def run(db_path: Path, home: Path = HERE, agents: Path = LAUNCH_AGENTS, now: datetime | None = None):
    """Every check's (status, name, detail), in order."""
    now = now or datetime.now()
    lines, db = check_database(db_path)
    if db is not None and lines[0][0] == OK:
        try:
            lines += check_sync(db, now) + check_ring_link(db, now)
        except sqlite3.Error:
            lines.append((PROBLEM, "Last sync", "sync history could not be read"))
    if db is not None:
        db.close()
    lines += check_backups(home / "backups" / "daily", home / "logs" / "backup-status.txt", now)
    lines += check_phone_summary(home / "today.json", now)
    lines += check_autosync(agents, home)
    return lines


def report(lines) -> str:
    out = [f"{status:<8} {name}: {detail}" for status, name, detail in lines]
    problems = sum(1 for s, _, _ in lines if s == PROBLEM)
    checks = sum(1 for s, _, _ in lines if s == CHECK)
    out.append("All good." if not problems and not checks else
               f"{problems} problem{'s' * (problems != 1)}, {checks} to check.")
    return "\n".join(out)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Check the Mac setup without showing any health data.")
    ap.add_argument("--db", default=str(HERE / "ring.db"))
    a = ap.parse_args(argv)
    lines = run(Path(a.db))
    print("Roshi Ring setup check (no readings, names or ids)")
    print(report(lines))
    return 1 if any(s == PROBLEM for s, _, _ in lines) else 0


if __name__ == "__main__":
    sys.exit(main())
