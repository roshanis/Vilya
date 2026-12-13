"""The rule that the iPhone app is the product and the Mac code is frozen is written where agents
and people read it, and every file it names really exists (so the lists stay true as files move)."""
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


def test_every_file_the_rule_names_exists():
    paths = re.findall(r"`((?:mac|scripts|tools|vendor)/[^`]*)`", _section())
    assert len(paths) >= 25
    for path in paths:
        found = list(ROOT.glob(path)) if "*" in path else [ROOT / path]
        assert found and all(f.exists() for f in found), path


def test_every_reference_module_feeds_a_golden_maker():
    makers = "".join(p.read_text(encoding="utf-8") for p in (ROOT / "tools").glob("make_*_golden.py"))
    reference = _section().split("- **Spare manual sync.**")[0]
    for module in re.findall(r"`mac/([a-z_]+)\.py`", reference):
        assert re.search(rf"\b{module}\b", makers), module


def test_every_mac_python_file_is_named_somewhere_in_the_rule():
    section = _section()
    for path in sorted((ROOT / "mac").glob("*.py")):
        if path.name in ("vilya.py", "settings.py"):
            continue  # the ./vilya launcher shrinks with what is left; settings belongs to the spare sync
        assert f"mac/{path.name}" in section, path.name


def test_contributing_and_readme_say_the_same():
    contributing = (ROOT / "CONTRIBUTING.md").read_text(encoding="utf-8")
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    assert "## The Mac code is frozen" in contributing
    assert "## The iPhone app is the product" in readme
    assert "reference copy" in readme and "frozen spare" in readme
    assert "Mac dashboard parity" not in readme
