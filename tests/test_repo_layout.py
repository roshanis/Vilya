"""Repository layout checks for the unified Apple-platform Swift architecture."""
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS = ROOT / "scripts"
PROGRAM_ENDINGS = {".py", ".sh", ".c", ".html", ".txt"}
TOP_LEVEL_TEXT = {"requirements.txt", "requirements-dev.txt"}

# Legacy CODEOWNERS paths that belonged to the retired Python reference/spare stack;
# `.github/CODEOWNERS` is protected by AGENTS.md and cleaned up by Claude on merge.
RETIRED_CODEOWNER_PREFIXES = ("/reference/", "/scripts/ring_sync.sh", "/scripts/backup_db.sh",
                              "/tools/diag.py", "/tools/probe.py", "/tools/scan.py", "/tools/unpair_ring.py")


def _tracked() -> list[str]:
    if not (ROOT / ".git").exists() or not shutil.which("git"):
        pytest.skip("needs the git checkout")
    done = subprocess.run(["git", "-C", str(ROOT), "ls-files"], capture_output=True, text=True, check=True)
    return done.stdout.split("\n")


def test_no_program_is_loose_at_the_top_level():
    loose = [f for f in _tracked() if f and "/" not in f and Path(f).suffix in PROGRAM_ENDINGS
             and f not in TOP_LEVEL_TEXT]
    assert loose == [], f"unexpected top-level files: {loose}"


def test_swift_packages_and_apps_are_in_expected_places():
    assert (ROOT / "ios" / "RingKit" / "Package.swift").is_file()
    assert (ROOT / "ios" / "RingDiaryCore" / "Package.swift").is_file()
    assert (ROOT / "ios" / "RingDiary" / "RingDiary.xcodeproj" / "project.pbxproj").is_file()
    assert (ROOT / "macos" / "VilyaMac" / "Package.swift").is_file()
    assert (SCRIPTS / "autosync_uninstall.sh").is_file()


def test_active_codeowners_paths_exist():
    """Every non-retired path listed in .github/CODEOWNERS resolves to a real file or directory."""
    missing = []
    for line in (ROOT / ".github" / "CODEOWNERS").read_text(encoding="utf-8").splitlines():
        line = line.split("#", 1)[0].strip()
        if not line:
            continue
        pattern = line.split()[0]
        if pattern == "*" or any(pattern.startswith(p) for p in RETIRED_CODEOWNER_PREFIXES):
            continue
        rel = pattern.lstrip("/")
        if not (ROOT / rel).exists():
            missing.append(pattern)
    assert missing == [], f"missing active CODEOWNERS paths: {missing}"


def test_the_documents_describe_the_swift_layout():
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    assert "## Repository layout" in readme
    assert "ios/RingKit/" in readme and "macos/VilyaMac/" in readme
    architecture = (ROOT / "docs" / "ARCHITECTURE.md").read_text(encoding="utf-8")
    assert "`ios/RingKit/`" in architecture and "`macos/VilyaMac/`" in architecture
