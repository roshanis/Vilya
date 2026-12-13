"""Security regression tests for PR 924."""
import gzip
import os
import stat
from pathlib import Path

import pytest

import export_csv
import import_phone_backup
import morning_note
import store
from tools import make_decode_golden

ROOT = Path(__file__).resolve().parent.parent


def test_export_csv_blocks_path_traversal_and_neutralizes_formulas_and_sets_0600(tmp_path):
    db_path = tmp_path / "ring.db"
    db = store.connect(str(db_path))
    try:
        db.execute("INSERT INTO samples (kind, ts, value) VALUES (?, ?, ?)", ("hr", "2026-11-16T03:00", 56.0))
        db.execute("INSERT INTO samples (kind, ts, value) VALUES (?, ?, ?)", ("../escaped", "2026-11-16T03:00", 1.0))
        db.execute("INSERT INTO samples (kind, ts, value) VALUES (?, ?, ?)", ("/tmp/abs_escape", "2026-11-16T03:00", 1.0))
        db.execute(
            "INSERT INTO battery_log (ts, percent, charging, source) VALUES (?, ?, ?, ?)",
            ("2026-11-16T07:00", 80, 0, "=CMD|' /C calc'!A0"),
        )
        db.commit()

        out_dir = tmp_path / "out"
        written = export_csv.export(db, out_dir)
        names = {p.name for p in written}
        assert "hr.csv" in names
        assert not (tmp_path / "escaped.csv").exists()
        assert not Path("/tmp/abs_escape.csv").exists()

        # Formula trigger neutralized on free-text string cell
        bat_csv = (out_dir / "battery.csv").read_text(encoding="utf-8")
        assert "'=CMD|" in bat_csv

        # Exported files have owner-only permissions (0600)
        for p in written:
            assert stat.S_IMODE(p.stat().st_mode) == 0o600
    finally:
        db.close()


def test_import_phone_backup_rejects_gzip_bomb_and_invalid_rows(tmp_path, capsys):
    assert import_phone_backup.MAX_DECOMPRESSED_BYTES == 4 * 1024 * 1024 * 1024
    target_db = tmp_path / "target.db"
    store.connect(str(target_db)).close()

    # 1) Gzip bomb exceeding small custom safety limit
    bomb = tmp_path / "ring-phone-2026-11-16.db.gz"
    with gzip.open(bomb, "wb") as fh:
        fh.write(b"\x00" * (256 * 1024))
    with pytest.raises(import_phone_backup.ImportErrorRefused) as excinfo:
        import_phone_backup.import_backup(target_db, bomb, max_decompressed_bytes=64 * 1024)
    assert excinfo.value.code == "too_large"
    assert "import limit" in str(excinfo.value) and "nothing was changed" in str(excinfo.value)

    # 2) Unsafe sample kind and non-integer battery percent are skipped and explicitly reported
    src_db_path = tmp_path / "ring-phone-2026-11-17.db"
    src_db = store.connect(str(src_db_path))
    try:
        src_db.execute("INSERT INTO samples (kind, ts, value) VALUES (?, ?, ?)", ("hr", "2026-11-17T03:00", 55.0))
        src_db.execute("INSERT INTO samples (kind, ts, value) VALUES (?, ?, ?)", ("../../evil", "2026-11-17T03:00", 1.0))
        src_db.execute(
            "INSERT INTO battery_log (ts, percent, charging, source) VALUES (?, ?, ?, ?)",
            ("2026-11-17T07:00", "a[$(id)]", 0, "sync-end"),
        )
        src_db.execute(
            "INSERT INTO battery_log (ts, percent, charging, source) VALUES (?, ?, ?, ?)",
            ("2026-11-17T07:05", 75, 0, "sync-end"),
        )
        src_db.commit()
    finally:
        src_db.close()

    rc = import_phone_backup.main([str(src_db_path), "--db", str(target_db), "--dry-run"])
    assert rc == 0
    out = capsys.readouterr().out
    assert "left out:" in out
    assert "1 samples row with invalid kind" in out
    assert "1 battery_log row with invalid percent" in out

    report = import_phone_backup.import_backup(target_db, src_db_path)
    assert report["tables"]["samples"]["added"] == 1
    assert report["tables"]["samples"]["skipped"] == 1
    assert report["tables"]["battery_log"]["added"] == 1
    assert report["tables"]["battery_log"]["skipped"] == 1
    assert report["skipped_reasons"] == {
        "samples row with invalid kind": 1,
        "battery_log row with invalid percent": 1,
    }


def test_morning_note_rejects_symlink_and_group_writable_settings(tmp_path, capsys):
    real = tmp_path / "real.json"
    real.write_text('{"engine": "plain", "notify": true}', encoding="utf-8")
    os.chmod(real, 0o600)
    data, err = morning_note.load_settings(real)
    assert err is None and data["engine"] == "plain"
    assert morning_note.settings_problem(real) is None

    # Group/world-writable settings file is refused with a specific chmod message
    os.chmod(real, 0o664)
    why_perm = morning_note.settings_problem(real)
    assert why_perm and "writable by group or others" in why_perm and "chmod 600" in why_perm
    data, err = morning_note.load_settings(real)
    assert data is None and err == "setting_unreadable"
    assert "writable by group or others" in capsys.readouterr().err
    os.chmod(real, 0o600)

    # Symlinked settings file is refused with a specific symlink message
    link = tmp_path / "link.json"
    link.symlink_to(real)
    why_link = morning_note.settings_problem(link)
    assert why_link and "symbolic link" in why_link
    data, err = morning_note.load_settings(link)
    assert data is None and err == "setting_unreadable"
    assert "symbolic link" in capsys.readouterr().err


def test_make_decode_golden_replaces_eval_with_safe_ast_evaluator():
    import ast
    src = (ROOT / "tools" / "make_decode_golden.py").read_text(encoding="utf-8")
    tree = ast.parse(src)
    eval_calls = [
        n for n in ast.walk(tree)
        if isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id in ("eval", "exec")
    ]
    assert not eval_calls

    # Rejects sandbox-escape attribute traversal
    with pytest.raises(RuntimeError):
        make_decode_golden._safe_eval_expr("().__class__.__base__", {})

    # Still evaluates every valid expression in DECODER-NOTES.md cleanly
    cases = make_decode_golden.note_cases()
    assert len(cases) >= 41


def test_shell_scripts_and_dashboard_hardening():
    auto_sync = (ROOT / "scripts" / "auto_sync.sh").read_text(encoding="utf-8")
    assert "umask 077" in auto_sync
    assert '[[ "$BAT" =~ ^[0-9]+$ ]]' in auto_sync
    assert "on run argv" in auto_sync

    backup = (ROOT / "scripts" / "backup_db.sh").read_text(encoding="utf-8")
    assert "umask 077" in backup
    assert "RING_DISABLE_ICLOUD" in backup
    assert "RING_DISABLE_ICLOUD=1" in (ROOT / "README.md").read_text(encoding="utf-8")
    assert "RING_DISABLE_ICLOUD=1" in (ROOT / "docs" / "PRIVACY.md").read_text(encoding="utf-8")

    install = (ROOT / "scripts" / "autosync_install.sh").read_text(encoding="utf-8")
    assert "xml_esc()" in install
    assert "umask 077" in install

    html = (ROOT / "mac" / "dashboard_template.html").read_text(encoding="utf-8")
    assert 'http-equiv="Content-Security-Policy"' in html
    assert "default-src 'none'" in html
    assert "${esc(actMeta)}" in html
    assert "${esc(steps.toLocaleString())}" in html
