"""today.json's shape: the small daily summary the iPhone app can read (docs/IPHONE.md). The Mac no longer
writes the file; build_dashboard.today_payload stays as the reference for the app's fixture."""
import json
import re
import sys
from datetime import date, datetime, time
from pathlib import Path


import build_dashboard as B
import demo_data
import store

HERE = Path(__file__).resolve().parent.parent
DAY = date(2026, 11, 13)
DAY_KEYS = {"date", "sleep", "readiness", "activity", "calibrating", "steps", "asleep_minutes",
            "sleep_window", "insights"}


def _demo(tmp_path, today=DAY):
    demo_data.build(tmp_path / "demo.db", today=today)
    return store.connect(str(tmp_path / "demo.db"))


def _payload(db, today=DAY, now=None):
    return B.today_payload(B.build_data(db, today, link_csv=False, now=now or datetime.combine(today, time(9))))


def test_shape_is_small_and_fixed(tmp_path):
    p = _payload(_demo(tmp_path))
    assert set(p) == {"schema", "kind", "generated_at", "day", "last_sync", "battery", "note", "days"}
    assert p["schema"] == 1 and p["kind"] == "ring-diary-today"
    assert p["day"] == "2026-11-13" and p["generated_at"] == "2026-11-13T09:00"
    assert len(p["days"]) == B.TODAY_DAYS
    assert [d["date"] for d in p["days"]] == sorted(d["date"] for d in p["days"])
    assert p["days"][-1]["date"] == "2026-11-13"
    for d in p["days"]:
        assert set(d) == DAY_KEYS
        assert set(d["insights"]) == {"sleep", "readiness", "activity"}
        for k in ("sleep", "readiness", "activity"):
            assert d[k] is None or 0 <= d[k] <= 100
    assert set(p["battery"]) == {"percent", "label"}


def test_scores_match_the_dashboard(tmp_path):
    db = _demo(tmp_path)
    data = B.build_data(db, DAY, link_csv=False, now=datetime.combine(DAY, time(9)))
    p = B.today_payload(data)
    want = data["days"][-1]
    got = p["days"][-1]
    assert got["sleep"] == want["sleep"]["score"]
    assert got["readiness"] == want["readiness"]["score"]
    assert got["activity"] == want["activity"]["score"]
    assert got["insights"]["sleep"] == want["insights"]["sleep"]
    assert got["steps"] == want["metrics"]["steps"]


def test_no_raw_series_ring_identity_or_paths(tmp_path):
    text = json.dumps(_payload(_demo(tmp_path)))
    for word in ("intraday", "hypnogram", "baseline", "battery_rates", "link_hours", "instructions", "sent"):
        assert f'"{word}"' not in text
    assert not re.search(r"([0-9A-F]{2}:){5}[0-9A-F]{2}", text, re.I)   # no Bluetooth address
    assert not re.search(r"\bR\d\d_[0-9A-F]{4}\b", text)                  # no ring name
    assert "/Users/" not in text and "/home/" not in text


def test_empty_database_still_gives_today():
    p = _payload(store.connect(":memory:"))
    assert p["days"][-1]["date"] == "2026-11-13"
    assert p["days"][-1]["sleep"] is None and p["last_sync"] is None
    assert p["battery"] == {"percent": None, "label": "unknown"} and p["note"] is None
    json.dumps(p)


def test_last_sync_and_battery():
    db = store.connect(":memory:")
    db.execute("INSERT INTO sync_runs (synced_at, battery) VALUES ('2026-11-13T08:01', 76)")
    p = _payload(db)
    assert p["last_sync"] == "2026-11-13 08:01"
    assert p["battery"] == {"percent": 76, "label": "76%"}


def _morning(db):
    """This morning's page (no fixed clock), as the 08:00 build makes it."""
    return B.today_payload(B.build_data(db, DAY, link_csv=False))


def _note(text="Your ring's sleep record last night was 7h 10m.", source="plain", day=DAY):
    return {"day": day, "facts": {}, "note_values": {}, "plain": text, "fixed": "", "source": source,
            "ai_text": text if source == "ai" else None, "reason": "none"}


def test_this_mornings_note_is_included_with_its_author(tmp_path):
    db = _demo(tmp_path)
    store.save_note(db, _note(source="ai"))
    n = _morning(db)["note"]
    assert n["day"] == "2026-11-13" and n["author"] == "claude"
    assert n["text"].startswith("Your ring's sleep record")
    assert set(n) == {"day", "text", "author", "newer_data"}


def test_a_plain_note_says_plain(tmp_path):
    db = _demo(tmp_path)
    store.save_note(db, _note(source="plain"))
    n = _morning(db)["note"]
    # a stored plain note whose facts differ from now is worked out again, as on the dashboard
    assert n is not None and n["author"] == "plain" and n["text"]


def test_a_note_for_a_fixed_day_page_is_left_out(tmp_path):
    """--today pages are for looking back; the phone only ever gets this morning's note."""
    db = _demo(tmp_path)
    store.save_note(db, _note(source="ai"))
    data = B.build_data(db, DAY, link_csv=False, now=datetime.combine(DAY, time(12)))
    assert data["note"]["fixed_day"] is True
    assert B.today_payload(data)["note"] is None


# ---------------------------------------------------------------- the fixture and the 7 days

def test_today_json_is_git_ignored():
    assert "today.json" in (HERE / ".gitignore").read_text().split()


def test_the_swift_tests_read_what_the_mac_writes():
    """The iPhone app's tests decode this synthetic file; it must be what build_dashboard.today_payload
    gives. If this fails, run: .venv/bin/python tools/make_today_fixture.py"""
    sys.path.insert(0, str(HERE / "tools"))
    import make_today_fixture as M
    assert M.FIXTURE.read_text() == M.fixture_text()


def test_only_the_last_7_calendar_days_are_sent(tmp_path):
    """After a week off, older scores must not show up as 'the last 7 days'. build_data leaves out
    days without data, so a gap looks like this."""
    data = B.build_data(_demo(tmp_path), DAY, link_csv=False, now=datetime.combine(DAY, time(9)))
    data["days"] = [d for d in data["days"] if not ("2026-11-01" <= d["date"] < "2026-11-13")]
    assert len(data["days"]) > B.TODAY_DAYS
    dates = [d["date"] for d in B.today_payload(data)["days"]]
    assert dates == ["2026-11-13"]
