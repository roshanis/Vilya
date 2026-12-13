"""The shell scripts say plainly what is missing (zsh, the .venv folder, the sqlite3 tool, the extra
diagnostics packages) instead of failing with a shell error."""
import os
import shutil
import subprocess
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent.parent
SCRIPTS = sorted((HERE / "scripts").glob("*.sh"))
needs_zsh = pytest.mark.skipif(not Path("/bin/zsh").exists(), reason="needs /bin/zsh (every Mac has it)")


def _project(tmp_path, *names):
    proj = tmp_path / "proj"
    (proj / "scripts").mkdir(parents=True)
    for name in names:
        shutil.copy(HERE / "scripts" / name, proj / "scripts" / name)
    return proj


def _run(argv, proj, env=None, timeout=30):
    return subprocess.run(argv, cwd=proj, env={**os.environ, **(env or {})}, capture_output=True, text=True,
                          timeout=timeout)


@pytest.mark.parametrize("script", SCRIPTS, ids=lambda p: p.name)
def test_every_script_restarts_itself_with_zsh(script):
    lines = script.read_text().splitlines()
    assert lines[0] == "#!/bin/zsh"
    assert 'exec /bin/zsh "$0" "$@"' in lines[2]


@needs_zsh
@pytest.mark.skipif(shutil.which("bash") is None, reason="needs bash")
def test_started_with_bash_it_runs_under_zsh_and_names_the_missing_venv(tmp_path):
    proj = _project(tmp_path, "ring_sync.sh")
    r = _run(["bash", "scripts/ring_sync.sh"], proj)
    assert r.returncode == 1
    assert "Set up first: the .venv folder is missing" in r.stdout
    assert "python3 -m venv .venv" in r.stdout
    assert not list(proj.glob("sync-*.txt"))  # stopped before anything else ran


@needs_zsh
def test_backup_without_the_sqlite3_tool_says_so(tmp_path):
    proj = _project(tmp_path, "backup_db.sh")
    empty = tmp_path / "empty-path"
    empty.mkdir()
    r = _run(["/bin/zsh", "scripts/backup_db.sh"], proj, env={"PATH": str(empty)})
    assert r.returncode == 1
    assert "The sqlite3 tool is missing" in r.stdout


def test_diagnostics_requirements_install_together_with_the_others():
    lines = [l.strip() for l in (HERE / "requirements-diagnostics.txt").read_text().splitlines()
             if l.strip() and not l.startswith("#")]
    assert lines[0] == "-r requirements.txt"
    assert {"hidapi", "pyobjc-framework-Quartz"} <= set(lines)
