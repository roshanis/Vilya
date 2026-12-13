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
def test_morning_sync_without_venv_says_so_in_its_log(tmp_path):
    proj = _project(tmp_path, "auto_sync.sh")
    r = _run(["/bin/zsh", "scripts/auto_sync.sh"], proj)
    assert r.returncode == 1
    log = (proj / "logs" / "auto-sync.log").read_text()
    assert "Set up first: the .venv folder is missing" in log


@needs_zsh
def test_backup_without_the_sqlite3_tool_says_so(tmp_path):
    proj = _project(tmp_path, "backup_db.sh")
    empty = tmp_path / "empty-path"
    empty.mkdir()
    r = _run(["/bin/zsh", "scripts/backup_db.sh"], proj, env={"PATH": str(empty)})
    assert r.returncode == 1
    assert "The sqlite3 tool is missing" in r.stdout


def _fake_venv(proj, imports_ok: bool):
    py = proj / ".venv" / "bin" / "python"
    py.parent.mkdir(parents=True)
    py.write_text('#!/bin/sh\nif [ "$1" = "-c" ]; then exit %d; fi\necho "$@" >> "%s"\n'
                  % (0 if imports_ok else 1, proj / "python-args.txt"))
    py.chmod(0o755)


@needs_zsh
def test_ring_check_without_the_extra_packages_runs_without_input_events(tmp_path):
    proj = _project(tmp_path, "ring_check.sh")
    _fake_venv(proj, imports_ok=False)
    r = _run(["/bin/zsh", "scripts/ring_check.sh", "5"], proj)
    assert "pip install -r requirements-diagnostics.txt" in r.stdout
    args = (proj / "python-args.txt").read_text()
    assert "mac/read_connected.py" in args and "--listen-input" not in args and "--seconds 5" in args


@needs_zsh
def test_ring_check_with_the_extra_packages_listens_to_input(tmp_path):
    proj = _project(tmp_path, "ring_check.sh")
    _fake_venv(proj, imports_ok=True)
    r = _run(["/bin/zsh", "scripts/ring_check.sh", "5"], proj)
    assert "requirements-diagnostics.txt" not in r.stdout
    assert "--listen-input" in (proj / "python-args.txt").read_text()


def test_diagnostics_requirements_install_together_with_the_others():
    lines = [l.strip() for l in (HERE / "requirements-diagnostics.txt").read_text().splitlines()
             if l.strip() and not l.startswith("#")]
    assert lines[0] == "-r requirements.txt"
    assert {"hidapi", "pyobjc-framework-Quartz"} <= set(lines)


@needs_zsh
def test_ring_check_never_sets_the_rings_clock(tmp_path):
    """Setting the clock before the history is read can make the ring drop the day's activity."""
    proj = _project(tmp_path, "ring_check.sh")
    _fake_venv(proj, imports_ok=True)
    _run(["/bin/zsh", "scripts/ring_check.sh", "5"], proj)
    args = (proj / "python-args.txt").read_text()
    assert "mac/read_connected.py" in args and "--set-time" not in args
