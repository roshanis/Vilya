# SPDX-License-Identifier: MIT
"""Checks for docs/FAQ.md: linked from README, covers storage estimates, backup recovery caveats,
privacy, fixed vs. own-history score scope, and every local markdown link resolves to a real file."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FAQ = ROOT / "docs" / "FAQ.md"


def test_faq_exists_and_is_linked_from_readme():
    assert FAQ.is_file()
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    assert "[docs/FAQ.md](docs/FAQ.md)" in readme


def test_faq_covers_storage_backups_privacy_and_scope():
    text = FAQ.read_text(encoding="utf-8")
    lower = text.lower()
    assert "without rowid" in lower
    assert "raw_packets" in text
    assert "sqlite3_backup_init" in text
    assert "ring-phone-YYYY-MM-DD.db.gz" in text
    assert "AES-256-GCM" in text
    assert "never deletes old backup files" in lower
    assert "not a medical device" in lower
    assert "your own history" in lower
    # Recovery caveats and accurate scope (Codex & Claude review on PR 69).
    assert "icloud keychain" in lower
    assert "losing the phone leaves locked copies unreadable" in lower
    assert "day-tags.json" in text and "morning-checkins.json" in text and "experiments.json" in text
    assert "icloud backup" in lower
    assert "fixed targets" in lower and "10,000 steps" in lower
    assert "makes no network requests" in lower
    assert "no network code" not in lower
    assert "\u2014" not in text  # repo prose avoids em-dashes


def test_faq_links_resolve():
    text = FAQ.read_text(encoding="utf-8")
    links = re.findall(r"\[[^\]]+\]\(([^)]+)\)", text)
    assert links, "expected doc links in docs/FAQ.md"
    for target in links:
        if target.startswith(("http://", "https://", "#")):
            continue
        rel = target.split("#", 1)[0]
        assert (FAQ.parent / rel).exists(), target
