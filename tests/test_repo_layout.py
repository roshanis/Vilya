"""Where the Mac's programs live: Python in mac/, shell scripts in scripts/, nothing loose at the top
level, data in the project folder, and the review rules and the documents pointing at the new places."""
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
MAC = ROOT / "mac"
SCRIPTS = ROOT / "scripts"
PROGRAM_ENDINGS = {".py", ".sh", ".c", ".html", ".txt"}
TOP_LEVEL_TEXT = {"requirements.txt", "requirements-dev.txt", "requirements-diagnostics.txt"}


def _tracked() -> list[str]:
    if not (ROOT / ".git").exists() or not shutil.which("git"):
        pytest.skip("needs the git checkout")
    done = subprocess.run(["git", "-C", str(ROOT), "ls-files"], capture_output=True, text=True, check=True)
    return done.stdout.split("\n")


def test_no_program_is_loose_at_the_top_level():
    loose = [f for f in _tracked() if f and "/" not in f and Path(f).suffix in PROGRAM_ENDINGS
             and f not in TOP_LEVEL_TEXT]
    assert loose == [], f"move these into mac/, scripts/ or tools/: {loose}"


def test_python_is_in_mac_and_shell_is_in_scripts():
    assert sorted(p.suffix for p in MAC.iterdir() if p.is_file() and p.suffix in (".sh", ".c")) == []
    assert sorted(p.name for p in SCRIPTS.iterdir() if p.suffix == ".py") == []
    for name in ("ring_sync.py", "ring_guard.py", "store.py", "scores.py", "vilya.py", "dashboard_template.html",
                 "note_prompt.txt"):
        assert (MAC / name).is_file(), name
    for name in ("ring_sync.sh", "auto_sync.sh", "backup_db.sh", "autosync_install.sh", "autosync_uninstall.sh",
                 "linklog_install.sh", "link_log.sh", "ring_check.sh", "ringsync_launcher.c"):
        assert (SCRIPTS / name).is_file(), name


def test_every_path_in_codeowners_exists():
    """A rule for a path that is not there matches nothing, and the extra review it asked for stops
    without a word. This happened to every moved file until the rules followed them."""
    rules = []
    for line in (ROOT / ".github" / "CODEOWNERS").read_text(encoding="utf-8").splitlines():
        line = line.split("#", 1)[0].strip()
        if line and line.split()[0] != "*":
            rules.append(line.split()[0])
    assert len(rules) >= 40
    missing = [r for r in rules if not (ROOT / r.strip("/")).exists()]
    assert missing == [], missing
    for must in ("/mac/ring_guard.py", "/mac/read_connected.py", "/mac/ring_sync.py", "/mac/parsers.py",
                 "/mac/store.py", "/mac/ingest.py", "/mac/note_ai.py", "/scripts/backup_db.sh",
                 "/scripts/auto_sync.sh", "/scripts/autosync_install.sh"):
        assert must in rules, must


def test_data_stays_in_the_project_folder():
    """The programs moved one level down; ring.db, the logs and the settings files did not."""
    code = ("import json, sys; sys.path.insert(0, sys.argv[1]); "
            "import ring_guard, store, ring_pin, morning_note, note_ai, export_csv, doctor, vilya, import_phone_backup;"
            "print(json.dumps({'tx': str(ring_guard.LOG), 'battery': str(store.LOG_BATTERY_FILE), "
            "'pin': str(ring_pin.PIN_FILE), 'db': str(morning_note.DB), 'app': str(morning_note.APP), "
            "'switch': str(morning_note.SETTINGS_FILE), 'prompt': str(note_ai.PROMPT_FILE), "
            "'export': str(export_csv.HERE), 'doctor': str(doctor.HERE), 'vilya': str(vilya.HERE), "
            "'import': str(import_phone_backup.DEFAULT_DB)}))")
    done = subprocess.run([sys.executable, "-c", code, str(MAC)], capture_output=True, text=True, cwd="/",
                          timeout=120)
    assert done.returncode == 0, done.stderr
    got = json.loads(done.stdout)
    assert got == {"tx": str(ROOT / "logs" / "ring-tx.log"), "battery": str(ROOT / "archive" / "battery-history.json"),
                   "pin": str(ROOT / "ring-pin.local.json"), "db": str(ROOT / "ring.db"),
                   "app": str(ROOT / "RingSync.app"), "switch": str(ROOT / "morning-note.local.json"),
                   "prompt": str(MAC / "note_prompt.txt"), "export": str(ROOT), "doctor": str(ROOT),
                   "vilya": str(ROOT), "import": str(ROOT / "ring.db")}


@pytest.mark.skipif(shutil.which("zsh") is None, reason="the scripts are zsh")
@pytest.mark.parametrize("name", ["auto_sync.sh", "backup_db.sh", "ring_sync.sh", "ring_check.sh",
                                  "autosync_install.sh", "linklog_install.sh"])
def test_each_script_works_from_the_project_folder(name, tmp_path):
    """Run the script's own first `cd` line from a copy in scripts/, started from elsewhere."""
    text = (SCRIPTS / name).read_text(encoding="utf-8")
    cd_lines = [ln for ln in text.splitlines() if "${0:A:h" in ln or "SCRIPT_DIR" in ln and "cd " in ln]
    assert cd_lines, name
    proj = tmp_path / "proj"
    (proj / "scripts").mkdir(parents=True)
    head = []
    for ln in text.splitlines():
        if ln.startswith("#") or ln.strip() in ("", "set -e") or "ZSH_VERSION" in ln:  # the restart-with-zsh line
            continue
        head.append(ln)
        if "cd " in ln:
            break
    assert any("cd " in ln for ln in head) and len(head) <= 2, head
    (proj / "scripts" / name).write_text("#!/bin/zsh\n" + "\n".join(head) + "\nprint -r -- \"$PWD\"\n")
    done = subprocess.run([shutil.which("zsh"), str(proj / "scripts" / name)], capture_output=True, text=True,
                          cwd=tmp_path, timeout=30)
    assert done.stdout.strip() == str(proj.resolve()), (done.stdout, done.stderr)


def test_the_launcher_starts_the_program_in_mac():
    text = (ROOT / "vilya").read_text(encoding="utf-8")
    assert '"$HERE/mac/vilya.py"' in text
    done = subprocess.run([sys.executable, str(MAC / "vilya.py"), "--help"], capture_output=True, text=True,
                          cwd="/", timeout=60)
    assert done.returncode == 0 and "sync" in done.stdout and "doctor" in done.stdout


def test_the_installer_builds_the_helper_for_the_script_in_scripts():
    text = (SCRIPTS / "autosync_install.sh").read_text(encoding="utf-8")
    assert 'clang -O2 -o "$BIN" "$DIR/scripts/ringsync_launcher.c"' in text  # no path built in
    assert '"/scripts/auto_sync.sh"' in (SCRIPTS / "ringsync_launcher.c").read_text(encoding="utf-8")
    assert 'APP="$DIR/RingSync.app"' in text  # the helper app stays in the project folder
    assert 'cp "$DIR/scripts/link_log.sh"' in text


def _documents():
    skip = {".git", "__pycache__", ".hypothesis", ".pytest_cache", "node_modules", ".build"}
    return sorted(p for p in ROOT.rglob("*.md") if p.name != "CHANGELOG.md"
                  and not any(part in skip or part.startswith(".venv") for part in p.relative_to(ROOT).parts))


def test_no_document_gives_a_command_with_an_old_path():
    modules = "|".join(re.escape(p.stem) for p in MAC.glob("*.py"))
    shells = "|".join(re.escape(p.stem) for p in SCRIPTS.glob("*.sh"))
    old_python = re.compile(rf"python3?(?:\.\d+)? (?:-[A-Za-z] )?(?:\./)?(?:{modules})\.py\b")
    old_shell = re.compile(rf"(?<![\w/])\./(?:{shells})\.sh\b")
    found = []
    for path in _documents() + sorted(MAC.glob("*.py")) + sorted(SCRIPTS.glob("*.sh")) + [MAC / "dashboard_template.html"]:
        for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if old_python.search(line) or old_shell.search(line):
                found.append(f"{path.relative_to(ROOT)}:{n}")
    assert found == [], found


def test_the_documents_say_where_things_are():
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    assert "## Repository layout" in readme and "\nmac/ " in readme and "\nscripts/ " in readme
    assert "./scripts/autosync_install.sh --rebuild-app" in readme and "before the programs moved" in readme
    changelog = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
    unreleased = changelog.split("## Unreleased", 1)[1]
    assert "moved from the top level into `mac/`" in unreleased and "--rebuild-app" in unreleased
    architecture = (ROOT / "docs" / "ARCHITECTURE.md").read_text(encoding="utf-8")
    assert "`mac/ring_guard.py`" in architecture and "`scripts/backup_db.sh`" in architecture
    assert "`mac/`" in (ROOT / "docs" / "PRIVACY.md").read_text(encoding="utf-8")


# ---------------------------------------------------------------- a helper app from before the move

def _installed_project(tmp_path, launcher_text=None):
    """A copy of the installer in a made-up project, with stand-ins for clang, codesign and launchctl,
    and a made-up home folder. `launcher_text` is what the existing helper app's launcher holds."""
    proj = tmp_path / "proj"
    (proj / "scripts").mkdir(parents=True)
    for name in ("autosync_install.sh", "link_log.sh", "ringsync_launcher.c", "auto_sync.sh"):
        shutil.copy(SCRIPTS / name, proj / "scripts" / name)
    stubs = tmp_path / "stub-bin"
    stubs.mkdir()
    log = tmp_path / "calls.txt"
    for tool in ("clang", "codesign", "launchctl"):
        (stubs / tool).write_text(f'#!/bin/sh\necho "{tool} $*" >> "{log}"\n')
        (stubs / tool).chmod(0o755)
    if launcher_text is not None:
        launcher = proj / "RingSync.app" / "Contents" / "MacOS" / "RingSync"
        launcher.parent.mkdir(parents=True)
        launcher.write_bytes(b"\x00\x01made-up launcher\x00" + launcher_text.encode() + b"\x00")
    env = {"PATH": f"{stubs}:/usr/bin:/bin", "HOME": str(tmp_path / "home"), "LANG": "C"}

    def run(*args):
        done = subprocess.run([shutil.which("zsh"), str(proj / "scripts" / "autosync_install.sh"), *args],
                              capture_output=True, text=True, env=env, cwd=tmp_path, timeout=60)
        return done.returncode, done.stdout + done.stderr, (log.read_text() if log.exists() else "")

    return proj.resolve(), run


needs_zsh = pytest.mark.skipif(shutil.which("zsh") is None, reason="the installer is zsh")


@needs_zsh
def test_the_installer_refuses_to_keep_a_helper_app_from_before_the_move(tmp_path):
    proj, run = _installed_project(tmp_path, launcher_text="PLACEHOLDER")
    launcher = proj / "RingSync.app" / "Contents" / "MacOS" / "RingSync"
    launcher.write_bytes(f"\x00{proj}/auto_sync.sh\x00".encode())   # the path as it was before the move
    before = launcher.read_bytes()
    code, said, calls = run()
    assert code == 1 and "PROBLEM: RingSync.app does not start" in said and "--rebuild-app" in said
    assert "not rebuilding" not in said
    assert calls == "" and launcher.read_bytes() == before            # nothing built, nothing scheduled
    assert not (tmp_path / "home" / "Library" / "LaunchAgents").exists()


@needs_zsh
def test_the_installer_keeps_a_helper_app_that_starts_the_script_in_scripts(tmp_path):
    proj, run = _installed_project(tmp_path, launcher_text="PLACEHOLDER")
    launcher = proj / "RingSync.app" / "Contents" / "MacOS" / "RingSync"
    launcher.write_bytes(f"\x00{proj}/scripts/auto_sync.sh\x00".encode())
    before = launcher.read_bytes()
    code, said, calls = run()
    assert code == 0, said
    assert "RingSync.app exists: not rebuilding" in said and "clang" not in calls
    assert launcher.read_bytes() == before
    assert (tmp_path / "home" / "Library" / "LaunchAgents" / "local.colmi-ring.autosync.plist").is_file()


@needs_zsh
@pytest.mark.parametrize("existing", [None, "old"])
def test_a_fresh_install_and_a_rebuild_point_the_helper_app_at_scripts(tmp_path, existing):
    proj, run = _installed_project(tmp_path, launcher_text=existing)
    code, said, calls = run(*(["--rebuild-app"] if existing else []))
    assert code == 0, said
    built = [ln for ln in calls.splitlines() if ln.startswith("clang ")]
    assert len(built) == 1
    assert "-DSCRIPT" not in built[0] and f"{proj}/scripts/ringsync_launcher.c" in built[0]  # no path built in
    assert f"{proj}/RingSync.app/Contents/MacOS/RingSync" in built[0]   # the app stays in the project folder


def test_the_setup_check_names_a_helper_app_from_before_the_move(tmp_path):
    import doctor
    agents = tmp_path / "agents"
    agents.mkdir()
    import plistlib
    with (agents / f"{doctor.AUTOSYNC_LABEL}.plist").open("wb") as f:   # the job starts this folder's app
        plistlib.dump({"ProgramArguments": ["/usr/bin/open", "-g", "-W", str(tmp_path / "RingSync.app")]}, f)
    assert doctor.check_autosync(agents, tmp_path)[0][0] == doctor.OK          # no helper app to read
    launcher = tmp_path / "RingSync.app" / "Contents" / "MacOS" / "RingSync"
    launcher.parent.mkdir(parents=True)
    launcher.write_bytes(f"\x00{tmp_path}/auto_sync.sh\x00".encode())
    status, name, detail = doctor.check_autosync(agents, tmp_path)[0]
    assert (status, name) == (doctor.PROBLEM, "Auto sync") and "--rebuild-app" in detail
    launcher.write_bytes(f"\x00{tmp_path}/scripts/auto_sync.sh\x00".encode())
    assert doctor.check_autosync(agents, tmp_path)[0] == (doctor.OK, "Auto sync", "installed")
    launcher.write_bytes(b"\x00/RingSync.app/Contents/MacOS/RingSync\x00/scripts/auto_sync.sh\x00")  # today's launcher
    assert doctor.check_autosync(agents, tmp_path)[0] == (doctor.OK, "Auto sync", "installed")
    assert doctor.check_autosync(tmp_path / "none", tmp_path)[0][0] == doctor.CHECK   # not installed: as before
    assert doctor.check_autosync(agents)[0] == (doctor.OK, "Auto sync", "installed")  # without the folder: as before
