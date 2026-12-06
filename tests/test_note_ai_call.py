"""Morning note: the call to the Claude command-line tool, tests 24 to 33 of spec 9.2.

Every call here goes to tests/fake_claude.py (the fake_claude fixture). The real
program is never found: CANDIDATES is empty (conftest.py) and PATH is never searched.
All data here is made up."""
import ast
import importlib.util
import os
import pwd
import re
import shutil
import signal
import stat
import subprocess
import sys
import time
from pathlib import Path

import pytest

import note_ai
import note_facts as nf
from conftest import RUN_MARK

FACTS_A = {"data_stage": "learning", "last_night": "recorded", "short_night": False,
           "night_length_vs_usual": None, "bedtime_vs_usual": None,
           "steps_yesterday": "recorded", "steps_yesterday_vs_usual": None,
           "body_signals": False, "suggestion": "none"}
VALUES_A = {"bedtime": "23:52", "wake_time": "06:47", "night_length": "6h 55m", "steps_yesterday": "6,912 steps"}
BUNDLE_A = {"day": "2026-11-15", "facts": FACTS_A, "values": VALUES_A, "local": {}}
PAYLOAD_A = nf.payload_text(FACTS_A)
RAW_A = ("Your ring's sleep record last night was {night_length}, from {bedtime} to {wake_time}. "
         "Yesterday your ring counted {steps_yesterday}.")
FINAL_A = "Your ring's sleep record last night was 6h 55m, from 23:52 to 06:47. Yesterday your ring counted 6,912 steps."
PROMPT = (Path(note_ai.__file__).parent / "note_prompt.txt").read_text(encoding="utf-8")
FAST_LADDER = ((signal.SIGINT, 0.5), (signal.SIGTERM, 0.5), (signal.SIGKILL, 0.5))
ENV_KEYS = {"HOME", "USER", "LOGNAME", "PATH", "SHELL", "LANG", "TMPDIR", "CLAUDE_CODE_MAX_RETRIES",
            "API_TIMEOUT_MS", "DISABLE_AUTOUPDATER", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"}
MACOS_ADDS = {"__CF_USER_TEXT_ENCODING"} if sys.platform == "darwin" else set()


@pytest.fixture(autouse=True)
def _fast(monkeypatch):
    """Small time limits (spec 9.1), so the whole file runs in seconds."""
    monkeypatch.setattr(note_ai, "AUTH_LIMIT_S", 2)
    monkeypatch.setattr(note_ai, "CALL_LIMIT_S", 2)
    monkeypatch.setattr(note_ai, "CALL_MIN_S", 1)
    monkeypatch.setattr(note_ai, "LADDER", FAST_LADDER)
    monkeypatch.setattr(note_ai, "AUTH_LADDER", FAST_LADDER)
    yield
    assert note_ai.ACTIVE == []


def run_ask(exe, terminal_ok_recent=False, clock=None, started=None, **settings):
    sends = []
    if exe is not None:
        settings.setdefault("claude_path", str(exe))
    kw = {} if clock is None else {"clock": clock}
    result = note_ai.ask(BUNDLE_A, PAYLOAD_A, settings, time.monotonic() if started is None else started,
                         terminal_ok_recent, lambda: sends.append(True), **kw)
    return result, sends


def prompt_calls(fake):
    return [c for c in fake.calls() if c["argv"][:1] == ["-p"]]


def auth_calls(fake):
    return [c for c in fake.calls() if c["argv"] == ["auth", "status"]]


def expected_argv(model=None):
    argv = ["-p", "--safe-mode", "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}',
            "--no-session-persistence", "--output-format", "json"]
    if model:
        argv += ["--model", model]
    return argv + ["--system-prompt-file", str(note_ai.WORKDIR / "system-prompt.txt"), "--tools", ""]


def is_fallback_folder(cwd: str) -> bool:
    """A mkdtemp folder in /tmp (on macOS /tmp is a link to /private/tmp)."""
    p = Path(cwd)
    return p.name.startswith("colmi-ring-note-") and p.parent.resolve() == Path("/tmp").resolve()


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


# ---------------------------------------------------------------- 24 to 27: argv, stdin, environment, folder

def test_exact_argv_and_prompt_file(fake_claude):                       # 24
    exe = fake_claude("ok", text=RAW_A)
    result, sends = run_ask(exe)
    assert result.reason == "ok" and result.text == FINAL_A and result.sent and sends == [True]
    assert result.auth_method == "oauth_token"
    (call,) = prompt_calls(fake_claude)
    assert note_ai.DEFAULT_MODEL is None
    assert call["argv"] == expected_argv()
    assert "--model" not in call["argv"]
    assert call["system_prompt"] == PROMPT
    assert Path(call["argv"][call["argv"].index("--system-prompt-file") + 1]).parent == note_ai.WORKDIR


def test_model_comes_from_the_setting(fake_claude):                     # 24
    exe = fake_claude("ok", text=RAW_A)
    result, _ = run_ask(exe, model="tier-x")
    assert result.reason == "ok"
    assert prompt_calls(fake_claude)[0]["argv"] == expected_argv("tier-x")


@pytest.mark.parametrize("bad", ["-x", "--tools", "", "tier x", 7, None, "a" * 65, "tier-x;rm"])
def test_invalid_model_setting_is_never_passed(fake_claude, bad):
    exe = fake_claude("ok", text=RAW_A)
    result, _ = run_ask(exe, model=bad)
    assert result.reason == "ok"
    assert prompt_calls(fake_claude)[0]["argv"] == expected_argv()


def test_command_shape():
    cmd = note_ai.command(Path("/x/claude"), None, Path("/w/system-prompt.txt"))
    assert cmd[:2] == ["/x/claude", "-p"] and cmd[-2:] == ["--tools", ""]
    assert note_ai.command(Path("/x/claude"), "tier-x", Path("/w/p"))[9:11] == ["--model", "tier-x"]


def test_stdin_is_the_payload(fake_claude):                              # 25
    exe = fake_claude("ok", text=RAW_A)
    run_ask(exe)
    (call,) = prompt_calls(fake_claude)
    assert call["stdin"] == PAYLOAD_A
    assert PAYLOAD_A not in " ".join(call["argv"])
    assert auth_calls(fake_claude)[0]["stdin"] == ""


def test_environment_allow_list(fake_claude, monkeypatch):               # 26
    for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_AUTH_TOKEN", "FOO"):
        monkeypatch.setenv(k, "made-up-test-value")
    exe = fake_claude("ok", text=RAW_A)
    result, _ = run_ask(exe)
    assert result.reason == "ok"
    pw = pwd.getpwuid(os.getuid())
    calls = fake_claude.calls()
    assert len(calls) == 2
    assert set(note_ai.child_env(exe)) == ENV_KEYS          # exactly what this project hands over
    for call in calls:
        env = call["env"]
        # macOS adds __CF_USER_TEXT_ENCODING inside every new process at startup; it is not passed in.
        assert set(env) - MACOS_ADDS == ENV_KEYS
        assert env["HOME"] == pw.pw_dir and env["USER"] == pw.pw_name == env["LOGNAME"]
        assert env["PATH"].startswith("/usr/bin") and env["PATH"].endswith(":" + str(exe.parent))
        assert env["CLAUDE_CODE_MAX_RETRIES"] == "1" and env["DISABLE_AUTOUPDATER"] == "1"
        assert "made-up-test-value" not in repr(env)


def test_child_env_tmpdir(monkeypatch):
    monkeypatch.delenv("TMPDIR", raising=False)
    assert note_ai.child_env(Path("/a/b/claude"))["TMPDIR"] == "/tmp"
    monkeypatch.setenv("TMPDIR", "/var/made-up/")
    assert note_ai.child_env(Path("/a/b/claude"))["TMPDIR"] == "/var/made-up/"


def test_working_folder(fake_claude):                                    # 27
    exe = fake_claude("ok", text=RAW_A)
    run_ask(exe)
    for call in fake_claude.calls():
        assert call["cwd"] == str(note_ai.WORKDIR)
        assert str(note_ai.HERE) not in call["cwd"] and not any(str(note_ai.HERE) in a for a in call["argv"])
    assert stat.S_IMODE(os.stat(note_ai.WORKDIR).st_mode) == 0o700
    assert not (note_ai.WORKDIR / "system-prompt.txt").exists()
    assert list(note_ai.WORKDIR.iterdir()) == []


def test_default_working_folder_has_no_user_name():                     # 27
    spec = importlib.util.spec_from_file_location("note_ai_fresh_copy", note_ai.__file__)
    fresh = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(fresh)
    assert fresh.WORKDIR == Path("/tmp/colmi-ring-note")
    assert pwd.getpwuid(os.getuid()).pw_name not in str(fresh.WORKDIR).replace("colmi-ring-note", "")


def test_working_folder_is_emptied_and_made_private(fake_claude):
    note_ai.WORKDIR.mkdir(mode=0o755)
    os.chmod(note_ai.WORKDIR, 0o755)
    (note_ai.WORKDIR / "left-over.txt").write_text("old")
    (note_ai.WORKDIR / "system-prompt.txt").write_text("old prompt")
    (note_ai.WORKDIR / "sub").mkdir()
    exe = fake_claude("ok", text=RAW_A)
    result, _ = run_ask(exe)
    assert result.reason == "ok"
    assert prompt_calls(fake_claude)[0]["system_prompt"] == PROMPT
    assert stat.S_IMODE(os.stat(note_ai.WORKDIR).st_mode) == 0o700
    assert list(note_ai.WORKDIR.iterdir()) == []


def test_prompt_file_is_removed_after_a_timeout(fake_claude):            # 27
    exe = fake_claude("hang")
    result, _ = run_ask(exe)
    assert result.reason == "timeout" and result.sent
    assert prompt_calls(fake_claude)[0]["system_prompt"] == PROMPT
    assert not (note_ai.WORKDIR / "system-prompt.txt").exists()


def test_symlinked_working_folder_is_not_used(fake_claude, tmp_path):   # 27
    target = tmp_path / "elsewhere"
    target.mkdir()
    (target / "keep.txt").write_text("keep")
    note_ai.WORKDIR.symlink_to(target)
    exe = fake_claude("ok", text=RAW_A)
    result, _ = run_ask(exe)
    assert result.reason == "ok"
    cwds = {c["cwd"] for c in fake_claude.calls()}
    assert len(cwds) == 1
    (cwd,) = cwds
    assert is_fallback_folder(cwd) and cwd != str(note_ai.WORKDIR)
    assert not Path(cwd).exists()
    assert (target / "keep.txt").read_text() == "keep" and sorted(p.name for p in target.iterdir()) == ["keep.txt"]


def test_working_folder_that_is_a_file_is_not_used(fake_claude):
    note_ai.WORKDIR.write_text("not a folder")
    exe = fake_claude("ok", text=RAW_A)
    result, _ = run_ask(exe)
    assert result.reason == "ok"
    (cwd,) = {c["cwd"] for c in fake_claude.calls()}
    assert is_fallback_folder(cwd) and not Path(cwd).exists()
    assert note_ai.WORKDIR.read_text() == "not a folder"


# ---------------------------------------------------------------- 28, 29: classification and preflight

@pytest.mark.parametrize("mode, code, sent", [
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
])
def test_classification(fake_claude, capsys, mode, code, sent):        # 28
    exe = fake_claude(mode)
    result, sends = run_ask(exe)
    assert (result.reason, result.sent, result.text) == (code, sent, None)
    assert sends == [True]                       # the row is marked right before the child starts
    assert len(prompt_calls(fake_claude)) == 1
    out = capsys.readouterr()
    assert out.out == "" and out.err == ""        # nothing from the tool is ever printed


def test_declined_and_slow_ok(fake_claude):                              # 28
    exe = fake_claude("ok", text="SKIP")
    assert run_ask(exe)[0].reason == "declined"
    exe = fake_claude("slow_ok", text=RAW_A, delay=0.3)
    result, _ = run_ask(exe)
    assert (result.reason, result.text) == ("ok", FINAL_A)


def test_logged_out_reply_after_a_good_terminal_test(fake_claude):
    """The real call was made, so the phrases were sent: never the code whose text says nothing was sent."""
    exe = fake_claude("not_logged_in")
    result = run_ask(exe, terminal_ok_recent=True)[0]
    assert result.reason == "login_not_readable_sent" and result.sent is True
    assert not re.search(r"(?i)nothing (was|is) sent", nf.REASON_TEXT[result.reason])


@pytest.mark.parametrize("stdout, code", [
    ('{"is_error":true,"api_error_status":403,"result":"x"}', "login_expired"),
    ('{"is_error":true,"result":"You have hit your limit, it resets later"}', "usage_limit"),
    ('{"is_error":true,"api_error_status":502,"result":"x"}', "service_busy"),
    ('{"is_error":true,"result":"Overloaded"}', "service_busy"),
    ('{"is_error":true,"result":"The model is not available"}', "model_unavailable"),
    ('{"is_error":true,"api_error_status":400,"result":"getaddrinfo ENOTFOUND"}', "no_network"),
    ('{"is_error":true,"api_error_status":400,"result":"something else"}', "error_reply"),
    ('noise\n{"is_error":true,"api_error_status":401}\n', "login_expired"),
    ("[1, 2]", "odd_reply"),
    ("", "odd_reply"),
])
def test_classify_without_a_child(stdout, code):                         # 28
    res = note_ai.RunResult(returncode=1, stdout=stdout, stderr="", timed_out=False, signals=[], seconds=0.1)
    assert note_ai.classify(res) == code
    assert stdout[:20] not in repr(res) or stdout == ""


@pytest.mark.parametrize("stdout, code", [
    ('{"type":"result","subtype":"success","is_error":false,"api_error_status":null,"result":"Hi"}', None),
    ('{"subtype":"success","is_error":false,"result":"Hi"}', None),
    ('{"type":"other","subtype":"success","is_error":false,"result":"Hi"}', "error_reply"),
    ('{"type":"result","subtype":"error_max_turns","is_error":false,"result":"Hi"}', "error_reply"),
    ('{"type":"result","subtype":"success","is_error":0,"result":"Hi"}', "error_reply"),
    ('{"type":"result","subtype":"success","is_error":false,"api_error_status":500,"result":"Hi"}', "error_reply"),
    ('{"type":"result","subtype":"success","is_error":false,"result":"   "}', "empty_reply"),
    ('{"type":"result","subtype":"success","is_error":false,"result":["Hi"]}', "empty_reply"),
    ('{"type":"result","subtype":"success","is_error":false}', "empty_reply"),
    ("not json", "odd_reply"),
])
def test_parse_reply(stdout, code):                                      # check 2
    res = note_ai.RunResult(returncode=0, stdout=stdout, stderr="", timed_out=False, signals=[], seconds=0.1)
    if code is None:
        assert note_ai.parse_reply(res) == "Hi"
    else:
        with pytest.raises(note_ai.AIFailure) as e:
            note_ai.parse_reply(res)
        assert e.value.reason == code and e.value.__context__ is None


def test_preflight_logged_out(fake_claude):                              # 29
    exe = fake_claude("auth_out+ok", text=RAW_A)
    result, sends = run_ask(exe)
    assert (result.reason, result.sent, sends) == ("logged_out", False, [])
    assert prompt_calls(fake_claude) == [] and len(auth_calls(fake_claude)) == 1
    result, _ = run_ask(exe, terminal_ok_recent=True)
    assert result.reason == "login_not_readable"
    assert prompt_calls(fake_claude) == []


def test_preflight_api_key(fake_claude):                                 # 29
    exe = fake_claude("auth_apikey+ok", text=RAW_A)
    result, sends = run_ask(exe)
    assert (result.reason, result.sent, sends) == ("api_key_in_use", False, [])
    assert prompt_calls(fake_claude) == []


def test_preflight_hang(fake_claude):                                    # 29
    exe = fake_claude("auth_hang+ok", text=RAW_A)
    t0 = time.monotonic()
    result, sends = run_ask(exe)
    elapsed = time.monotonic() - t0
    assert (result.reason, result.sent, sends) == ("login_not_readable", False, [])
    assert elapsed < note_ai.AUTH_LIMIT_S + 1.5 + 1.5
    assert prompt_calls(fake_claude) == []


def test_preflight_unknown_goes_ahead(fake_claude):                      # 29
    exe = fake_claude("auth_unknown+ok", text=RAW_A)
    result, _ = run_ask(exe)
    assert (result.reason, result.text, result.auth_method) == ("ok", FINAL_A, None)
    assert len(prompt_calls(fake_claude)) == 1


@pytest.mark.parametrize("stdout, expected", [
    ('{"loggedIn":true,"authMethod":"claude.ai"}', (None, "claude.ai")),
    ('{"loggedIn":true,"authMethod":"a b c/d"}', (None, None)),
    ('{"loggedIn":true,"authMethod":"API-key"}', ("api_key_in_use", "API-key")),
    ('{"loggedIn":true,"apiKeySource":"/login managed key"}', ("api_key_in_use", None)),
    ('{"loggedIn":false,"authMethod":"none"}', ("logged_out", "none")),
    ('{"loggedIn":true}', (None, None)),
    ("[]", (None, None)),
])
def test_auth_check_reads_only_what_it_needs(stdout, expected, monkeypatch):
    res = note_ai.RunResult(returncode=0, stdout=stdout, stderr="", timed_out=False, signals=[], seconds=0.1)
    monkeypatch.setattr(note_ai, "run_limited", lambda *a, **k: res)
    assert note_ai.auth_check(Path("/x/claude"), {}, Path("/w"), 1) == expected


# ---------------------------------------------------------------- 30: the timeout ladder

def _run(exe, tmp_path, limit=1.0):
    t0 = time.monotonic()
    res = note_ai.run_limited([str(exe), "-p"], PAYLOAD_A, note_ai.child_env(exe), tmp_path, limit,
                              ladder=FAST_LADDER)
    return res, time.monotonic() - t0


def test_ladder_sigint_is_enough(fake_claude, tmp_path):                 # 30
    exe = fake_claude("hang")
    res, elapsed = _run(exe, tmp_path)
    assert res.timed_out and res.signals == ["SIGINT"] and res.returncode == 130
    assert elapsed < 1.9
    assert fake_claude.calls()[0]["signals"] == ["SIGINT"]
    assert note_ai.ACTIVE == []


def test_ladder_reaches_sigkill_and_the_whole_group(fake_claude, tmp_path):   # 30
    exe = fake_claude("hang_stubborn")
    res, elapsed = _run(exe, tmp_path)
    try:
        assert res.timed_out and res.signals == ["SIGINT", "SIGTERM", "SIGKILL"]
        assert res.returncode == -signal.SIGKILL
        assert elapsed < 3.5
        assert fake_claude.calls()[0]["signals"] == ["SIGINT", "SIGTERM"]
        pid = int((fake_claude.bin / "grandchild.pid").read_text())
        deadline = time.monotonic() + 2
        while alive(pid) and time.monotonic() < deadline:
            time.sleep(0.05)
        assert not alive(pid)
    finally:
        pid_file = fake_claude.bin / "grandchild.pid"
        if pid_file.exists():
            try:
                os.kill(int(pid_file.read_text()), signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass


_STUBBORN_MEMBER = (
    "import os, signal, subprocess, sys, time\n"
    "member = ('import os, signal, sys, time\\n'\n"
    "          'signal.signal(signal.SIGINT, signal.SIG_IGN)\\n'\n"
    "          'signal.signal(signal.SIGTERM, signal.SIG_IGN)\\n'\n"
    "          'open(sys.argv[1], \"w\").write(str(os.getpid()))\\n'\n"   # only once both are ignored
    "          'time.sleep(60)\\n')\n"
    "m = subprocess.Popen([sys.executable, '-c', member, sys.argv[1]], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)\n"
    "while not os.path.exists(sys.argv[1]) or not open(sys.argv[1]).read():\n"
    "    time.sleep(0.01)\n"
    "if sys.argv[2] == 'flood':\n"
    "    while True:\n"
    "        sys.stdout.write('a' * 65536); sys.stdout.flush()\n"
    "time.sleep(60)\n")


@pytest.mark.parametrize("how", ["hang", "flood"])
def test_ladder_goes_on_while_a_member_of_the_group_ignores_it(tmp_path, how):
    """The tool stops at SIGINT, but something it started ignores SIGINT and SIGTERM: the ladder
    goes on to SIGKILL for the group, after a timeout and after too much output."""
    pid_file = tmp_path / "member.pid"
    try:
        res = note_ai.run_limited([sys.executable, "-c", _STUBBORN_MEMBER, str(pid_file), how], "",
                                  {"PATH": "/usr/bin:/bin"}, tmp_path, 1.0, ladder=FAST_LADDER)
        assert res.signals == ["SIGINT", "SIGTERM", "SIGKILL"]
        assert res.timed_out is (how == "hang")
        pid = int(pid_file.read_text())
        deadline = time.monotonic() + 2
        while alive(pid) and time.monotonic() < deadline:
            time.sleep(0.05)
        assert not alive(pid)
    finally:
        if pid_file.exists():
            try:
                os.kill(int(pid_file.read_text()), signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass


def test_a_tool_that_closed_its_output_gets_the_full_grace_after_sigint(tmp_path):
    """After a timeout, the tool may close stdout and stderr and then take a moment to stop on
    SIGINT. It gets the whole grace, so SIGTERM is never needed."""
    code = ("import os, signal, sys, time\n"
            "signal.signal(signal.SIGINT, lambda s, f: (time.sleep(0.3), os._exit(130)))\n"
            "os.close(1); os.close(2)\n"
            "time.sleep(60)\n")
    # the limit leaves a slow machine ample time to set the handler; the grace is what is tested
    res = note_ai.run_limited([sys.executable, "-c", code], "", {"PATH": "/usr/bin:/bin"}, tmp_path, 2.0,
                              ladder=FAST_LADDER)
    assert res.timed_out and res.signals == ["SIGINT"] and res.returncode == 130


def test_ladder_stops_reading_when_an_escaped_process_holds_the_pipes(tmp_path):   # 5.2
    pid_file = tmp_path / "escaped.pid"
    code = ("import subprocess, sys, time\n"
            f"p = subprocess.Popen(['sleep', '30.{RUN_MARK}'], start_new_session=True)\n"
            f"open({str(pid_file)!r}, 'w').write(str(p.pid))\n"
            "time.sleep(30)\n")
    t0 = time.monotonic()
    try:
        res = note_ai.run_limited([sys.executable, "-c", code], "", {"PATH": "/usr/bin:/bin"}, tmp_path, 0.5,
                                  ladder=FAST_LADDER)
        assert time.monotonic() - t0 < 3.5
        assert res.timed_out and res.signals[0] == "SIGINT" and res.returncode is not None
        assert note_ai.ACTIVE == []
    finally:
        if pid_file.exists():
            try:
                os.kill(int(pid_file.read_text()), signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass


def test_too_much_output_stops_the_tool(fake_claude, tmp_path):
    exe = fake_claude("huge")
    res, _ = _run(exe, tmp_path, limit=5)
    assert res.stdout == "" and not res.timed_out and res.signals[:1] == ["SIGINT"]
    assert note_ai.classify(res) == "odd_reply"
    assert "aaaa" not in repr(res)


def test_a_tool_that_prints_without_end_is_stopped_at_once(tmp_path):
    code = "import sys\nwhile True:\n    sys.stdout.write('x' * 65536)\n"
    t0 = time.monotonic()
    res = note_ai.run_limited([sys.executable, "-c", code], "", {"PATH": "/usr/bin:/bin"}, tmp_path, 5.0,
                              ladder=FAST_LADDER)
    assert time.monotonic() - t0 < 2.0
    assert res.stdout == "" and not res.timed_out and res.returncode is not None
    assert note_ai.ACTIVE == []


def test_stderr_is_read_up_to_its_own_limit(tmp_path):
    code = "import sys\nsys.stderr.write('e' * 10000)\nprint('{}')\n"
    res = note_ai.run_limited([sys.executable, "-c", code], "", {"PATH": "/usr/bin:/bin"}, tmp_path, 5.0,
                              ladder=FAST_LADDER)
    assert res.returncode == 0 and res.stdout.strip() == "{}" and len(res.stderr) == note_ai.MAX_STDERR


# ---------------------------------------------------------------- 31 to 33

def test_no_time_left(fake_claude, monkeypatch):                         # 31
    monkeypatch.setattr(note_ai, "CALL_LIMIT_S", 35)
    monkeypatch.setattr(note_ai, "CALL_MIN_S", 15)
    exe = fake_claude("ok", text=RAW_A)
    result, sends = run_ask(exe, started=0.0, clock=lambda: 40.0)
    assert (result.reason, result.sent, sends) == ("no_time_left", False, [])
    assert prompt_calls(fake_claude) == []
    result, sends = run_ask(exe, started=0.0, clock=lambda: 27.0)        # exactly 15 s left: the call goes ahead
    assert (result.reason, sends) == ("ok", [True])


def test_source_has_no_run_with_timeout_and_no_shell():                  # 32
    source = Path(note_ai.__file__).read_text(encoding="utf-8")
    assert "shell=True" not in source
    assert not re.search(r"subprocess\.run\([^)]*timeout\s*=", source, re.S)
    for node in ast.walk(ast.parse(source)):
        if isinstance(node, ast.Call):
            names = {k.arg for k in node.keywords}
            func = ast.unparse(node.func)
            assert func not in ("subprocess.run", "subprocess.call", "subprocess.check_output", "os.system")
            if func == "subprocess.Popen":
                assert {"start_new_session", "preexec_fn", "env", "cwd"} <= names
                assert "shell" not in names
    assert "print(" not in source and "import logging" not in source


def test_not_installed(fake_claude, tmp_path):                           # 33
    result, sends = run_ask(None)
    assert (result.reason, result.sent, sends) == ("not_installed", False, [])
    plain = tmp_path / "not-executable"
    plain.write_text("#!/bin/sh\n")
    plain.chmod(0o644)
    folder = tmp_path / "a-folder"
    folder.mkdir()
    exe = fake_claude("ok", text=RAW_A)
    assert note_ai.find_claude(candidates=[tmp_path / "missing", plain, folder, exe]) == exe
    assert note_ai.find_claude(candidates=[plain, folder]) is None
    assert note_ai.find_claude(str(plain), candidates=[exe]) == exe
    assert note_ai.find_claude(str(exe), candidates=[]) == exe
    result, _ = run_ask(None, claude_path=str(plain))
    assert result.reason == "not_installed"
    assert fake_claude.calls() == []


def test_path_is_never_searched(fake_claude, monkeypatch):               # 33
    exe = fake_claude("ok", text=RAW_A)
    monkeypatch.setenv("PATH", str(exe.parent) + os.pathsep + os.environ.get("PATH", ""))
    assert shutil.which("claude") == str(exe)
    assert note_ai.find_claude() is None
    result, sends = run_ask(None)
    assert (result.reason, sends) == ("not_installed", [])
    assert fake_claude.calls() == []


def test_ask_never_raises(monkeypatch, fake_claude):
    exe = fake_claude("ok", text=RAW_A)

    def boom():
        raise RuntimeError("made-up failure")

    result = note_ai.ask(BUNDLE_A, PAYLOAD_A, {"claude_path": str(exe)}, time.monotonic(), False, boom)
    assert (result.reason, result.sent, result.text) == ("internal_error", False, None)
    assert prompt_calls(fake_claude) == []
    before = len(fake_claude.calls())
    result = note_ai.ask(BUNDLE_A, PAYLOAD_A + "free text 7\n", {"claude_path": str(exe)}, time.monotonic(),
                         False, lambda: None)
    assert result.reason == "internal_error" and len(fake_claude.calls()) == before
    result = note_ai.ask(BUNDLE_A, PAYLOAD_A, "not a dict", time.monotonic(), False, lambda: None)
    assert result.reason == "not_installed"


def test_no_process_is_left_behind(tmp_path):
    """Runs after the tests above in this file: none of their children or grandchildren is still running."""
    base = str(tmp_path.parent)
    time.sleep(0.2)
    out = subprocess.run(["ps", "-eo", "stat=,args="], capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        state, _, args = line.strip().partition(" ")
        if state.startswith("Z"):
            continue
        if base in args or args.strip() in (f"sleep 601.{RUN_MARK}", f"sleep 30.{RUN_MARK}"):
            pytest.fail("a test child is still running: " + args[:80])
