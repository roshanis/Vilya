"""Security regression tests for PR 924."""
from pathlib import Path

import pytest

from tools import make_decode_golden

ROOT = Path(__file__).resolve().parent.parent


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


def test_shell_scripts_keep_their_files_private():
    for name in ("backup_db.sh", "ring_sync.sh"):
        assert "umask 077" in (ROOT / "scripts" / name).read_text(encoding="utf-8"), name
