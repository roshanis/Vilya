# SPDX-License-Identifier: MIT
"""Checks for docs/FAQ.md: linked from README, covers storage growth, backups, privacy and scope,
and every local markdown link resolves to a real file."""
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
    assert "ring-phone-YYYY-MM-DD.db.gz" in text
    assert "AES-256-GCM" in text
    assert "never deletes old backup files" in lower
    assert "not a medical device" in lower
    assert "your own history" in lower


def test_faq_links_resolve():
    text = FAQ.read_text(encoding="utf-8")
    links = re.findall(r"\[[^\]]+\]\(([^)]+)\)", text)
    assert links, "expected doc links in docs/FAQ.md"
    for target in links:
        if target.startswith(("http://", "https://", "#")):
            continue
        rel = target.split("#", 1)[0]
        assert (FAQ.parent / rel).exists(), target
