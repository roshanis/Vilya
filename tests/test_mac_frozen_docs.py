"""The rule that the iPhone app is the product and the Mac code is frozen is written where agents
and people read it, every file it names really exists, and the removed Mac-only extras stay gone."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
AGENTS = (ROOT / "AGENTS.md").read_text(encoding="utf-8")
HEADING = "## The iPhone app is the product; the Mac code is frozen"


def _section() -> str:
    start = AGENTS.index(HEADING)
    end = AGENTS.index("\n## ", start + len(HEADING))
    return AGENTS[start:end]


def test_agents_md_says_no_new_mac_only_features():
    section = _section()
    assert "Do **not** add new\nfeatures that only work on the Mac" in section
    assert "only fix bugs and safety problems" in section
    assert "Do not bring any of them back" in section


def test_every_file_the_rule_names_exists():
    paths = re.findall(r"`((?:reference|scripts|tools|vendor)/[^`]*)`", _section())
    assert len(paths) >= 25
    for path in paths:
        found = list(ROOT.glob(path)) if "*" in path else [ROOT / path]
        assert found and all(f.exists() for f in found), path


def test_every_reference_module_feeds_a_golden_maker():
    makers = "".join(p.read_text(encoding="utf-8") for p in (ROOT / "tools").glob("make_*_golden.py"))
    reference = _section().split("- **Spare manual sync.**")[0]
    for module in re.findall(r"`reference/([a-z_]+)\.py`", reference):
        assert re.search(rf"\b{module}\b", makers), module


def test_every_mac_program_is_named_somewhere_in_the_rule():
    section = _section()
    for path in sorted((ROOT / "reference").glob("*.py")):
        assert f"reference/{path.name}" in section, path.name
    for path in sorted((ROOT / "scripts").glob("*.sh")):
        assert f"scripts/{path.name}" in section, path.name


def test_the_removed_extras_are_gone():
    for path in ("scripts/auto_sync.sh", "scripts/autosync_install.sh", "scripts/ringsync_launcher.c",
                 "scripts/link_log.sh", "scripts/linklog_install.sh", "scripts/ring_check.sh",
                 "reference/dashboard_template.html", "reference/morning_note.py", "reference/doctor.py",
                 "reference/export_csv.py", "reference/import_phone_backup.py", "vendor"):
        assert not (ROOT / path).exists(), path
    # mac/ is now reference/. An older checkout may keep git-ignored __pycache__ there; nothing else.
    left = [p for p in (ROOT / "mac").rglob("*") if p.is_file() and "__pycache__" not in p.parts]
    assert left == [], left


def test_contributing_and_readme_say_the_same():
    contributing = (ROOT / "CONTRIBUTING.md").read_text(encoding="utf-8")
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    assert "## The Mac code is frozen" in contributing
    assert "## The iPhone app is the product" in readme
    assert "reference copy" in readme and "frozen spare" in readme
    assert "Mac dashboard parity" not in readme
