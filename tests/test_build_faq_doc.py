"""docs/BUILD-FAQ.md is linked from the README and does not drift from the files it describes."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FAQ = ROOT / "docs" / "BUILD-FAQ.md"


def test_the_faq_is_linked_from_the_readme():
    assert "(docs/BUILD-FAQ.md)" in (ROOT / "README.md").read_text(encoding="utf-8")


def test_every_file_the_faq_names_exists():
    text = FAQ.read_text(encoding="utf-8")
    names = set(re.findall(r"`((?:docs/)?[A-Z][A-Z-]+\.md)`", text)) | set(re.findall(r"\]\(([A-Z-]+\.md)\)", text))
    assert len(names) >= 4, names
    for name in names:
        assert (ROOT / name).exists() or (ROOT / "docs" / name).exists(), name


def test_every_question_has_an_answer_and_nothing_is_left_to_fill_in():
    text = FAQ.read_text(encoding="utf-8")
    assert "to fill in" not in text and "TODO" not in text and "@" not in text
    lines = text.splitlines()
    questions = [i for i, line in enumerate(lines) if re.match(r"^\*\*.+\?\*\*", line)]
    assert len(questions) >= 30
    for i in questions:
        after = lines[i][lines[i].index("?**") + 3:].strip()
        if not after:
            rest = [l for l in lines[i + 1:i + 4] if l.strip()]
            assert rest and not rest[0].startswith(("**", "#")), lines[i]


def test_the_faq_agrees_with_the_rule_files():
    text = FAQ.read_text(encoding="utf-8")
    agents = (ROOT / "AGENTS.md").read_text(encoding="utf-8")
    privacy = (ROOT / "docs" / "PRIVACY.md").read_text(encoding="utf-8")
    # The FAQ says the app has no network code; PRIVACY.md is where that is promised and tested.
    assert "no network code" in text and "no network code" in privacy
    # The agents it names are the ones the rules name.
    for agent in ("Antigravity", "Codex", "Claude"):
        assert agent in text and agent in agents
    # Wellness wording: the only use of "diagnose" is to say the app does not.
    lowered = text.lower()
    assert lowered.count("diagnos") == lowered.count("doesn't diagnose")
    for word in ("clinical", "abnormal", "disease"):
        assert word not in lowered, word
