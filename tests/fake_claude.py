#!/usr/bin/env python3
"""A fake `claude` executable for the morning-note tests. It never uses the network.

The tests copy this file to <tmp>/bin/claude and replace the first line with the
running Python. The child gets an allow-listed environment, so the behaviour comes
from fake_claude.json next to this file: {"mode", "text", "delay", "db", "day", "mark"}.

Every invocation appends one JSON line to calls.jsonl: argv, cwd, env, stdin, pid, the
content of the --system-prompt-file if one is given and, when "db" is set, whether the
day's morning_notes row existed and had `sent` set.
Signals received are appended to signals.jsonl as {"pid", "signal"}, because a process
that is killed with SIGKILL cannot rewrite its own line.
"""
import json
import os
import signal
import sqlite3
import subprocess
import sys
import time
from datetime import date
from pathlib import Path

BIN = Path(__file__).resolve().parent
AUTH_MODES = {"auth_ok", "auth_out", "auth_apikey", "auth_hang", "auth_unknown"}


def _config():
    try:
        return json.loads((BIN / "fake_claude.json").read_text())
    except (OSError, ValueError):
        return {}


def _environ():
    # Python may add LC_CTYPE to os.environ at start-up (locale coercion), so read the
    # environment exactly as it was handed over where the system shows it.
    try:
        raw = Path("/proc/self/environ").read_bytes()
    except OSError:
        return dict(os.environ)
    env = {}
    for item in raw.split(b"\0"):
        if b"=" in item:
            k, v = item.split(b"=", 1)
            env[k.decode("utf-8", "replace")] = v.decode("utf-8", "replace")
    return env


def _append(name, record):
    with open(BIN / name, "a", encoding="utf-8") as f:
        f.write(json.dumps(record) + "\n")


def _row_state(db, day):
    try:
        con = sqlite3.connect(db)
        try:
            got = con.execute("SELECT sent FROM morning_notes WHERE day=?", (day,)).fetchone()
        finally:
            con.close()
    except sqlite3.Error:
        return {"row": False, "sent_set": False}
    return {"row": got is not None, "sent_set": got is not None and got[0] is not None}


def _record_signal(signum):
    _append("signals.jsonl", {"pid": os.getpid(), "signal": signal.Signals(signum).name})


def _out(obj, code):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()
    sys.exit(code)


def _error(result, status=None, **extra):
    obj = {"type": "result", "subtype": "success", "is_error": True, "api_error_status": status,
           "result": result}
    obj.update(extra)
    _out(obj, 1)


def _sleep_forever():
    end = time.monotonic() + 600
    while time.monotonic() < end:
        time.sleep(0.05)
    sys.exit(0)


def auth(mode):
    if mode == "auth_out":
        _out({"loggedIn": False}, 1)
    if mode == "auth_apikey":
        _out({"loggedIn": True, "authMethod": "api_key", "apiKeySource": "ANTHROPIC_API_KEY"}, 0)
    if mode == "auth_hang":
        _sleep_forever()
    if mode == "auth_unknown":
        sys.stderr.write("error: unknown command 'auth'\n")
        sys.exit(1)
    _out({"loggedIn": True, "authMethod": "oauth_token"}, 0)


def call(mode, cfg):
    text = cfg.get("text")
    if mode == "slow_ok":
        time.sleep(float(cfg.get("delay") or 0))
        mode = "ok"
    if mode == "ok":
        _out({"type": "result", "subtype": "success", "is_error": False, "api_error_status": None,
              "result": text if text is not None else ""}, 0)
    if mode == "auth_401":
        _error("Failed to authenticate. API Error: 401 made-up test text", 401)
    if mode == "not_logged_in":
        _error("Not logged in \u00b7 Please run /login")
    if mode == "rate_429":
        _error("API Error: 429 made-up test text", 429)
    if mode == "busy_529":
        _error("API Error: 529 made-up test text", 529)
    if mode == "model_bad":
        _error("Model not found: x")
    if mode == "network":
        _error("API Error: Connection refused", None, terminal_reason="api_error")
    if mode == "unknown_option":
        sys.stderr.write("error: unknown option '--safe-mode'\n")
        sys.exit(1)
    if mode == "hang":
        def on_int(signum, frame):
            _record_signal(signum)
            os._exit(130)
        signal.signal(signal.SIGINT, on_int)
        signal.signal(signal.SIGTERM, lambda s, f: (_record_signal(s), os._exit(143)))
        _sleep_forever()
    if mode == "hang_stubborn":
        signal.signal(signal.SIGINT, lambda s, f: _record_signal(s))
        signal.signal(signal.SIGTERM, lambda s, f: _record_signal(s))
        child = subprocess.Popen(["sleep", "601." + str(_config().get("mark") or "25")])  # inherits stdout and the group
        (BIN / "grandchild.pid").write_text(str(child.pid))
        _sleep_forever()
    if mode == "garbage":
        sys.stdout.write("not json\n")
        sys.exit(0)
    if mode == "empty":
        _out({"type": "result", "subtype": "success", "is_error": False, "api_error_status": None,
              "result": ""}, 0)
    if mode == "error_exit0":
        _out({"type": "result", "subtype": "success", "is_error": True, "api_error_status": None,
              "result": "Not logged in \u00b7 Please run /login"}, 0)
    if mode == "error_as_success":
        _out({"type": "result", "subtype": "success", "is_error": False, "api_error_status": None,
              "result": "API Error: 500 Internal server error"}, 0)
    if mode == "huge":
        _out({"type": "result", "subtype": "success", "is_error": False, "api_error_status": None,
              "result": "a" * 300_000}, 0)
    sys.stderr.write("fake claude: unknown mode\n")
    sys.exit(2)


def main():
    cfg = _config()
    argv = sys.argv[1:]
    stdin = "" if "--version" in argv else sys.stdin.read()
    record = {"pid": os.getpid(), "argv": argv, "cwd": os.getcwd(), "env": _environ(), "stdin": stdin}
    if "--system-prompt-file" in argv[:-1]:
        try:
            record["system_prompt"] = Path(argv[argv.index("--system-prompt-file") + 1]).read_text(encoding="utf-8")
        except OSError:
            record["system_prompt"] = None
    if cfg.get("db"):
        record.update(_row_state(cfg["db"], cfg.get("day") or date.today().isoformat()))
    _append("calls.jsonl", record)

    parts = str(cfg.get("mode") or "ok").split("+")
    auth_mode = next((p for p in parts if p in AUTH_MODES), "auth_ok")
    call_mode = next((p for p in parts if p not in AUTH_MODES), "ok")
    if "--version" in argv:
        sys.stdout.write("2.1.300\n")
        sys.exit(0)
    if argv[:2] == ["auth", "status"]:
        auth(auth_mode)
    call(call_mode, cfg)


if __name__ == "__main__":
    main()
