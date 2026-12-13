"""Moving the project folder: RingSync.app holds no folder path any more. It finds scripts/auto_sync.sh
next to its own place, so after a move the installer only rewrites the launchd jobs and keeps the app
(a rebuilt app is a new app to macOS, which asks for Bluetooth again)."""
import os
import plistlib
import shutil
import subprocess
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent.parent
LABEL = "local.colmi-ring.autosync"
needs_tools = pytest.mark.skipif(not (Path("/bin/zsh").exists() and shutil.which("cc")),
                                 reason="needs /bin/zsh and a C compiler (a Mac has both)")


def _project(root: Path) -> Path:
    proj = root / "vilya"
    (proj / "scripts").mkdir(parents=True)
    for name in ("autosync_install.sh", "ringsync_launcher.c", "link_log.sh"):
        shutil.copy(HERE / "scripts" / name, proj / "scripts" / name)
    # A stand-in morning sync that records where it ran from and with which arguments.
    (proj / "scripts" / "auto_sync.sh").write_text('#!/bin/zsh\nprint -r -- "${0:A:h:h} $*" >> "${0:A:h:h}/ran.txt"\n')
    return proj


def _stubs(tmp_path: Path) -> dict:
    """launchctl and codesign do nothing; clang is this machine's C compiler."""
    stubs = tmp_path / "stub-bin"
    stubs.mkdir(exist_ok=True)
    for name in ("launchctl", "codesign"):
        (stubs / name).write_text("#!/bin/sh\nexit 0\n")
    (stubs / "clang").write_text(f'#!/bin/sh\nexec {shutil.which("cc")} "$@"\n')
    for f in stubs.iterdir():
        f.chmod(0o755)
    home = tmp_path / "home"
    home.mkdir(exist_ok=True)
    return {**os.environ, "HOME": str(home), "PATH": f"{stubs}{os.pathsep}{os.environ['PATH']}"}


def _install(proj: Path, env: dict, *args):
    return subprocess.run(["/bin/zsh", str(proj / "scripts" / "autosync_install.sh"), *args], cwd=proj, env=env,
                          capture_output=True, text=True, timeout=120)


def _job_app(env: dict) -> str:
    with (Path(env["HOME"]) / "Library" / "LaunchAgents" / f"{LABEL}.plist").open("rb") as f:
        return plistlib.load(f)["ProgramArguments"][-1]


def _launch(proj: Path, *args):
    return subprocess.run([str(proj / "RingSync.app" / "Contents" / "MacOS" / "RingSync"), *args],
                          capture_output=True, text=True, timeout=30)


@needs_tools
def test_the_app_runs_the_script_next_to_it_and_passes_its_arguments(tmp_path):
    proj = _project(tmp_path / "a")
    env = _stubs(tmp_path)
    r = _install(proj, env)
    assert r.returncode == 0, r.stdout + r.stderr
    binary = (proj / "RingSync.app" / "Contents" / "MacOS" / "RingSync").read_bytes()
    assert str(proj).encode() not in binary  # no folder path built in
    assert _launch(proj, "--force").returncode == 0
    assert (proj / "ran.txt").read_text().strip() == f"{proj.resolve()} --force"


@needs_tools
def test_after_a_move_the_installer_keeps_the_app_and_points_the_job_at_the_new_place(tmp_path):
    proj = _project(tmp_path / "a")
    env = _stubs(tmp_path)
    assert _install(proj, env).returncode == 0
    binary = (proj / "RingSync.app" / "Contents" / "MacOS" / "RingSync").read_bytes()
    assert _job_app(env) == str(proj / "RingSync.app")

    moved = tmp_path / "b" / "vilya"
    moved.parent.mkdir()
    proj.rename(moved)
    # Before the installer runs again, the moved app already finds its script.
    assert _launch(moved).returncode == 0
    assert (moved / "ran.txt").read_text().strip() == str(moved.resolve())

    r = _install(moved, env)  # no --rebuild-app
    assert r.returncode == 0, r.stdout + r.stderr
    assert "not rebuilding" in r.stdout and "PROBLEM" not in r.stdout
    assert (moved / "RingSync.app" / "Contents" / "MacOS" / "RingSync").read_bytes() == binary  # same app
    assert _job_app(env) == str(moved / "RingSync.app")


@needs_tools
def test_an_app_built_before_this_change_for_another_place_is_reported(tmp_path):
    proj = _project(tmp_path / "a")
    env = _stubs(tmp_path)
    old = proj / "RingSync.app" / "Contents" / "MacOS" / "RingSync"
    old.parent.mkdir(parents=True)
    old.write_bytes(b"\x00old launcher\x00/somewhere/else/scripts/auto_sync.sh\x00")  # the old kind held the path
    r = _install(proj, env)
    assert r.returncode == 1  # stops: that app would make the morning sync do nothing
    assert "PROBLEM" in r.stderr and "--rebuild-app" in r.stderr
    assert not (Path(env["HOME"]) / "Library" / "LaunchAgents" / f"{LABEL}.plist").exists()
    assert old.read_bytes().startswith(b"\x00old launcher")  # never rebuilt without --rebuild-app


@needs_tools
def test_an_app_outside_a_project_folder_refuses_to_run(tmp_path):
    proj = _project(tmp_path / "a")
    env = _stubs(tmp_path)
    assert _install(proj, env).returncode == 0
    stray = tmp_path / "RingSync"
    shutil.copy(proj / "RingSync.app" / "Contents" / "MacOS" / "RingSync", stray)
    r = subprocess.run([str(stray)], capture_output=True, text=True, timeout=30)
    assert r.returncode == 1 and "expected to run as" in r.stderr
    assert not (proj / "ran.txt").exists()
