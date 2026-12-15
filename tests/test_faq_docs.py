# SPDX-License-Identifier: MIT
"""Checks for docs/FAQ.md: linked from README, covers storage estimates, backup recovery caveats,
privacy, fixed vs. own-history score scope, and every local markdown link resolves to a real file."""
import re
import sqlite3
from datetime import datetime, timedelta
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


def test_faq_daily_slot_counts_match_store(tmp_path):
    """Fill every sensor slot for one synthetic day into RingStore's samples(kind, ts) WITHOUT ROWID
    schema and verify docs/FAQ.md cites the exact resulting row counts (504 at 30-min HR, 744 at 5-min HR)."""
    def full_day_samples(hr_interval_min: int) -> int:
        db = sqlite3.connect(tmp_path / f"day-{hr_interval_min}.db")
        db.execute(
            "CREATE TABLE samples (kind TEXT, ts TEXT, value REAL, PRIMARY KEY (kind, ts)) WITHOUT ROWID"
        )
        day0 = datetime(2026, 1, 1, 0, 0)
        step_rows = []
        for i in range(96):
            ts = (day0 + timedelta(minutes=15 * i)).strftime("%Y-%m-%dT%H:%M")
            step_rows.extend([("steps", ts, 50 + i), ("calories", ts, 5.0), ("distance", ts, 35.0)])
        db.executemany("INSERT OR REPLACE INTO samples (kind, ts, value) VALUES (?, ?, ?)", step_rows)
        hr_rows = [
            ("hr", (day0 + timedelta(minutes=hr_interval_min * i)).strftime("%Y-%m-%dT%H:%M"), 60 + (i % 20))
            for i in range(1440 // hr_interval_min)
        ]
        db.executemany("INSERT OR REPLACE INTO samples (kind, ts, value) VALUES (?, ?, ?)", hr_rows)
        for kind, val in (("hrv", 40.0), ("stress", 30.0), ("temp", 36.2)):
            rows = [
                (kind, (day0 + timedelta(minutes=30 * i)).strftime("%Y-%m-%dT%H:%M"), val)
                for i in range(48)
            ]
            db.executemany("INSERT OR REPLACE INTO samples (kind, ts, value) VALUES (?, ?, ?)", rows)
        spo2_rows = [
            ("spo2", (day0 + timedelta(hours=i)).strftime("%Y-%m-%dT%H:%M"), 97.0)
            for i in range(24)
        ]
        db.executemany("INSERT OR REPLACE INTO samples (kind, ts, value) VALUES (?, ?, ?)", spo2_rows)
        # Repeated syncs upsert the same (kind, ts) key without adding duplicate rows.
        db.executemany("INSERT OR REPLACE INTO samples (kind, ts, value) VALUES (?, ?, ?)", hr_rows)
        count = db.execute("SELECT COUNT(*) FROM samples").fetchone()[0]
        db.close()
        return count

    count_30m = full_day_samples(30)
    count_5m = full_day_samples(5)
    assert count_30m == 504
    assert count_5m == 744

    text = FAQ.read_text(encoding="utf-8")
    assert f"{count_30m} rows/day" in text
    assert f"{count_5m} rows/day" in text
    assert "740 rows/day" not in text and "980 rows/day" not in text


def test_faq_links_resolve():
    text = FAQ.read_text(encoding="utf-8")
    links = re.findall(r"\[[^\]]+\]\(([^)]+)\)", text)
    assert links, "expected doc links in docs/FAQ.md"
    for target in links:
        if target.startswith(("http://", "https://", "#")):
            continue
        rel = target.split("#", 1)[0]
        assert (FAQ.parent / rel).exists(), target
