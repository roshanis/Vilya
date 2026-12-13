"""Import a Roshi Ring iPhone backup (ring-phone-YYYY-MM-DD.db.gz or .db) into the Mac's ring.db.

Follows the same add-only rules as RingStore's HistoryImport and tools/make_import_golden.py:
- The backup is never modified. Compressed .db.gz backups are decompressed into a private temporary
  file that is deleted before returning.
- The backup must pass PRAGMA integrity_check and hold the required ring tables and columns.
- Files are keyed in `phone_imports` by SHA-256 of the backup file as given, so importing the same
  file again adds nothing.
- Existing Mac rows are never overwritten or deleted (runs inside store.no_deletes in a single
  transaction); conflicts are counted and the Mac's row is kept.

Usage:
  .venv/bin/python mac/import_phone_backup.py /path/to/ring-phone-2026-11-19.db.gz
  .venv/bin/python mac/import_phone_backup.py /path/to/PhoneBackupsFolder --dry-run
"""
from __future__ import annotations

import argparse
from datetime import datetime
import gzip
import hashlib
import json
from pathlib import Path
import re
import sqlite3
import tempfile
from urllib.parse import quote

import store

HERE = Path(__file__).resolve().parent.parent
DEFAULT_DB = HERE / "ring.db"
PHONE_BACKUP_KIND = "phone-backup"

PHONE_IMPORTS_DDL = """CREATE TABLE IF NOT EXISTS phone_imports (
  sha256 TEXT PRIMARY KEY,
  imported_at TEXT NOT NULL,
  kind TEXT NOT NULL,
  source_name TEXT NOT NULL,
  counts TEXT NOT NULL
);"""

TABLES = [
    "samples",
    "sleep_sessions",
    "sleep_stages",
    "raw_packets",
    "sync_runs",
    "battery_log",
    "link_log",
    "morning_notes",
]

REQUIRED = {
    "samples": ["kind", "ts", "value"],
    "sleep_sessions": ["start", "end", "wake_day"],
    "sleep_stages": ["session", "ts", "stage", "minutes"],
    "raw_packets": ["id", "synced_at", "label", "hex"],
    "sync_runs": ["synced_at", "battery", "notes"],
}

OPTIONAL = {
    "battery_log": ["ts", "percent", "charging", "source"],
    "link_log": ["ts", "linked"],
    "morning_notes": list(store.NOTE_COLUMNS),
}

_PHONE_BACKUP_RE = re.compile(r"^ring-phone-(\d{4}-\d{2}-\d{2})\.db(\.gz)?$")
_SAFE_KIND_RE = re.compile(r"^[a-z0-9_]+$")
# Hard cap on decompressed .db.gz backup size when importing (guards against gzip bombs filling disk).
MAX_DECOMPRESSED_BYTES = 4 * 1024 * 1024 * 1024


def _format_limit(limit_bytes: int) -> str:
    gib = 1024 * 1024 * 1024
    if limit_bytes >= gib and limit_bytes % gib == 0:
        return f"{limit_bytes // gib} GiB"
    return f"{max(1, limit_bytes // (1024 * 1024))} MiB"


class ImportErrorRefused(Exception):
    """Raised when a backup file cannot be imported; nothing is written to ring.db."""

    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


def find_newest_phone_backup(folder: Path) -> Path | None:
    """Return the newest downloaded phone backup in `folder`, preferring .db.gz over .db on the same day."""
    matches: list[tuple[str, int, Path]] = []
    for entry in folder.iterdir():
        if not entry.is_file():
            continue
        m = _PHONE_BACKUP_RE.match(entry.name)
        if not m:
            continue
        day_iso, gz = m.group(1), m.group(2)
        try:
            datetime.strptime(day_iso, "%Y-%m-%d")
        except ValueError:
            continue
        matches.append((day_iso, 1 if gz else 0, entry))
    if not matches:
        return None
    matches.sort(key=lambda item: (item[0], item[1], item[2].name))
    return matches[-1][2]


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


LOCKED_MAGIC = b"RRBK"  # RingStore PhoneBackupLock: a backup locked with the phone's iCloud Keychain key


def _is_locked_file(path: Path) -> bool:
    try:
        with path.open("rb") as fh:
            return fh.read(4) == LOCKED_MAGIC
    except OSError:
        return False


def _is_gzip_file(path: Path) -> bool:
    try:
        with path.open("rb") as fh:
            return fh.read(2) == b"\x1f\x8b"
    except OSError:
        return False


def _open_read_only(path: Path) -> sqlite3.Connection:
    uri = "file:" + quote(str(path.resolve())) + "?mode=ro&immutable=1"
    try:
        return sqlite3.connect(uri, uri=True)
    except sqlite3.Error as exc:
        raise ImportErrorRefused("cannot_read", f"Cannot open backup: {exc}") from exc


def _check_source(src: sqlite3.Connection) -> dict[str, list[str] | None]:
    try:
        first = src.execute("PRAGMA integrity_check").fetchone()[0]
        if first != "ok":
            raise ImportErrorRefused("damaged", f"Backup failed integrity check: {first}")
        found: dict[str, list[str] | None] = {}
        for table in TABLES:
            cols = [r[0] for r in src.execute("SELECT name FROM pragma_table_info(?)", (table,)).fetchall()]
            found[table] = cols or None
    except sqlite3.DatabaseError as exc:
        code = getattr(exc, "sqlite_errorcode", 0) & 0xFF
        if code == 26:
            raise ImportErrorRefused("not_sqlite", "File is not an SQLite database.") from exc
        raise ImportErrorRefused("damaged", f"Backup is damaged: {exc}") from exc

    missing: list[str] = []
    for table, needed in {**REQUIRED, **OPTIONAL}.items():
        cols = found[table]
        if cols is None:
            if table in REQUIRED:
                missing.append(table)
            continue
        missing.extend(f"{table}.{col}" for col in needed if col not in cols)
    if missing:
        raise ImportErrorRefused("not_ring_database", f"Not a ring database (missing: {', '.join(missing)}).")
    return found


def _empty_counts() -> dict[str, int]:
    return {"source": 0, "added": 0, "present": 0, "conflicts": 0, "skipped": 0}


def _canonical_raw(value):
    if isinstance(value, (bytes, bytearray)):
        return bytes(value)
    if isinstance(value, str):
        try:
            return bytes.fromhex(value)
        except ValueError:
            return value
    return value


def _raw_groups(rows) -> list[tuple[str, str, list]]:
    groups: list[tuple[str, str, list]] = []
    last_key = None
    for synced_at, label, hexval, batch in rows:
        key = (batch if batch is not None else ("legacy",), synced_at, label)
        if not groups or key != last_key:
            groups.append((synced_at, label, []))
            last_key = key
        groups[-1][2].append(_canonical_raw(hexval))
    return groups


def _merge_keyed(db, counts, key, values, same_sql, insert_sql, row):
    counts["source"] += 1
    if any(v is None for v in key):
        counts["skipped"] += 1
        return
    got = db.execute(same_sql, (*values, *key)).fetchone()
    if got is None:
        db.execute(insert_sql, row)
        counts["added"] += 1
    elif got[0]:
        counts["present"] += 1
    else:
        counts["conflicts"] += 1


def _merge_tables(
    db: sqlite3.Connection, src: sqlite3.Connection, cols: dict[str, list[str] | None]
) -> tuple[dict, dict[str, int]]:
    out = {t: _empty_counts() for t in TABLES}
    skipped_reasons: dict[str, int] = {}

    def _note_skip(reason: str) -> None:
        skipped_reasons[reason] = skipped_reasons.get(reason, 0) + 1

    # samples
    c = out["samples"]
    for kind, ts, value in src.execute("SELECT kind, ts, value FROM samples ORDER BY kind, ts"):
        if not isinstance(kind, str) or not _SAFE_KIND_RE.fullmatch(kind):
            c["source"] += 1
            c["skipped"] += 1
            _note_skip("samples row with invalid kind")
            continue
        _merge_keyed(
            db, c, (kind, ts), (value,),
            "SELECT value IS ? FROM samples WHERE kind=? AND ts=?",
            "INSERT INTO samples (kind, ts, value) VALUES (?,?,?)",
            (kind, ts, value),
        )

    # sleep_sessions (overlap-safe)
    c = out["sleep_sessions"]
    added_nights, source_nights = set(), set()
    for start, end, wake_day in src.execute("SELECT start, end, wake_day FROM sleep_sessions ORDER BY start"):
        c["source"] += 1
        if start is None:
            c["skipped"] += 1
            continue
        source_nights.add(start)
        same = db.execute(
            "SELECT end IS ? AND wake_day IS ? FROM sleep_sessions WHERE start=?",
            (end, wake_day, start),
        ).fetchone()
        if same is not None:
            c["present" if same[0] else "conflicts"] += 1
        elif db.execute(
            "SELECT COUNT(*) FROM sleep_sessions WHERE start < ? AND end > ?",
            (end, start),
        ).fetchone()[0]:
            c["conflicts"] += 1
        else:
            db.execute("INSERT INTO sleep_sessions (start, end, wake_day) VALUES (?,?,?)", (start, end, wake_day))
            added_nights.add(start)
            c["added"] += 1

    # sleep_stages
    c = out["sleep_stages"]
    for session, ts, stage, minutes in src.execute(
        "SELECT session, ts, stage, minutes FROM sleep_stages ORDER BY session, ts, rowid"
    ):
        c["source"] += 1
        if session is None or ts is None:
            c["skipped"] += 1
            continue
        same = db.execute(
            "SELECT stage IS ? AND minutes IS ? FROM sleep_stages WHERE session=? AND ts=?",
            (stage, minutes, session, ts),
        ).fetchone()
        if same is not None:
            c["present" if same[0] else "conflicts"] += 1
        elif session in added_nights:
            db.execute(
                "INSERT INTO sleep_stages (session, ts, stage, minutes) VALUES (?,?,?,?)",
                (session, ts, stage, minutes),
            )
            c["added"] += 1
        elif session in source_nights:
            c["conflicts"] += 1
        else:
            c["skipped"] += 1

    # raw_packets
    c = out["raw_packets"]
    have: dict[tuple, int] = {}
    for synced_at, label, pkts in _raw_groups(
        db.execute("SELECT synced_at, label, hex, batch FROM raw_packets ORDER BY id").fetchall()
    ):
        k = (synced_at, label, tuple(pkts))
        have[k] = have.get(k, 0) + 1
    src_raw_sql = (
        "SELECT synced_at, label, hex, batch FROM raw_packets ORDER BY id"
        if cols["raw_packets"] and "batch" in cols["raw_packets"]
        else "SELECT synced_at, label, hex, NULL FROM raw_packets ORDER BY id"
    )
    next_batch = db.execute("SELECT COALESCE(MAX(batch), 0) + 1 FROM raw_packets").fetchone()[0]
    to_insert = []
    for synced_at, label, pkts in _raw_groups(src.execute(src_raw_sql).fetchall()):
        c["source"] += len(pkts)
        k = (synced_at, label, tuple(pkts))
        if have.get(k, 0) > 0:
            have[k] -= 1
            c["present"] += len(pkts)
            continue
        for p in pkts:
            to_insert.append((synced_at, label, p, next_batch))
        next_batch += 1
        c["added"] += len(pkts)
    if to_insert:
        db.executemany("INSERT INTO raw_packets (synced_at, label, hex, batch) VALUES (?,?,?,?)", to_insert)

    # sync_runs
    c = out["sync_runs"]
    runs_sql = (
        "SELECT synced_at, battery, notes, status FROM sync_runs ORDER BY synced_at"
        if cols["sync_runs"] and "status" in cols["sync_runs"]
        else "SELECT synced_at, battery, notes, 'ok' FROM sync_runs ORDER BY synced_at"
    )
    for row in src.execute(runs_sql):
        _merge_keyed(
            db, c, (row[0],), row[1:],
            "SELECT battery IS ? AND notes IS ? AND status IS ? FROM sync_runs WHERE synced_at=?",
            "INSERT INTO sync_runs (synced_at, battery, notes, status) VALUES (?,?,?,?)",
            row,
        )

    # battery_log
    if cols["battery_log"]:
        c = out["battery_log"]
        for row in src.execute("SELECT ts, percent, charging, source FROM battery_log ORDER BY ts, source"):
            if row[1] is not None and (type(row[1]) is not int or not (0 <= row[1] <= 100)):
                c["source"] += 1
                c["skipped"] += 1
                _note_skip("battery_log row with invalid percent")
                continue
            _merge_keyed(
                db, c, (row[0], row[3]), (row[1], row[2]),
                "SELECT percent IS ? AND charging IS ? FROM battery_log WHERE ts=? AND source=?",
                "INSERT INTO battery_log (ts, percent, charging, source) VALUES (?,?,?,?)",
                row,
            )

    # link_log
    if cols["link_log"]:
        c = out["link_log"]
        link_sql = (
            "SELECT ts, linked, hid_devices FROM link_log ORDER BY ts"
            if "hid_devices" in cols["link_log"]
            else "SELECT ts, linked, NULL FROM link_log ORDER BY ts"
        )
        for row in src.execute(link_sql):
            _merge_keyed(
                db, c, (row[0],), (row[1], row[2]),
                "SELECT linked IS ? AND hid_devices IS ? FROM link_log WHERE ts=?",
                "INSERT INTO link_log (ts, linked, hid_devices) VALUES (?,?,?)",
                row,
            )

    # morning_notes
    if cols["morning_notes"]:
        c = out["morning_notes"]
        col_list = ", ".join(store.NOTE_COLUMNS)
        placeholders = ",".join("?" for _ in store.NOTE_COLUMNS)
        same_expr = " AND ".join(f"{col} IS ?" for col in store.NOTE_COLUMNS[1:])
        for row in src.execute(f"SELECT {col_list} FROM morning_notes ORDER BY day"):
            _merge_keyed(
                db, c, (row[0],), row[1:],
                f"SELECT {same_expr} FROM morning_notes WHERE day=?",
                f"INSERT INTO morning_notes ({col_list}) VALUES ({placeholders})",
                row,
            )

    return out, skipped_reasons


def import_backup(
    target_db: Path,
    source_path: Path,
    *,
    now: datetime | None = None,
    kind: str = PHONE_BACKUP_KIND,
    dry_run: bool = False,
    max_decompressed_bytes: int = MAX_DECOMPRESSED_BYTES,
) -> dict:
    """Import `source_path` (a .db or .db.gz backup, or a folder containing phone backups) into `target_db`."""
    source_path = Path(source_path)
    target_db = Path(target_db)
    if source_path.is_dir():
        newest = find_newest_phone_backup(source_path)
        if newest is None:
            raise ImportErrorRefused("no_backup", "No ring-phone-YYYY-MM-DD.db(.gz) backup found in folder.")
        source_path = newest
    if not source_path.is_file():
        raise ImportErrorRefused("cannot_read", f"Backup file not found: {source_path.name}")
    if target_db.exists() and source_path.resolve() == target_db.resolve():
        raise ImportErrorRefused("same_database", "Backup file is the target database itself.")

    try:
        digest = _sha256_file(source_path)
    except OSError as exc:
        raise ImportErrorRefused("cannot_read", f"Could not read backup file: {exc}") from exc

    now_iso = (now or datetime.now()).isoformat(timespec="minutes")
    source_name = source_path.name

    db = store.connect(str(target_db))
    try:
        has_ledger = db.execute(
            "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='phone_imports'"
        ).fetchone()[0] == 1
        if has_ledger and db.execute("SELECT 1 FROM phone_imports WHERE sha256=?", (digest,)).fetchone():
            return {
                "source_name": source_name,
                "sha256": digest,
                "already_imported": True,
                "dry_run": dry_run,
                "tables": {},
                "rows_added": 0,
            }

        if _is_locked_file(source_path) or source_path.name.endswith(".locked"):
            raise ImportErrorRefused(
                "locked", "This backup is locked with the iPhone's key; only the iPhone can open it.")

        with tempfile.TemporaryDirectory(prefix="vilya-import-") as tmpdir:
            if _is_gzip_file(source_path):
                extracted = Path(tmpdir) / "backup.db"
                try:
                    total_bytes = 0
                    with gzip.open(source_path, "rb") as gz, extracted.open("wb") as out_fh:
                        for chunk in iter(lambda: gz.read(1 << 20), b""):
                            total_bytes += len(chunk)
                            if total_bytes > max_decompressed_bytes:
                                raise ImportErrorRefused(
                                    "too_large",
                                    f"Backup is larger than the {_format_limit(max_decompressed_bytes)} import limit; nothing was changed.",
                                )
                            out_fh.write(chunk)
                except ImportErrorRefused:
                    raise
                except (OSError, EOFError, gzip.BadGzipFile) as exc:
                    raise ImportErrorRefused("damaged", f"Compressed backup is damaged: {exc}") from exc
                open_path = extracted
            elif source_path.name.lower().endswith(".gz"):
                raise ImportErrorRefused("not_sqlite", "File ends in .gz but is not a valid gzip archive.")
            else:
                open_path = source_path

            src = _open_read_only(open_path)
            try:
                cols = _check_source(src)
                with store.no_deletes(db):
                    db.execute("BEGIN")
                    try:
                        db.execute(PHONE_IMPORTS_DDL)
                        counts, skipped_reasons = _merge_tables(db, src, cols)
                        db.execute(
                            "INSERT INTO phone_imports (sha256, imported_at, kind, source_name, counts) "
                            "VALUES (?,?,?,?,?)",
                            (
                                digest,
                                now_iso,
                                kind,
                                source_name,
                                json.dumps(counts, sort_keys=True, separators=(",", ":")),
                            ),
                        )
                        if dry_run:
                            db.rollback()
                        else:
                            db.commit()
                    except Exception:
                        db.rollback()
                        raise
            finally:
                src.close()

        return {
            "source_name": source_name,
            "sha256": digest,
            "already_imported": False,
            "dry_run": dry_run,
            "tables": counts,
            "rows_added": sum(c["added"] for c in counts.values()),
            "skipped_reasons": skipped_reasons,
        }
    finally:
        db.close()


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Import a phone backup (.db or .db.gz) into ring.db (add-only).")
    ap.add_argument("source", help="Path to a ring-phone-YYYY-MM-DD.db(.gz) file or folder of phone backups")
    ap.add_argument("--db", default=str(DEFAULT_DB), help="Target Mac SQLite database (default: ring.db)")
    ap.add_argument("--dry-run", action="store_true", help="Inspect and count rows without modifying the database")
    ap.add_argument("--json", dest="as_json", action="store_true", help="Print machine-readable JSON report")
    args = ap.parse_args(argv)
    try:
        report = import_backup(Path(args.db), Path(args.source), dry_run=args.dry_run)
    except ImportErrorRefused as exc:
        print(f"import refused ({exc.code}): {exc}")
        return 1
    if args.as_json:
        print(json.dumps(report, indent=2, sort_keys=True))
    elif report["already_imported"]:
        print(f"{report['source_name']}: already imported (nothing changed)")
    else:
        prefix = "[dry-run] " if report["dry_run"] else ""
        print(f"{prefix}{report['source_name']}: added {report['rows_added']} rows")
        for table, c in report["tables"].items():
            if c["source"]:
                print(
                    f"  {table:<15} source={c['source']} added={c['added']} "
                    f"present={c['present']} conflicts={c['conflicts']} skipped={c['skipped']}"
                )
        reasons = report.get("skipped_reasons") or {}
        if reasons:
            detail = "; ".join(f"{count} {reason}" for reason, count in sorted(reasons.items()))
            print(f"  left out: {detail}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
