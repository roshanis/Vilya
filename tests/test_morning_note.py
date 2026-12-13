"""Morning note: the entry point morning_note.py and auto_sync.sh, tests 34 to 47 of spec 9.2.

Every call goes to tests/fake_claude.py. The real program is never found: CANDIDATES is
empty (conftest.py), PATH is never searched, and a child Python started here patches the
same names before it runs. osascript and open are never started: conftest.py points them
at missing files, and tests that need them use small stand-in scripts in tmp_path.
All data here is made up."""
import json
import os
import re
import shutil
import signal
import stat
import subprocess
import sys
import time
from datetime import date, datetime, time as dtime, timedelta
from pathlib import Path

import pytest

import morning_note as mn
import note_ai
import note_facts as nf
import store
from conftest import RUN_MARK

REPO = Path(__file__).resolve().parent.parent
DAY = date(2026, 11, 15)
FAST_LADDER = ((signal.SIGINT, 0.5), (signal.SIGTERM, 0.5), (signal.SIGKILL, 0.5))
PROMPT = (REPO / "mac" / "note_prompt.txt").read_text(encoding="utf-8")

RAW_A = ("Your ring's sleep record last night was {night_length}, from {bedtime} to {wake_time}. "
         "Yesterday your ring counted {steps_yesterday}.")
FINAL_A = "Your ring's sleep record last night was 6h 55m, from 23:52 to 06:47. Yesterday your ring counted 6,912 steps."
PLAIN_A = "Your ring's sleep record last night was 6h 55m, from 23:52 to 06:47. Yesterday the ring counted 6,912 steps."
FACTS_A = {"data_stage": "learning", "last_night": "recorded", "short_night": False,
           "night_length_vs_usual": None, "bedtime_vs_usual": None,
           "steps_yesterday": "recorded", "steps_yesterday_vs_usual": None,
           "body_signals": False, "suggestion": "none"}
PAYLOAD_A = nf.payload_text(FACTS_A)
AI_B = ("Last night was a short night: your ring recorded 4h 50m of sleep, from 01:55 to 06:45, which is "
        "shorter than your usual 7h 15m. You went to sleep later than your usual 23:35. Yesterday you logged "
        "7,940 steps, about your usual. An earlier night tonight may help.")
LOG_LINE = re.compile(r"^note: (ai|plain) \(([a-z_]+)\) \d+\.\d s$")


@pytest.fixture(autouse=True)
def _fast(monkeypatch):
    """Small time limits (spec 9.1)."""
    monkeypatch.setattr(note_ai, "AUTH_LIMIT_S", 2)
    monkeypatch.setattr(note_ai, "CALL_LIMIT_S", 2)
    monkeypatch.setattr(note_ai, "CALL_MIN_S", 1)
    monkeypatch.setattr(note_ai, "LADDER", FAST_LADDER)
    monkeypatch.setattr(note_ai, "AUTH_LADDER", FAST_LADDER)
    yield
    assert note_ai.ACTIVE == []


@pytest.fixture
def notes(monkeypatch):
    """Records every notification instead of showing it."""
    sent = []

    def record(title, body):
        sent.append((title, body))
        return True

    monkeypatch.setattr(mn, "notify", record)
    return sent


# ---------------------------------------------------------------- helpers

def add_night(db, wake: date, bed: str, minutes: int):
    h, m = map(int, bed.split(":"))
    day = wake - timedelta(days=1) if h >= 12 else wake
    start = datetime.combine(day, dtime(h, m))
    store.upsert_sleep(db, [{"start": start, "end": start + timedelta(minutes=minutes), "stages": []}])
    return start


def add_steps(db, d: date, n: int):
    store.upsert_steps(db, [(datetime.combine(d, dtime(12)), n, 0, 0)])


def add_body(db, start: datetime, rhr: float, temp: float):
    t = start + timedelta(minutes=30)
    store.upsert_series(db, "hr", [(t, rhr)])
    store.upsert_series(db, "temp", [(t, temp)])


def make_db(tmp_path, kind="a", name="ring-test.db"):
    """kind "a": example (a) of spec 3.6, plus a night for the next day ("a2").
    "empty": no night. "body": 14 prior nights and a body-signals night."""
    path = tmp_path / name
    db = store.connect(str(path))
    try:
        if kind in ("a", "a2"):
            add_night(db, DAY, "23:52", 415)
            add_steps(db, DAY - timedelta(days=1), 6912)
        if kind == "a2":
            add_night(db, DAY + timedelta(days=1), "23:40", 430)
            add_steps(db, DAY, 7000)
        if kind == "body":
            for i in range(1, 15):
                add_body(db, add_night(db, DAY - timedelta(days=i), "23:00", 435), 55, 36.5)
            add_body(db, add_night(db, DAY, "23:00", 435), 61, 37.1)
    finally:
        db.close()
    return path


def row_for(path, day=DAY):
    db = store.connect(str(path))
    try:
        return store.note_for_day(db, day)
    finally:
        db.close()


def count_rows(path):
    db = store.connect(str(path))
    try:
        return db.execute("SELECT COUNT(*) FROM morning_notes").fetchone()[0]
    finally:
        db.close()


def write_switch(content):
    text = content if isinstance(content, str) else json.dumps(content)
    mn.SETTINGS_FILE.write_text(text, encoding="utf-8")


def after_sync(path, day=DAY):
    return mn.main(["--after-sync", "--db", str(path), "--today", day.isoformat()])


def prompt_calls(fake):
    return [c for c in fake.calls() if c["argv"][:1] == ["-p"]]


def log_lines(out):
    return [ln for ln in out.splitlines() if ln.startswith("note")]


def alive(pid: int) -> bool:
    """True if pid is a running process (a zombie counts as gone)."""
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    try:
        fields = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
        return fields[0] != "Z"
    except (OSError, IndexError):
        return True


def kill_quietly(pid, group=False):
    try:
        (os.killpg if group else os.kill)(pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError, OSError):
        pass


RUNNER = """#!{python}
# A child Python for the tests: the same names as conftest.py are patched before main() runs.
import json, sys
from pathlib import Path
cfg = json.loads(Path({cfg!r}).read_text())
sys.path.insert(0, cfg["repo"])
import note_ai, morning_note
if cfg.get("argv_log"):
    Path(cfg["argv_log"]).write_text(json.dumps(sys.argv[1:]))
note_ai.CANDIDATES = [Path(p) for p in cfg["candidates"]]
note_ai.WORKDIR = Path(cfg["workdir"])
for k, v in cfg["note_ai"].items():
    setattr(note_ai, k, tuple((int(s), float(g)) for s, g in v) if k.endswith("LADDER") else v)
for k, v in cfg["paths"].items():
    setattr(morning_note, k, Path(v))
sys.exit(morning_note.main(cfg["args"]))
"""


def write_runner(tmp_path, name, args, candidates=(), argv_log=None, call_limit=2):
    """A script that runs morning_note.main(args) in a child Python with the test paths."""
    cfg = {
        "repo": str(REPO / "mac"), "args": list(args), "candidates": [str(c) for c in candidates],
        "workdir": str(note_ai.WORKDIR), "argv_log": str(argv_log) if argv_log else None,
        "note_ai": {"AUTH_LIMIT_S": 2, "CALL_LIMIT_S": call_limit, "CALL_MIN_S": 1,
                    "LADDER": [[int(s), g] for s, g in FAST_LADDER],
                    "AUTH_LADDER": [[int(s), g] for s, g in FAST_LADDER]},
        "paths": {k: str(getattr(mn, k)) for k in
                  ("SETTINGS_FILE", "SELFTEST_FILE", "CLEAN_SYNC_FILE", "OSASCRIPT", "OPEN", "APP", "DB")},
    }
    cfg_path = tmp_path / f"{name}.json"
    cfg_path.write_text(json.dumps(cfg), encoding="utf-8")
    script = tmp_path / name
    script.write_text(RUNNER.format(python=sys.executable, cfg=str(cfg_path)), encoding="utf-8")
    script.chmod(0o755)
    return script


# ---------------------------------------------------------------- 34 to 36: off, invalid, plain

def test_off_by_default(tmp_path, fake_claude, notes, capsys, monkeypatch):      # 34
    path = make_db(tmp_path)
    exe = fake_claude("ok", text=RAW_A)
    monkeypatch.setattr(note_ai, "CANDIDATES", [exe])     # even a findable tool is not used
    assert mn.load_settings() == (None, None)
    assert after_sync(path) == 0
    assert count_rows(path) == 0
    assert fake_claude.calls() == []
    assert notes == []
    assert capsys.readouterr().out == ""
    assert mn.main(["--after-sync"]) == 0
    assert not mn.DB.exists()                             # the database is not even opened


def test_run_after_sync_does_nothing_without_the_switch(tmp_path, notes):
    path = make_db(tmp_path)
    mn.run_after_sync(path, DAY, None, None)
    assert count_rows(path) == 0 and notes == []


@pytest.mark.parametrize("content", [
    "not json", "[]", "{}", '{"engine": "openai"}', '{"engine": "claude", "model": "Tier X"}',
    '{"engine": "claude", "model": "-x"}', '{"engine": "claude", "claude_path": "relative/claude"}',
    '{"engine": "claude", "claude_path": 7}', '{"engine": "claude", "notify": "yes"}', "",
])
def test_invalid_switch_file(tmp_path, fake_claude, notes, monkeypatch, content):   # 35
    path = make_db(tmp_path)
    exe = fake_claude("ok", text=RAW_A)
    monkeypatch.setattr(note_ai, "CANDIDATES", [exe])
    write_switch(content)
    assert mn.load_settings() == (None, "setting_unreadable")
    assert after_sync(path) == 0
    row = row_for(path)
    assert row["reason"] == "setting_unreadable" and row["source"] == "plain" and row["sent"] is None
    assert row["plain"] == PLAIN_A
    assert fake_claude.calls() == []
    assert notes == [("Morning note \u00b7 plain rules",
                      "AI note paused: the note setting could not be read. The plain note is on the dashboard.")]


def test_valid_switch_files():
    for content in ({"engine": "claude"}, {"engine": "plain", "notify": False},
                    {"engine": "claude", "model": "tier-x", "claude_path": "/opt/x/claude", "notify": True}):
        write_switch(content)
        assert mn.load_settings() == (content, None)
    assert mn.load_settings(mn.SETTINGS_FILE.parent / "missing.json") == (None, None)


def test_engine_plain(tmp_path, fake_claude, notes, monkeypatch, capsys):          # 36
    path = make_db(tmp_path)
    exe = fake_claude("ok", text=RAW_A)
    monkeypatch.setattr(note_ai, "CANDIDATES", [exe])
    write_switch({"engine": "plain", "notify": True})
    assert after_sync(path) == 0
    row = row_for(path)
    assert (row["source"], row["reason"], row["sent"], row["ai_text"]) == ("plain", "engine_plain", None, None)
    assert row["fixed"].startswith("The ring is still learning your normal: it has 1 night from the last four weeks, counting last night.")
    assert row["facts"] == FACTS_A
    assert fake_claude.calls() == []
    assert notes == [("Morning note \u00b7 plain rules", PLAIN_A)]
    assert len(PLAIN_A) <= 110
    lines = log_lines(capsys.readouterr().out)
    assert len(lines) == 1 and LOG_LINE.match(lines[0]).groups() == ("plain", "engine_plain")


def test_notify_false_keeps_the_note_on_the_dashboard_only(tmp_path, notes):
    path = make_db(tmp_path)
    write_switch({"engine": "plain", "notify": False})
    assert after_sync(path) == 0
    assert row_for(path)["reason"] == "engine_plain" and notes == []


# ---------------------------------------------------------------- 37 to 41: the call

def test_claude_ok(tmp_path, fake_claude, notes, capsys):                         # 37
    path = make_db(tmp_path)
    exe = fake_claude("ok", text=RAW_A)
    write_switch({"engine": "claude", "notify": True, "claude_path": str(exe)})
    assert after_sync(path) == 0
    row = row_for(path)
    assert row["source"] == "ai" and row["ai_text"] == FINAL_A and row["reason"] == "ok"
    assert row["sent"] == PAYLOAD_A and row["sent_instructions"] == PROMPT
    assert re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d", row["sent_at"])
    assert row["plain"] == PLAIN_A
    assert notes == [("Morning note \u00b7 Claude", FINAL_A)]
    lines = log_lines(capsys.readouterr().out)
    assert len(lines) == 1 and re.match(r"^note: ai \(ok\) \d+\.\d s$", lines[0])
    calls = prompt_calls(fake_claude)
    assert len(calls) == 1 and calls[0]["stdin"] == PAYLOAD_A
    assert "--model" not in calls[0]["argv"]


def test_model_setting_reaches_the_tool(tmp_path, fake_claude, notes):
    path = make_db(tmp_path)
    exe = fake_claude("ok", text=RAW_A)
    write_switch({"engine": "claude", "model": "tier-x", "claude_path": str(exe)})
    assert after_sync(path) == 0
    argv = prompt_calls(fake_claude)[0]["argv"]
    assert argv[argv.index("--model") + 1] == "tier-x"


def test_plain_note_is_stored_before_the_call(tmp_path, fake_claude, notes):     # 38
    path = make_db(tmp_path)
    exe = fake_claude("ok", text=RAW_A, db=path, day=DAY.isoformat())
    write_switch({"engine": "claude", "claude_path": str(exe)})
    assert after_sync(path) == 0
    calls = fake_claude.calls()
    auth = [c for c in calls if c["argv"] == ["auth", "status"]]
    call = prompt_calls(fake_claude)
    assert auth and auth[0]["row"] is True and auth[0]["sent_set"] is False
    assert len(call) == 1 and call[0]["row"] is True and call[0]["sent_set"] is True


FAILURES = [
    # (fake mode, reason, was the phrase list handed over)
    ("auth_401", "login_expired", True),
    ("not_logged_in", "logged_out", True),
    ("rate_429", "usage_limit", True),
    ("busy_529", "service_busy", True),
    ("model_bad", "model_unavailable", True),
    ("network", "no_network", True),
    ("unknown_option", "unknown_option", False),
    ("hang", "timeout", True),
    ("garbage", "odd_reply", True),
    ("empty", "empty_reply", True),
    ("error_exit0", "error_reply", True),
    ("error_as_success", "check_charset", True),
    ("huge", "odd_reply", True),
    ("auth_out", "logged_out", False),
    ("auth_apikey", "api_key_in_use", False),
    ("auth_hang", "login_not_readable", False),
]


@pytest.mark.parametrize("mode, reason, sent", FAILURES)
def test_every_failure_keeps_the_plain_note(tmp_path, fake_claude, notes, capsys, mode, reason, sent):   # 39
    path = make_db(tmp_path)
    exe = fake_claude(mode)
    write_switch({"engine": "claude", "claude_path": str(exe)})
    assert after_sync(path) == 0
    row = row_for(path)
    assert (row["source"], row["ai_text"], row["reason"]) == ("plain", None, reason)
    assert row["plain"] == PLAIN_A
    if sent:
        assert row["sent"] == PAYLOAD_A and row["sent_instructions"] == PROMPT and row["sent_at"]
    else:
        assert row["sent"] is None and row["sent_instructions"] is None and row["sent_at"] is None
    assert len(notes) == 1 and notes[0][0] == "Morning note \u00b7 plain rules"
    lines = log_lines(capsys.readouterr().out)
    assert len(lines) == 1 and LOG_LINE.match(lines[0]).groups() == ("plain", reason)


@pytest.mark.parametrize("text, reason", [
    ("SKIP", "declined"),
    ("Your ring's sleep record last night was {night_length}, a good night.", "check_judgement"),
])
def test_rejected_wording_keeps_the_plain_note(tmp_path, fake_claude, notes, text, reason):   # 39
    path = make_db(tmp_path)
    exe = fake_claude("ok", text=text)
    write_switch({"engine": "claude", "claude_path": str(exe)})
    assert after_sync(path) == 0
    row = row_for(path)
    assert (row["source"], row["ai_text"], row["reason"], row["sent"]) == ("plain", None, reason, PAYLOAD_A)
    assert notes == [("Morning note \u00b7 plain rules", PLAIN_A)]


def test_tool_not_installed(tmp_path, notes):                                    # 39
    path = make_db(tmp_path)
    write_switch({"engine": "claude"})
    assert after_sync(path) == 0
    row = row_for(path)
    assert (row["reason"], row["sent"]) == ("not_installed", None)
    assert notes == [("Morning note \u00b7 plain rules",
                      "AI note paused: the Claude tool was not found. The plain note is on the dashboard.")]


def test_ask_that_raises_gives_internal_error(tmp_path, fake_claude, notes, monkeypatch, capsys):   # 39
    path = make_db(tmp_path)
    exe = fake_claude("ok", text=RAW_A)
    write_switch({"engine": "claude", "claude_path": str(exe)})

    def broken(*a, **k):
        raise RuntimeError("made-up failure with a /made/up/path in it")

    monkeypatch.setattr(note_ai, "ask", broken)
    assert after_sync(path) == 0
    row = row_for(path)
    assert (row["source"], row["reason"], row["sent"]) == ("plain", "internal_error", None)
    assert row["plain"] == PLAIN_A
    out = capsys.readouterr().out
    assert log_lines(out) and LOG_LINE.match(log_lines(out)[0]).groups() == ("plain", "internal_error")
    assert "made-up" not in out and fake_claude.calls() == []


def test_failed_payload_guard_sends_nothing(tmp_path, fake_claude, notes, monkeypatch):
    path = make_db(tmp_path)
    exe = fake_claude("ok", text=RAW_A)
    write_switch({"engine": "claude", "claude_path": str(exe)})
    monkeypatch.setattr(nf, "payload_text", lambda facts: "free text 123\n")
    assert after_sync(path) == 0
    assert row_for(path)["reason"] == "internal_error" and fake_claude.calls() == []


def test_unusable_database_returns_0(tmp_path, notes, capsys):
    write_switch({"engine": "plain"})
    folder = tmp_path / "a-folder.db"
    folder.mkdir()
    assert after_sync(folder) == 0
    lines = log_lines(capsys.readouterr().out)
    assert len(lines) == 1 and LOG_LINE.match(lines[0]).groups() == ("plain", "internal_error")
    assert notes == []


def test_bad_arguments_return_0(capsys):
    for argv in ([], ["--nope"], ["--after-sync", "--today", "not-a-day"], ["--enable", "--disable"],
                 ["--after-sync", "--db"]):
        assert mn.main(argv) == 0
    assert "--enable" in capsys.readouterr().out


@pytest.mark.parametrize("kind, reason", [("empty", "nothing_to_send"), ("body", "body_signals")])
def test_no_call_without_a_full_night_or_on_a_body_signals_day(tmp_path, fake_claude, notes, kind, reason):   # 40
    path = make_db(tmp_path, kind)
    exe = fake_claude("ok", text=RAW_A)
    write_switch({"engine": "claude", "claude_path": str(exe)})
    assert after_sync(path) == 0
    row = row_for(path)
    assert (row["source"], row["reason"], row["sent"]) == ("plain", reason, None)
    assert fake_claude.calls() == []
    if kind == "body":
        assert row["facts"]["body_signals"] is True
        assert "overnight readings were a little different" in row["plain"]
    else:
        assert row["plain"].startswith("The ring sent no sleep record for last night.")


def test_at_most_one_request_per_day(tmp_path, fake_claude, notes, capsys):      # 41
    path = make_db(tmp_path)
    exe = fake_claude("ok", text=RAW_A)
    write_switch({"engine": "claude", "claude_path": str(exe)})
    assert after_sync(path) == 0
    first = row_for(path)
    assert first["sent"] == PAYLOAD_A
    capsys.readouterr()
    assert after_sync(path) == 0
    assert row_for(path) == first
    assert len(prompt_calls(fake_claude)) == 1
    assert len(notes) == 1


def test_a_day_without_a_send_may_try_again(tmp_path, fake_claude, notes):
    path = make_db(tmp_path)
    exe = fake_claude("ok", text=RAW_A)
    write_switch({"engine": "plain"})
    assert after_sync(path) == 0
    write_switch({"engine": "claude", "claude_path": str(exe)})
    assert after_sync(path) == 0
    assert row_for(path)["source"] == "ai" and count_rows(path) == 1


# ---------------------------------------------------------------- 42, 43: notifications

def test_action_notification_on_the_first_day_only(tmp_path, fake_claude):       # 42
    path = make_db(tmp_path, "a2")
    exe = fake_claude("auth_out")
    settings = {"engine": "claude", "claude_path": str(exe)}
    got = []
    mn.run_after_sync(path, DAY, settings, None, notifier=lambda t, b: got.append((t, b)))
    mn.run_after_sync(path, DAY + timedelta(days=1), settings, None, notifier=lambda t, b: got.append((t, b)))
    assert row_for(path)["reason"] == "logged_out"
    day2 = row_for(path, DAY + timedelta(days=1))
    assert day2["reason"] == "logged_out"
    assert got[0] == ("Morning note \u00b7 plain rules",
                      "AI note paused: Claude needs you to sign in again. The plain note is on the dashboard.")
    assert got[1] == ("Morning note \u00b7 plain rules", mn._opening(day2["plain"]))
    assert got[1][1].startswith("Your ring's sleep record last night was 7h 10m")


def test_notification_for():
    row = {"source": "ai", "ai_text": AI_B, "plain": PLAIN_A, "reason": "ok", "fixed": "Fixed sentence."}
    title, body = mn.notification_for(row, None)
    assert title == "Morning note \u00b7 Claude"
    assert body == ("Last night was a short night: your ring recorded 4h 50m of sleep, from 01:55 to 06:45, "
                    "which is shorter than\u2026")
    assert len(body) <= 110
    plain = {"source": "plain", "ai_text": None, "plain": PLAIN_A, "reason": "engine_plain", "fixed": "x"}
    assert mn.notification_for(plain, None) == ("Morning note \u00b7 plain rules", PLAIN_A)
    paused = dict(plain, reason="api_key_in_use")
    assert mn.notification_for(paused, None)[1] == (
        "AI note paused: Claude uses a pay-per-use key here. The plain note is on the dashboard.")
    assert mn.notification_for(paused, "api_key_in_use") == ("Morning note \u00b7 plain rules", PLAIN_A)
    assert mn.notification_for(dict(plain, reason="usage_limit"), None)[1] == PLAIN_A   # not an owner fix


def test_opening_sentences():                                                     # 43
    three = "One two three four five six seven eight nine ten. " * 3
    s = "Aaaa bbbb cccc dddd eeee ffff gggg hhhh iiii jjjj kkkk llll mmmm nnnn."   # 70 characters
    assert mn._opening(s + " " + s) == s                                          # 141 would not fit
    assert mn._opening(three.strip()) == ("One two three four five six seven eight nine ten. "
                                          "One two three four five six seven eight nine ten.")
    long_one = "word " * 40 + "end."
    cut = mn._opening(long_one)
    assert cut.endswith("\u2026") and len(cut) <= 110 and not cut[:-1].endswith(" ")
    assert mn._opening(PLAIN_A) == PLAIN_A


def _fake_osascript(tmp_path, sleep=0):
    log = tmp_path / "osascript-argv.json"
    script = tmp_path / "osascript-stand-in"
    script.write_text(f"#!{sys.executable}\nimport json, sys, time\n"
                      f"open({str(log)!r}, 'w').write(json.dumps(sys.argv[1:]))\n"
                      f"time.sleep({sleep})\n", encoding="utf-8")
    script.chmod(0o755)
    return script, log


def test_notify_passes_texts_as_arguments(tmp_path, monkeypatch):                # 43
    script, log = _fake_osascript(tmp_path)
    monkeypatch.setattr(mn, "OSASCRIPT", script)
    body = 'He said "hi" \\ end run -- tell app "Finder" to quit'
    assert mn.notify("Morning note \u00b7 plain rules", body) is True
    argv = json.loads(log.read_text())
    assert argv == ["-e", "on run argv",
                    "-e", "display notification (item 2 of argv) with title (item 1 of argv)",
                    "-e", "end run", "Morning note \u00b7 plain rules", body]
    assert all(body not in a for a in argv[:6])                                   # no script is built from it
    assert mn.notify("T", "-leading dash") is True
    assert json.loads(log.read_text())[-1] == "leading dash"


def test_notify_never_raises(tmp_path, monkeypatch):
    assert mn.notify("T", "B") is False                                           # osascript missing
    script, _ = _fake_osascript(tmp_path, sleep=5)
    monkeypatch.setattr(mn, "OSASCRIPT", script)
    monkeypatch.setattr(mn, "NOTIFY_LIMIT_S", 0.5)
    t = time.monotonic()
    assert mn.notify("T", "B") is False
    assert time.monotonic() - t < 3


# ---------------------------------------------------------------- 44: the switch commands

def test_enable_refused_without_a_clean_sync(tmp_path, fake_claude, monkeypatch, capsys):   # 44
    exe = fake_claude("ok", text=RAW_A)
    monkeypatch.setattr(note_ai, "CANDIDATES", [exe])
    mn.APP.mkdir()
    assert mn.main(["--enable"]) == 0
    assert capsys.readouterr().out.strip() == mn.MSG_NOT_YET
    assert mn.main(["--enable-plain"]) == 0
    assert capsys.readouterr().out.strip() == mn.MSG_NOT_YET
    assert not mn.SETTINGS_FILE.exists() and fake_claude.calls() == []


def test_enable_refused_without_ring_sync(tmp_path, fake_claude, monkeypatch, capsys):     # 44
    exe = fake_claude("ok", text=RAW_A)
    monkeypatch.setattr(note_ai, "CANDIDATES", [exe])
    mn.CLEAN_SYNC_FILE.write_text("2026-11-15 08:01:00\n")
    assert mn.main(["--enable"]) == 0
    assert capsys.readouterr().out.strip() == mn.MSG_NO_APP
    assert not mn.SETTINGS_FILE.exists() and fake_claude.calls() == []


def _ready(monkeypatch):
    mn.CLEAN_SYNC_FILE.write_text("2026-11-15 08:01:00\n")
    mn.APP.mkdir()
    monkeypatch.setenv("PYTHONDONTWRITEBYTECODE", "1")


def test_enable_with_a_real_background_test(tmp_path, fake_claude, monkeypatch, capsys):   # 44
    exe = fake_claude("ok", text=RAW_A)
    monkeypatch.setattr(note_ai, "CANDIDATES", [exe])
    _ready(monkeypatch)
    argv_log = tmp_path / "open-argv.json"
    stub = write_runner(tmp_path, "open-stand-in", ["--self-test-background"], candidates=[exe],
                        argv_log=argv_log, call_limit=10)
    monkeypatch.setattr(mn, "OPEN", stub)
    assert mn.main(["--enable"]) == 0
    out = capsys.readouterr().out.splitlines()
    assert out == ["Terminal test: OK.", mn.MSG_ON]
    assert json.loads(argv_log.read_text()) == ["-n", "-g", "-W", str(mn.APP), "--args", "--note-selftest"]
    assert json.loads(mn.SETTINGS_FILE.read_text()) == {"engine": "claude", "notify": True}
    assert stat.S_IMODE(mn.SETTINGS_FILE.stat().st_mode) == 0o600
    results = json.loads(mn.SELFTEST_FILE.read_text())
    assert results["terminal"]["result"] == "ok" and results["background"]["result"] == "ok"
    assert len(prompt_calls(fake_claude)) == 2                  # one from Terminal, one from "Ring Sync"


def _stub_open_writing(tmp_path, background):
    """An open stand-in that only writes a background result (None: writes nothing)."""
    script = tmp_path / "open-writer"
    code = [f"#!{sys.executable}", "import json, datetime"]
    if background is not None:
        code += [f"p = {str(mn.SELFTEST_FILE)!r}",
                 "try:\n    d = json.load(open(p))\nexcept Exception:\n    d = {}",
                 f"b = {background!r}",
                 "b.setdefault('at', datetime.datetime.now().isoformat(timespec='seconds'))",
                 "d['background'] = b",
                 "json.dump(d, open(p, 'w'))"]
    script.write_text("\n".join(code) + "\n", encoding="utf-8")
    script.chmod(0o755)
    return script


@pytest.mark.parametrize("background, expected", [
    ({"result": "logged_out"}, "The morning note was not switched on: " + nf.REASON_TEXT["logged_out"]),
    ({"result": "login_not_readable"}, "The morning note was not switched on: "
     + nf.REASON_TEXT["login_not_readable"] + " Plain notes still work: morning_note.py --enable-plain"),
    ({"result": "login_not_readable_sent"}, "The morning note was not switched on: Claude is signed in, but Ring "
     "Sync could not read the sign-in in the background. Only the made-up test phrases were sent. "
     "Plain notes still work: morning_note.py --enable-plain"),
    ({"result": "ok", "at": "2026-01-01T08:00:00"}, mn.MSG_STALE),
    (None, mn.MSG_STALE),
])
def test_enable_refused_unless_the_background_test_is_ok_and_fresh(tmp_path, fake_claude, monkeypatch,
                                                                   capsys, background, expected):   # 44
    exe = fake_claude("ok", text=RAW_A)
    monkeypatch.setattr(note_ai, "CANDIDATES", [exe])
    _ready(monkeypatch)
    mn.SELFTEST_FILE.write_text(json.dumps({"background": {"result": "ok", "at": "2026-01-01T08:00:00"}}))
    monkeypatch.setattr(mn, "OPEN", _stub_open_writing(tmp_path, background))
    assert mn.main(["--enable"]) == 0
    out = capsys.readouterr().out.splitlines()
    assert out[0] == "Terminal test: OK." and out[-1] == expected
    assert not mn.SETTINGS_FILE.exists()


def test_a_failed_enable_says_when_the_ai_note_is_still_on(tmp_path, fake_claude, monkeypatch, capsys):
    exe = fake_claude("ok", text=RAW_A)
    monkeypatch.setattr(note_ai, "CANDIDATES", [exe])
    _ready(monkeypatch)
    write_switch({"engine": "claude", "notify": True})
    monkeypatch.setattr(mn, "OPEN", _stub_open_writing(tmp_path, None))
    assert mn.main(["--enable"]) == 0
    out = capsys.readouterr().out.splitlines()
    assert out[-1] == mn.MSG_STALE + " " + mn.MSG_STILL_ON
    assert json.loads(mn.SETTINGS_FILE.read_text())["engine"] == "claude"     # left as it was, and said so


def test_the_switch_is_written_through_a_name_git_ignores(monkeypatch):
    seen = []
    real_replace = os.replace
    monkeypatch.setattr(mn.os, "replace", lambda a, b: (seen.append(Path(a).name), real_replace(a, b))[1])
    mn._write_switch({"engine": "plain", "notify": True})
    assert seen == [".morning-note-new.local.json"] and seen[0].endswith(".local.json")


def test_no_note_step_before_five_in_the_morning(tmp_path, fake_claude, notes, monkeypatch, capsys):
    path = make_db(tmp_path)
    exe = fake_claude("ok", text=RAW_A)
    monkeypatch.setattr(note_ai, "CANDIDATES", [exe])
    write_switch({"engine": "claude", "notify": True})

    class Night(datetime):
        @classmethod
        def now(cls, tz=None):
            return datetime(2026, 11, 15, 3, 10)
    monkeypatch.setattr(mn, "datetime", Night)
    assert mn.main(["--after-sync", "--db", str(path)]) == 0
    assert count_rows(path) == 0 and fake_claude.calls() == [] and notes == []
    assert capsys.readouterr().out.strip() == "note: not before 05:00"


def test_a_second_run_on_the_same_day_sends_no_second_notification(tmp_path, notes):
    path = make_db(tmp_path)
    write_switch({"engine": "plain", "notify": True})
    assert after_sync(path) == 0 and after_sync(path) == 0
    assert len(notes) == 1 and count_rows(path) == 1


def test_enable_reports_a_terminal_problem_and_keeps_going(tmp_path, monkeypatch, capsys):
    _ready(monkeypatch)
    monkeypatch.setattr(mn, "OPEN", _stub_open_writing(tmp_path, {"result": "ok"}))
    assert mn.main(["--enable"]) == 0
    out = capsys.readouterr().out.splitlines()
    assert out == ["Terminal test: problem: " + nf.REASON_TEXT["not_installed"], mn.MSG_ON]
    assert stat.S_IMODE(mn.SETTINGS_FILE.stat().st_mode) == 0o600


def test_enable_plain_and_disable(capsys):                                        # 44
    mn.CLEAN_SYNC_FILE.write_text("2026-11-15 08:01:00\n")
    assert mn.main(["--enable-plain"]) == 0
    assert json.loads(mn.SETTINGS_FILE.read_text()) == {"engine": "plain", "notify": True}
    assert stat.S_IMODE(mn.SETTINGS_FILE.stat().st_mode) == 0o600
    assert mn.main(["--disable"]) == 0
    assert not mn.SETTINGS_FILE.exists()
    assert mn.main(["--disable"]) == 0
    out = capsys.readouterr().out.splitlines()
    assert out == [mn.MSG_PLAIN_ON, mn.MSG_OFF, mn.MSG_ALREADY_OFF]


def test_switching_keeps_a_helpers_path_and_model(capsys):
    mn.CLEAN_SYNC_FILE.write_text("2026-11-15 08:01:00\n")
    write_switch({"engine": "claude", "notify": False, "model": "tier-x", "claude_path": "/opt/x/claude"})
    assert mn.main(["--enable-plain"]) == 0
    assert json.loads(mn.SETTINGS_FILE.read_text()) == {"engine": "plain", "notify": True, "model": "tier-x",
                                                        "claude_path": "/opt/x/claude"}


# ---------------------------------------------------------------- 45: self-tests

def test_self_test_terminal(fake_claude, monkeypatch):                            # 45
    exe = fake_claude("ok", text=RAW_A)
    monkeypatch.setattr(note_ai, "CANDIDATES", [exe])
    result = mn.self_test("terminal")
    assert (result["result"], result["wording_ok"], result["version"], result["auth_method"]) == \
        ("ok", True, "2.1.300", "oauth_token")
    assert prompt_calls(fake_claude)[0]["stdin"] == nf.payload_text(nf.SELFTEST_BUNDLE["facts"])
    assert not mn.DB.exists()                                     # ring.db is never opened
    stored = json.loads(mn.SELFTEST_FILE.read_text())
    assert stored == {"terminal": result}
    assert re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d", result["at"])
    assert set(result) == {"at", "result", "wording_ok", "version", "auth_method"}


def test_self_test_wording_failure_is_still_ok(fake_claude, monkeypatch):        # 45
    exe = fake_claude("ok", text="Your ring's sleep record last night was {night_length}. It was a good night.")
    monkeypatch.setattr(note_ai, "CANDIDATES", [exe])
    result = mn.self_test("terminal")
    assert result["result"] == "ok" and result["wording_ok"] is False


def test_self_test_background(fake_claude, monkeypatch, notes, capsys):          # 45
    exe = fake_claude("ok", text=RAW_A)
    monkeypatch.setattr(note_ai, "CANDIDATES", [exe])
    mn.SELFTEST_FILE.write_text(json.dumps({"terminal": {"result": "ok", "at": "2026-01-01T08:00:00"}}))
    assert mn.main(["--self-test-background"]) == 0
    stored = json.loads(mn.SELFTEST_FILE.read_text())
    assert stored["background"]["result"] == "ok" and stored["terminal"]["result"] == "ok"
    assert notes == [("Morning note check", "OK: Ring Sync can reach Claude. Only a made-up test was sent.")]
    assert capsys.readouterr().out.splitlines() == ["note-selftest: background ok"]
    assert not mn.DB.exists()


def test_self_test_background_sign_in_unreadable_after_the_call(fake_claude, monkeypatch, notes, capsys):
    """Terminal can sign in, Ring Sync cannot, and the tool only says so after the made-up phrases were sent."""
    exe = fake_claude("auth_unknown+not_logged_in")
    monkeypatch.setattr(note_ai, "CANDIDATES", [exe])
    mn.SELFTEST_FILE.write_text(json.dumps(
        {"terminal": {"result": "ok", "at": datetime.now().isoformat(timespec="seconds")}}))
    result = mn.self_test("background")
    assert result["result"] == "login_not_readable_sent"
    assert notes == [("Morning note check", "Problem: Ring Sync cannot read Claude's sign-in")]
    assert not re.search(r"(?i)nothing (was|is) sent", nf.REASON_TEXT["login_not_readable_sent"])


def test_self_test_background_problem(fake_claude, monkeypatch, notes, capsys):
    exe = fake_claude("auth_out")
    monkeypatch.setattr(note_ai, "CANDIDATES", [exe])
    mn.SELFTEST_FILE.write_text(json.dumps(
        {"terminal": {"result": "ok", "at": datetime.now().isoformat(timespec="seconds")}}))
    result = mn.self_test("background")
    assert result["result"] == "login_not_readable" and result["wording_ok"] is None
    assert notes == [("Morning note check", "Problem: Ring Sync cannot read Claude's sign-in")]
    assert capsys.readouterr().out.splitlines() == ["note-selftest: background login_not_readable"]
    assert prompt_calls(fake_claude) == []


def test_self_test_not_installed(notes):
    assert mn.self_test("terminal")["result"] == "not_installed"
    assert json.loads(mn.SELFTEST_FILE.read_text())["terminal"]["result"] == "not_installed"


# ---------------------------------------------------------------- 46: auto_sync.sh under zsh

STUB_PYTHON = """#!/bin/sh
case "$1" in
  mac/ring_pin.py) exec "$REAL_PYTHON" "$@" ;;
  mac/ring_sync.py) echo "made-up sync output"; exit "${STUB_SYNC_EXIT:-0}" ;;
  mac/build_dashboard.py) echo built >> "$STUB_DIR/builds.txt"; exit "${STUB_DASH_EXIT:-0}" ;;
  mac/morning_note.py) echo "$*" >> "$STUB_DIR/note-started.txt"; exec sleep "300.$STUB_MARK" ;;
esac
exit 0
"""
STUB_SQLITE = """#!/bin/sh
case "$2" in
  *sync_runs*) echo 0 ;;
  *) echo 80 ;;
esac
"""


def _good_pin() -> str:
    """A usable pin with a made-up address, built at run time."""
    address = ":".join(f"{0xA0 + i:02X}" for i in range(6))
    return json.dumps({"schema": 1, "address": address, "name_end": "ab12", "mac_peripheral_id": None}) + "\n"


def _zsh_project(tmp_path, switch=True, sync_exit=0, backup_exit=0, dashboard_exit=0, pin=None, pinned=True):
    proj = tmp_path / "proj"
    (proj / ".venv" / "bin").mkdir(parents=True)
    (proj / "scripts").mkdir(parents=True)
    (proj / "mac").mkdir(parents=True)
    stubs = tmp_path / "stub-bin"
    stubs.mkdir()
    text = (REPO / "scripts" / "auto_sync.sh").read_text(encoding="utf-8")
    assert text.count("{1..70}") == 1
    (proj / "scripts" / "auto_sync.sh").write_text(text.replace("{1..70}", "{1..2}"), encoding="utf-8")
    files = {proj / ".venv" / "bin" / "python": STUB_PYTHON, proj / "scripts" / "backup_db.sh": f"#!/bin/sh\nexit {backup_exit}\n",
             stubs / "sqlite3": STUB_SQLITE, stubs / "osascript": '#!/bin/sh\necho "$*" >> "$STUB_DIR/notified.txt"\n',
             proj / "mac" / "ring_pin.py": (REPO / "mac" / "ring_pin.py").read_text(encoding="utf-8"),
             stubs / "stat": "#!/bin/sh\necho 0\n"}
    for path, body in files.items():
        path.write_text(body, encoding="utf-8")
        path.chmod(0o755)
    if switch:
        (proj / "morning-note.local.json").write_text('{"engine": "plain", "notify": true}\n')
    if pinned:  # auto_sync.sh reads the pin with the real ring_pin.py before the sync
        (proj / "ring-pin.local.json").write_text(_good_pin() if pin is None else pin)
    env = {"PATH": f"{stubs}:/usr/bin:/bin", "HOME": str(tmp_path), "STUB_DIR": str(proj), "REAL_PYTHON": sys.executable,
           "STUB_SYNC_EXIT": str(sync_exit), "STUB_DASH_EXIT": str(dashboard_exit), "STUB_MARK": RUN_MARK,
           "LANG": "C"}
    return proj, env


def _run_zsh(proj, env, args=()):
    """Run auto_sync.sh under zsh. After zsh exits, wait (up to 5 s) for the rest of its process
    group, such as the timestamping logger, to finish writing the log; only then stop what is left."""
    t = time.monotonic()
    p = subprocess.Popen([shutil.which("zsh"), str(proj / "scripts" / "auto_sync.sh"), *args], env=env, cwd=str(proj),
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    try:
        code = p.wait(timeout=15)
        elapsed = time.monotonic() - t
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            try:
                os.killpg(p.pid, 0)
            except (ProcessLookupError, PermissionError):
                break
            time.sleep(0.05)
    finally:
        kill_quietly(p.pid, group=True)
    log = proj / "logs" / "auto-sync.log"
    return code, elapsed, (log.read_text() if log.exists() else "")


def _lines(path):
    return path.read_text().splitlines() if path.exists() else []


@pytest.mark.skipif(not shutil.which("zsh"), reason="zsh is not installed (it is on macOS)")
def test_auto_sync_runs_the_note_step_last_and_stops_it(tmp_path):              # 46
    proj, env = _zsh_project(tmp_path)
    code, elapsed, log = _run_zsh(proj, env)
    assert code == 0 and elapsed < 15
    assert "ok: battery 80%" in log
    assert "note: stopped after" in log
    assert _lines(proj / "note-started.txt") == ["mac/morning_note.py --after-sync"]
    assert _lines(proj / "builds.txt") == ["built", "built"]
    assert (proj / "logs" / "last-clean-autosync.txt").exists()
    out = subprocess.run(["ps", "-eo", "args="], capture_output=True, text=True).stdout
    assert f"sleep 300.{RUN_MARK}" not in out


@pytest.mark.skipif(not shutil.which("zsh"), reason="zsh is not installed (it is on macOS)")
def test_auto_sync_without_the_switch_never_starts_the_note(tmp_path):         # 46
    proj, env = _zsh_project(tmp_path, switch=False)
    code, elapsed, log = _run_zsh(proj, env)
    assert code == 0 and elapsed < 10
    assert not (proj / "note-started.txt").exists()
    assert _lines(proj / "builds.txt") == ["built"]
    assert "note:" not in log


@pytest.mark.skipif(not shutil.which("zsh"), reason="zsh is not installed (it is on macOS)")
def test_auto_sync_failed_sync_never_starts_the_note(tmp_path):                # 46
    proj, env = _zsh_project(tmp_path, sync_exit=1)
    code, elapsed, log = _run_zsh(proj, env)
    assert elapsed < 10
    assert not (proj / "note-started.txt").exists()
    assert not (proj / "builds.txt").exists()
    assert "sync failed (1 today)" in log
    assert not (proj / "logs" / "last-clean-autosync.txt").exists()


@pytest.mark.skipif(not shutil.which("zsh"), reason="zsh is not installed (it is on macOS)")
def test_auto_sync_failed_backup_is_not_a_clean_run(tmp_path):
    proj, env = _zsh_project(tmp_path, backup_exit=2)
    code, elapsed, log = _run_zsh(proj, env)
    assert code == 0 and elapsed < 10
    assert "ok: battery 80%" in log and "not a clean run, no morning note" in log
    assert not (proj / "note-started.txt").exists()
    assert not (proj / "logs" / "last-clean-autosync.txt").exists()
    assert not list((proj / "logs").glob(".fails-*"))


@pytest.mark.skipif(not shutil.which("zsh"), reason="zsh is not installed (it is on macOS)")
def test_auto_sync_failed_dashboard_is_not_a_clean_run(tmp_path):
    proj, env = _zsh_project(tmp_path, dashboard_exit=1)
    code, elapsed, log = _run_zsh(proj, env)
    assert code == 0 and elapsed < 10
    assert "ok: battery 80%" in log and "not a clean run, no morning note" in log
    assert not (proj / "note-started.txt").exists()
    assert not (proj / "logs" / "last-clean-autosync.txt").exists()


@pytest.mark.skipif(not shutil.which("zsh"), reason="zsh is not installed (it is on macOS)")
def test_auto_sync_without_a_pin_never_runs_the_sync(tmp_path):
    for args in ((), ("--force",)):
        base = tmp_path / f"run{len(args)}"
        base.mkdir()
        proj, env = _zsh_project(base, pinned=False)
        code, elapsed, log = _run_zsh(proj, env, args)
        assert code == 0 and elapsed < 10
        assert "no ring pinned on this Mac, so not syncing" in log
        assert ".venv/bin/python mac/read_connected.py --pin" in log
        assert "made-up sync output" not in log and "sync failed" not in log
        assert not (proj / "builds.txt").exists() and not (proj / "note-started.txt").exists()
        assert not list((proj / "logs").glob(".fails-*"))  # not counted as a failed morning
        assert not (proj / "notified.txt").exists()


@pytest.mark.skipif(not shutil.which("zsh"), reason="zsh is not installed (it is on macOS)")
def test_auto_sync_with_a_pin_that_cannot_be_used_never_runs_the_sync(tmp_path):
    for args in ((), ("--force",)):
        base = tmp_path / f"run{len(args)}"
        base.mkdir()
        proj, env = _zsh_project(base, pin='{"schema": 2}\n')
        code, elapsed, log = _run_zsh(proj, env, args)
        assert code == 0 and elapsed < 10
        said = [ln for ln in log.splitlines() if "not syncing" in ln]
        assert len(said) == 1 and said[0].endswith(
            f"| not syncing: {proj / 'ring-pin.local.json'}: this ring pin cannot be used (its schema is 2, not 1). "
            "This Mac connects to no ring until it is pinned again. To pin the ring again, run this in Terminal "
            "on this Mac: .venv/bin/python mac/read_connected.py --pin")
        assert "made-up sync output" not in log and "sync failed" not in log
        assert not (proj / "builds.txt").exists() and not (proj / "note-started.txt").exists()
        assert not list((proj / "logs").glob(".fails-*"))  # not counted as a failed morning
        assert not (proj / "notified.txt").exists()  # and no notification


@pytest.mark.skipif(not shutil.which("zsh"), reason="zsh is not installed (it is on macOS)")
def test_auto_sync_logs_an_unusable_pin_on_one_line(tmp_path):
    # zsh's echo would turn the \n that repr() writes into a real line break.
    proj, env = _zsh_project(tmp_path, pin='{"schema": "x\\ny\\u000bz"}\n')
    code, _elapsed, log = _run_zsh(proj, env, ())
    assert code == 0
    said = [ln for ln in log.splitlines() if "not syncing" in ln]
    assert len(said) == 1 and "(its schema is 'x\\ny\\x0bz', not 1)" in said[0]
    assert said[0].endswith(".venv/bin/python mac/read_connected.py --pin")
    assert "\x0b" not in log and not any(ln.startswith("y") for ln in log.splitlines())


@pytest.mark.skipif(not shutil.which("zsh"), reason="zsh is not installed (it is on macOS)")
def test_auto_sync_note_selftest_argument(tmp_path):                           # 46
    proj, env = _zsh_project(tmp_path, switch=False)
    code, elapsed, log = _run_zsh_with_args(proj, env, ["-psn_0_1", "--note-selftest"])
    assert code == 0
    assert _lines(proj / "note-started.txt") == ["mac/morning_note.py --self-test-background"]
    assert not (proj / "builds.txt").exists()                     # no sync, no build


def _run_zsh_with_args(proj, env, args):
    return _run_zsh(proj, env, args)


# ---------------------------------------------------------------- 47: SIGTERM from the watchdog

def test_sigterm_kills_the_tool_group_and_exits_0(tmp_path, fake_claude, monkeypatch):   # 47
    path = make_db(tmp_path)
    exe = fake_claude("hang_stubborn", db=path, day=DAY.isoformat())
    write_switch({"engine": "claude", "claude_path": str(exe)})
    runner = write_runner(tmp_path, "after-sync-runner",
                          ["--after-sync", "--db", str(path), "--today", DAY.isoformat()], call_limit=20)
    env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
    p = subprocess.Popen([str(runner)], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         start_new_session=True)
    pid_file = fake_claude.bin / "grandchild.pid"
    try:
        deadline = time.monotonic() + 15
        while not pid_file.exists() and p.poll() is None and time.monotonic() < deadline:
            time.sleep(0.05)
        assert pid_file.exists(), "the fake tool did not start"
        time.sleep(0.2)
        t = time.monotonic()
        p.send_signal(signal.SIGTERM)
        code = p.wait(timeout=5)
        assert code == 0 and time.monotonic() - t < 2
        grandchild = int(pid_file.read_text())
        tool = prompt_calls(fake_claude)[0]["pid"]
        deadline = time.monotonic() + 2
        while (alive(grandchild) or alive(tool)) and time.monotonic() < deadline:
            time.sleep(0.05)
        assert not alive(grandchild) and not alive(tool)
        row = row_for(path)
        assert row["reason"] == "started" and row["sent"] == PAYLOAD_A and row["source"] == "plain"
    finally:
        kill_quietly(p.pid, group=True)
        for c in fake_claude.calls():
            kill_quietly(c["pid"], group=True)
        if pid_file.exists():
            kill_quietly(int(pid_file.read_text()))
        p.communicate()


def test_sigterm_handler_kills_active_groups(monkeypatch):
    killed, exits = [], []

    class P:
        pid = 424242

    active = [P()]
    monkeypatch.setattr(note_ai, "ACTIVE", active)
    monkeypatch.setattr(os, "killpg", lambda pid, sig: killed.append((pid, sig)))
    monkeypatch.setattr(os, "_exit", lambda code: exits.append(code))
    mn._on_sigterm(signal.SIGTERM, None)
    active.clear()
    assert killed == [(424242, signal.SIGKILL)] and exits == [0]


def test_main_restores_the_sigterm_handler():
    before = signal.getsignal(signal.SIGTERM)
    assert mn.main(["--disable"]) == 0
    assert signal.getsignal(signal.SIGTERM) is before


def test_no_process_is_left_behind(tmp_path):
    """Runs last in this file: no child or grandchild of the tests above is still running."""
    base = str(tmp_path.parent)
    time.sleep(0.2)
    out = subprocess.run(["ps", "-eo", "stat=,args="], capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        state, _, args = line.strip().partition(" ")
        if state.startswith("Z"):
            continue
        if base in args or args.strip() in (f"sleep 601.{RUN_MARK}", f"sleep 300.{RUN_MARK}"):
            pytest.fail("a test child is still running: " + args[:80])
