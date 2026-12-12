"""Tests for PR 908: guarded GFS backup retention (7 daily / 4 weekly / 12 monthly / yearly forever)."""

from datetime import date, datetime, timedelta
import gzip
import os
from pathlib import Path
import shutil
import subprocess

import pytest

import backup_retention as R
import store

HERE = Path(__file__).resolve().parent.parent
needs_zsh = pytest.mark.skipif(shutil.which("zsh") is None, reason="backup_db.sh needs zsh")


def _write_valid_gz_db(path: Path, hr: float = 60.0):
    raw_path = path.with_suffix(".tmp.db")
    db = store.connect(str(raw_path))
    store.upsert_series(db, "hr", [(datetime(2026, 11, 18, 8, 0), hr)])
    db.commit()
    db.close()
    with raw_path.open("rb") as f_in, gzip.GzipFile(path, "wb", mtime=0) as f_out:
        f_out.write(f_in.read())
    raw_path.unlink()


def test_gfs_3_year_daily_simulation_matches_budget():
    # 1,095 consecutive days: 2024-01-01 through 2026-12-30
    start = date(2024, 1, 1)
    days = [start + timedelta(days=i) for i in range(1095)]
    kept = R.gfs_keep_days(days)
    # 7 daily + up to 4 older weeklies + up to 11 older monthlies + 2 older yearlies
    assert 20 <= len(kept) <= 26, len(kept)
    # Latest 7 days are all kept.
    for d in days[-7:]:
        assert d in kept
    # At least one checkpoint in every calendar year (2024, 2025, 2026).
    assert {d.year for d in kept} == {2024, 2025, 2026}
    # At least 12 distinct calendar months covered in the trailing year.
    assert len({(d.year, d.month) for d in kept}) >= 12


def test_gfs_safety_floor_survives_clock_jump():
    # Even if backups are spaced across a 10-year jump, min_keep = 7 keeps all 7.
    days = [
        date(2020, 1, 1),
        date(2021, 6, 15),
        date(2022, 3, 10),
        date(2024, 9, 20),
        date(2025, 11, 1),
        date(2026, 11, 18),
        date(2035, 1, 1),
    ]
    assert R.gfs_keep_days(days) == set(days)


def test_plan_prune_guardrails_verify_before_prune_and_own_files_only(tmp_path):
    folder = tmp_path / "daily"
    folder.mkdir()
    start = date(2026, 10, 1)
    for i in range(20):
        d = start + timedelta(days=i)
        _write_valid_gz_db(folder / f"ring-{d.isoformat()}.db.gz", hr=60.0 + i)

    # Non-Mac files that must NEVER be pruned.
    protected = [
        "today.json",
        "ring-phone-2026-10-01.db.gz",
        "ring-phone-2026-10-02.db",
        ".ring-2026-10-01.db.gz.icloud",
        ".ring-2026-10-01.db.gz.123.tmp",
        "notes.txt",
    ]
    for name in protected:
        (folder / name).write_bytes(b"keep me")

    newest = f"ring-{(start + timedelta(days=19)).isoformat()}.db.gz"
    # Verify-before-prune: missing or corrupt verified file prunes NOTHING.
    assert R.plan_prune(folder, verified_keep_name="ring-2099-01-01.db.gz") == []
    corrupt = folder / "ring-2026-10-21.db.gz"
    corrupt.write_bytes(b"corrupt")
    assert R.plan_prune(folder, verified_keep_name=corrupt.name) == []
    corrupt.unlink()

    # With a valid verified newest file, prunes only old Mac backups outside GFS.
    removed = R.prune_folder(folder, verified_keep_name=newest)
    assert removed, "expected older daily copies beyond 7d/4w to be pruned"
    remaining = {p.name for p in folder.iterdir()}
    assert newest in remaining
    for name in protected:
        assert name in remaining, f"non-Mac file was touched: {name}"
    remaining_mac = [n for n in remaining if R.parse_mac_backup_name(n) is not None]
    assert len(remaining_mac) >= 7


@needs_zsh
def test_backup_db_sh_prunes_after_verified_copy_and_respects_opt_out(tmp_path):
    proj = tmp_path / "proj"
    proj.mkdir()
    for name in ("backup_db.sh", "backup_retention.py"):
        shutil.copy2(HERE / name, proj / name)
    (proj / "backup_db.sh").chmod(0o755)
    cloud = tmp_path / "icloud"
    cloud.mkdir()
    dest = cloud / "Colmi Ring Backups"
    local = proj / "backups" / "daily"
    local.mkdir(parents=True)
    dest.mkdir(parents=True)

    # Seed 25 consecutive older daily backups ending 2 days ago in both local and iCloud.
    today = date.today()
    for offset in range(2, 27):
        d = today - timedelta(days=offset)
        name = f"ring-{d.isoformat()}.db.gz"
        _write_valid_gz_db(local / name, hr=55.0 + offset)
        shutil.copy2(local / name, dest / name)

    db = store.connect(str(proj / "ring.db"))
    store.upsert_series(db, "hr", [(datetime(2026, 11, 18, 9, 0), 72.0)])
    db.commit()
    db.close()

    # First run with RING_KEEP_ALL_BACKUPS=1: nothing pruned!
    env_keep = {**os.environ, "RING_ICLOUD_DIR": str(cloud), "RING_KEEP_ALL_BACKUPS": "1"}
    r1 = subprocess.run(
        ["zsh", str(proj / "backup_db.sh"), "--no-today"],
        cwd=proj,
        env=env_keep,
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert r1.returncode == 0, r1.stdout + r1.stderr
    assert len(list(local.glob("ring-*.db.gz"))) == 26
    assert len(list(dest.glob("ring-*.db.gz"))) == 26

    # Second run with guarded GFS retention enabled (default): prunes both local and iCloud cleanly.
    env_prune = {**os.environ, "RING_ICLOUD_DIR": str(cloud)}
    env_prune.pop("RING_KEEP_ALL_BACKUPS", None)
    r2 = subprocess.run(
        ["zsh", str(proj / "backup_db.sh"), "--no-today"],
        cwd=proj,
        env=env_prune,
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert r2.returncode == 0, r2.stdout + r2.stderr
    today_name = f"ring-{today.isoformat()}.db.gz"
    local_left = sorted(p.name for p in local.glob("ring-*.db.gz"))
    dest_left = sorted(p.name for p in dest.glob("ring-*.db.gz"))
    assert today_name in local_left and today_name in dest_left
    assert 7 <= len(local_left) < 26
    assert local_left == dest_left
