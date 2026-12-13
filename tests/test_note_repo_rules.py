"""Morning note: repository rules, tests 55 to 59 of spec 9.2 (test 57 as amended:
no model name or tier alias anywhere in the note modules, the prompt or any document)."""
import fnmatch
import re
import shutil
import subprocess
from pathlib import Path

import pytest

import note_ai

REPO = Path(__file__).resolve().parent.parent
NOTE_MODULES = ["mac/note_facts.py", "mac/note_ai.py", "mac/morning_note.py"]
NEW_FILES = NOTE_MODULES + ["mac/note_prompt.txt", "tests/fake_claude.py", "tests/test_note_facts.py",
                            "tests/test_note_checks.py", "tests/test_note_ai_call.py",
                            "tests/test_morning_note.py", "tests/test_note_dashboard.py",
                            "tests/test_note_repo_rules.py",
                            "ios/RingKit/Sources/RingScores/NoteWording.swift",
                            "ios/RingKit/Tests/RingScoresTests/NoteWordingGoldenTests.swift",
                            "ios/RingKit/Tests/RingScoresTests/NoteWordingTests.swift",
                            "tools/make_note_wording_golden.py", "tools/note_trial.py"]
CHANGED_DOCS = ["README.md", "CHANGELOG.md", "SECURITY.md", "docs/PRIVACY.md", "docs/ACCURACY.md"]


def documents():
    """Every Markdown document in the repository, outside caches and environments."""
    skip = {".git", ".venv", "__pycache__", ".hypothesis", ".pytest_cache", "node_modules"}
    return sorted(p for p in REPO.rglob("*.md")
                  if not any(part in skip or part.startswith(".venv") for part in p.relative_to(REPO).parts))


def read(rel) -> str:
    return (REPO / rel).read_text(encoding="utf-8")


# ---------------------------------------------------------------- 55

def test_switch_file_is_ignored_and_not_tracked():
    lines = [ln.strip() for ln in read(".gitignore").splitlines()]
    patterns = [ln for ln in lines if ln and not ln.startswith("#")]
    assert any(fnmatch.fnmatch("morning-note.local.json", p) for p in patterns)
    if not (REPO / ".git").exists() or not shutil.which("git"):
        pytest.skip("not a git checkout")
    # The owner's own switch file may exist in the folder; it must never be tracked.
    tracked = subprocess.run(["git", "-C", str(REPO), "ls-files", "--", "*.local.json"],
                             capture_output=True, text=True)
    if tracked.returncode != 0:
        pytest.skip("git could not list the files")
    assert tracked.stdout.strip() == ""


# ---------------------------------------------------------------- 56

def test_auto_sync_order_and_exit_status():
    text = read("scripts/auto_sync.sh")
    lines = text.splitlines()

    def index(pred, start=0):
        for i in range(start, len(lines)):
            if pred(lines[i]):
                return i
        raise AssertionError("line not found")

    defined = index(lambda ln: ln.startswith("note_step()"))
    done = index(lambda ln: ln.startswith("DONE="))
    assert defined < done
    skip = 'if [[ "$DONE" -gt 0 && "$1" != "--force" ]]; then echo "already synced today; skipping"; exit 0; fi'
    assert skip in lines
    backup = index(lambda ln: ln.strip().startswith("./scripts/backup_db.sh"))
    battery = index(lambda ln: "osascript" in ln and "Ring battery is" in ln)
    switch = index(lambda ln: ln.strip() == "if [[ $DASH -eq 0 && $BK -eq 0 && -f morning-note.local.json ]]; then")
    call = index(lambda ln: ln.strip() == "note_step --after-sync")
    rebuild = index(lambda ln: "build_dashboard.py" in ln, call)
    end_if = index(lambda ln: ln.strip() == "fi", call)
    assert backup < battery < switch < call < rebuild < end_if
    assert lines[rebuild].rstrip().endswith("|| true")
    ok_line = index(lambda ln: ln.strip().startswith('echo "ok: battery'))
    clean = index(lambda ln: "last-clean-autosync.txt" in ln and not ln.lstrip().startswith("#"))
    assert ok_line < clean < switch
    assert lines[clean - 1].strip() == "if [[ $DASH -eq 0 && $BK -eq 0 ]]; then"   # only after a clean run
    assert lines[backup].strip().startswith("./scripts/backup_db.sh; BK=$?")
    assert not re.search(r"(?m)^\s*set\s+-[a-z]*e", text)
    assert "{1..70}" in text and "kill -KILL" in text and "kill -TERM" in text
    assert "rm -f logs/.fails-*(N)" in text
    assert '[[ "$a" == "--note-selftest" ]]; then note_step --self-test-background; exit 0; fi' in text
    # The note step is reached only from the success branch: never before the sync.
    sync = index(lambda ln: "ring_sync.py" in ln)
    assert sync < call and lines[call].startswith("    ")
    # The function always returns 0.
    body = "\n".join(lines[defined:index(lambda ln: ln == "}", defined) + 1])
    assert body.rstrip().endswith("return 0\n}")


# ---------------------------------------------------------------- 57 (amended)

# Built from pieces, so that this file itself never spells a model name (BUILD-RULES rule 3).
_NAMES = ["son" + "net", "op" + "us", "hai" + "ku", "fa" + "ble", "myth" + "os"]
MODEL_WORDS = re.compile(r"(?i)\b(" + "|".join(_NAMES) + r")\b|claude-[a-z]+-\d|claude-\d")


# The phone's code, its build settings, its golden files and the tools, besides the note modules,
# the prompt, every document and every test. Local.xcconfig is left out: it is git-ignored, never in
# the repository, and is where the owner's Mac keeps the phone's model id (spec section 5).
PHONE_AND_TOOLS = ["ios/**/*.swift", "ios/**/*.xcconfig*", "ios/**/Info.plist", "ios/**/Golden/*.json", "tools/*.py"]
NOT_IN_THE_REPOSITORY = {"ios/RingDiary/Config/Local.xcconfig"}


def test_no_model_name_or_tier_alias_anywhere():
    targets = (NOTE_MODULES + ["mac/note_prompt.txt"] + [str(p.relative_to(REPO)) for p in documents()]
               + [str(p.relative_to(REPO)) for p in sorted((REPO / "tests").glob("*.py"))]
               + [str(p.relative_to(REPO)) for pattern in PHONE_AND_TOOLS for p in sorted(REPO.glob(pattern))
                  if ".build" not in p.parts and str(p.relative_to(REPO)) not in NOT_IN_THE_REPOSITORY])
    assert "README.md" in targets and "docs/PRIVACY.md" in targets
    for rel in ("ios/RingKit/Sources/RingScores/NoteWording.swift", "tools/note_trial.py",
                "tools/make_note_wording_golden.py", "ios/RingKit/Tests/RingScoresTests/Golden/note_wording.json",
                "ios/RingDiary/Config/Shared.xcconfig", "ios/RingDiary/Config/Info.plist"):
        assert rel in targets, rel
    for rel in targets:
        found = MODEL_WORDS.search(read(rel))
        assert found is None, f"{rel}: {found.group(0)!r}"


def test_no_default_model():
    assert note_ai.DEFAULT_MODEL is None
    assert note_ai.command(Path("/x/claude"), note_ai._model({}), Path("/w/p.txt")).count("--model") == 0


# ---------------------------------------------------------------- 58

def test_no_borrowed_code_wording():
    # Built from pieces so this file does not contain the phrases it looks for.
    phrases = ["based" + " on", "ported" + " from", "derived" + " from", "translated" + " from"]
    pattern = re.compile("|".join(phrases), re.IGNORECASE)
    for rel in NEW_FILES + CHANGED_DOCS + ["scripts/auto_sync.sh"]:
        found = pattern.search(read(rel))
        assert found is None, f"{rel}: {found.group(0)!r}"


# ---------------------------------------------------------------- 59

def test_prompt_has_no_digit():
    assert re.search(r"\d", read("mac/note_prompt.txt")) is None
