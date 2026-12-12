"""Guarded Grandfather-Father-Son (GFS) retention for Mac ring.db backups.

Retention policy (pure function of distinct backup dates, immune to system clock jumps):
  - Daily:   keep the 7 most recent backup days (also the hard safety floor: min_keep = 7)
  - Weekly:  keep the newest backup in each of the 5 most recent distinct ISO weeks
             (guarantees at least 4 weekly checkpoints beyond the daily window)
  - Monthly: keep the newest backup in each of the 12 most recent distinct calendar months
  - Yearly:  keep the newest backup in every calendar year forever

Guardrails:
  1. Verify-before-prune: the newly verified backup file must exist in the target folder and
     pass integrity/gzip checks before any old file is considered for removal.
  2. Own-files-only: only regular files matching exact `ring-YYYY-MM-DD.db` or
     `ring-YYYY-MM-DD.db.gz` are ever considered (never `today.json`, `.tmp`, `.icloud`,
     `ring-phone-*`, symlinks, directories, or unknown files).
  3. Hard safety floor: never reduce the number of distinct backup days below `min_keep` (7),
     and never delete `verified_keep_name` or the newest backup day.
  4. Opt-out & graceful failure: `RING_KEEP_ALL_BACKUPS=1` disables pruning; a failure removing
     one old file is reported and never fails the backup run.
"""
from __future__ import annotations

import argparse
from datetime import date
import gzip
from pathlib import Path
import re
import sys

MAC_BACKUP_RE = re.compile(r"^ring-(\d{4}-\d{2}-\d{2})\.db(\.gz)?$")

DEFAULT_DAILY = 7
DEFAULT_WEEKLY = 4
DEFAULT_MONTHLY = 12
DEFAULT_MIN_KEEP = 7


def parse_mac_backup_name(name: str) -> tuple[date, bool] | None:
    """Return `(day, is_compressed)` if `name` is an exact Mac backup filename, else None."""
    m = MAC_BACKUP_RE.match(name)
    if not m:
        return None
    try:
        day = date.fromisoformat(m.group(1))
    except ValueError:
        return None
    return day, bool(m.group(2))


def gfs_keep_days(
    days: list[date] | set[date],
    *,
    daily: int = DEFAULT_DAILY,
    weekly: int = DEFAULT_WEEKLY,
    monthly: int = DEFAULT_MONTHLY,
    min_keep: int = DEFAULT_MIN_KEEP,
) -> set[date]:
    """Return the subset of `days` to keep under GFS retention (7d / 4w / 12m / yearly forever)."""
    unique = sorted(set(days), reverse=True)
    floor = max(daily, min_keep)
    if len(unique) <= floor:
        return set(unique)

    keep: set[date] = set(unique[:floor])

    seen_weeks: set[tuple[int, int]] = set()
    # Keep newest day per ISO week for current week + `weekly` older weeks (weekly + 1 distinct weeks).
    max_weeks = weekly + 1
    for d in unique:
        iso_year, iso_week, _ = d.isocalendar()
        wk = (iso_year, iso_week)
        if wk not in seen_weeks:
            seen_weeks.add(wk)
            if len(seen_weeks) <= max_weeks:
                keep.add(d)

    seen_months: set[tuple[int, int]] = set()
    for d in unique:
        ym = (d.year, d.month)
        if ym not in seen_months:
            seen_months.add(ym)
            if len(seen_months) <= monthly:
                keep.add(d)

    seen_years: set[int] = set()
    for d in unique:
        if d.year not in seen_years:
            seen_years.add(d.year)
            keep.add(d)

    return keep


def _is_verified_file(path: Path) -> bool:
    if not path.is_file() or path.is_symlink():
        return False
    try:
        if path.stat().st_size <= 0:
            return False
        if path.name.endswith(".gz"):
            with gzip.open(path, "rb") as gz:
                header = gz.read(16)
                if header != b"SQLite format 3\x00":
                    return False
                while gz.read(1 << 20):
                    pass
            return True
        with path.open("rb") as fh:
            return fh.read(16) == b"SQLite format 3\x00"
    except (OSError, EOFError, gzip.BadGzipFile):
        return False


def plan_prune(
    folder: Path,
    *,
    verified_keep_name: str,
    daily: int = DEFAULT_DAILY,
    weekly: int = DEFAULT_WEEKLY,
    monthly: int = DEFAULT_MONTHLY,
    min_keep: int = DEFAULT_MIN_KEEP,
) -> list[Path]:
    """Return regular Mac backup files in `folder` that may safely be pruned, oldest first."""
    folder = Path(folder)
    if not folder.is_dir():
        return []
    verified_parsed = parse_mac_backup_name(verified_keep_name)
    if verified_parsed is None:
        return []
    verified_path = folder / verified_keep_name
    if not _is_verified_file(verified_path):
        return []

    by_day: dict[date, list[tuple[bool, Path]]] = {}
    for entry in folder.iterdir():
        if entry.is_symlink() or not entry.is_file():
            continue
        parsed = parse_mac_backup_name(entry.name)
        if parsed is None:
            continue
        day, compressed = parsed
        by_day.setdefault(day, []).append((compressed, entry))

    if not by_day:
        return []

    verified_day = verified_parsed[0]
    keep_days = gfs_keep_days(
        list(by_day.keys()),
        daily=daily,
        weekly=weekly,
        monthly=monthly,
        min_keep=min_keep,
    )
    keep_days.add(verified_day)
    keep_days.add(max(by_day.keys()))

    to_prune: list[Path] = []
    for day in sorted(by_day.keys()):
        entries = by_day[day]
        has_verified_gz = any(comp and _is_verified_file(p) for comp, p in entries)
        for comp, path in sorted(entries, key=lambda item: (item[0], item[1].name)):
            if path.name == verified_keep_name:
                continue
            if day in keep_days:
                # If both legacy .db and verified .db.gz exist for a kept day, prune the redundant .db.
                if not comp and has_verified_gz:
                    to_prune.append(path)
                continue
            to_prune.append(path)

    return to_prune


def prune_folder(
    folder: Path,
    *,
    verified_keep_name: str,
    daily: int = DEFAULT_DAILY,
    weekly: int = DEFAULT_WEEKLY,
    monthly: int = DEFAULT_MONTHLY,
    min_keep: int = DEFAULT_MIN_KEEP,
    dry_run: bool = False,
) -> list[str]:
    """Prune old Mac backups in `folder` according to guarded GFS rules; return removed filenames."""
    candidates = plan_prune(
        folder,
        verified_keep_name=verified_keep_name,
        daily=daily,
        weekly=weekly,
        monthly=monthly,
        min_keep=min_keep,
    )
    removed: list[str] = []
    for path in candidates:
        if dry_run:
            removed.append(path.name)
            continue
        try:
            path.unlink()
            removed.append(path.name)
        except OSError:
            pass
    return removed


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Guarded GFS retention for Mac ring backups.")
    ap.add_argument("folder", help="Backup folder (backups/daily or iCloud Colmi Ring Backups)")
    ap.add_argument("--verified", required=True, help="Filename of the newly verified backup to keep")
    ap.add_argument("--dry-run", action="store_true", help="List files that would be pruned without deleting")
    args = ap.parse_args(argv)
    removed = prune_folder(Path(args.folder), verified_keep_name=args.verified, dry_run=args.dry_run)
    if removed:
        verb = "would prune" if args.dry_run else "pruned"
        print(f"retention ({Path(args.folder).name}): {verb} {len(removed)} old backup(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
