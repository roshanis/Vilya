"""The morning note step, run by auto_sync.sh, and the owner's switch commands.

  .venv/bin/python mac/morning_note.py --enable        switch on the AI wording (after the checks below)
  .venv/bin/python mac/morning_note.py --enable-plain  a morning notification with the plain note, nothing sent
  .venv/bin/python mac/morning_note.py --disable       switch off (rows already in ring.db stay)

auto_sync.sh calls `--after-sync` once after the sync, the dashboard and the backup all
worked, only when the switch file morning-note.local.json exists, and never before 05:00
(main() checks that). It calls `--self-test-background` for the test from
inside Ring Sync. The plain note is stored in ring.db before anything else happens.
Only reason codes are logged, never a reply or any tool output. main() always returns
0, so this step can never change how auto_sync.sh ends. See docs/PRIVACY.md.
"""
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
from datetime import date, datetime, timedelta
from pathlib import Path
from typing import Callable

import note_ai
import note_facts
import store

HERE = Path(__file__).resolve().parent.parent
DB = HERE / "ring.db"
SETTINGS_FILE = HERE / "morning-note.local.json"
SELFTEST_FILE = HERE / "logs" / "note-selftest.json"
CLEAN_SYNC_FILE = HERE / "logs" / "last-clean-autosync.txt"
APP = HERE / "RingSync.app"
OSASCRIPT = Path("/usr/bin/osascript")
OPEN = Path("/usr/bin/open")
NOTIFY_LIMIT_S = 10
VERSION_LIMIT_S = 5
OPEN_LIMIT_S = 120
TERMINAL_OK_DAYS = 30
NOTIFY_MAX = 110
SETTINGS_MAX_BYTES = 10_000

ENGINES = ("claude", "plain")
_MODEL_SETTING_RE = re.compile(r"[a-z][a-z0-9-]{1,30}")
# Reasons that mean the tool answered without error but the wording failed checks 3 to 16.
_WORDING_CODES = frozenset({"declined"} | {c for c in note_facts.REASON_TEXT if c.startswith("check_")})

TITLE_AI = "Morning note · Claude"
TITLE_PLAIN = "Morning note · plain rules"
TITLE_CHECK = "Morning note check"

MSG_NOT_YET = ("Not yet: wait until the automatic morning sync has worked once with the updated project, "
               "then run this again.")
MSG_NO_APP = ("Ring Sync is not installed here, so the morning note cannot be tested from it. "
              "You can still use plain notes: morning_note.py --enable-plain")
MSG_ON = "Morning note is on. Claude will word it from the next morning sync. Wellness note, not medical advice."
MSG_PLAIN_ON = "Plain morning notes are on: one notification each morning, and nothing is sent anywhere."
DAY_STARTS_HOUR = 5   # the same boundary as the "already synced today" check in auto_sync.sh
MSG_STILL_ON = "The AI note is still on from before. To switch it off: morning_note.py --disable"
MSG_STALE = "The test inside Ring Sync did not finish. Run this again outside 07:55 to 10:35."
MSG_PLAIN_HINT = "Plain notes still work: morning_note.py --enable-plain"
MSG_SIGNIN_TEST_SENT = ("Claude is signed in, but Ring Sync could not read the sign-in in the background. "
                        "Only the made-up test phrases were sent.")
MSG_OFF = "Morning note is off. Nothing is sent. Notes already in ring.db stay there."
MSG_ALREADY_OFF = "Morning note was already off. Nothing is sent."
USAGE = "Use one of: --enable, --enable-plain, --disable."


# ---------------------------------------------------------------- the switch

def settings_problem(path: Path | None = None) -> str | None:
    """Plain-language reason `morning-note.local.json` cannot be used, or None when absent or valid."""
    path = SETTINGS_FILE if path is None else path
    if not path.exists() and not path.is_symlink():
        return None
    try:
        st = os.lstat(path)
        if path.is_symlink():
            return f"{path.name} is a symbolic link; replace it with a regular file (mode 0600)."
        if not os.path.isfile(path):
            return f"{path.name} is not a regular file."
        if hasattr(os, "getuid") and st.st_uid != os.getuid():
            return f"{path.name} is not owned by the current user."
        if st.st_mode & 0o022:
            return f"{path.name} is writable by group or others (run: chmod 600 {path.name})."
        raw = path.read_bytes()
        if len(raw) > SETTINGS_MAX_BYTES:
            return f"{path.name} is larger than {SETTINGS_MAX_BYTES} bytes."
        data = json.loads(raw.decode("utf-8"))
        if not isinstance(data, dict) or data.get("engine") not in ENGINES:
            return f"{path.name} has an unsupported engine setting."
        if "model" in data and not (isinstance(data["model"], str) and _MODEL_SETTING_RE.fullmatch(data["model"])):
            return f"{path.name} has an invalid model setting."
        if "claude_path" in data and not (isinstance(data["claude_path"], str)
                                          and os.path.isabs(data["claude_path"])):
            return f"{path.name} has a non-absolute claude_path."
        if "notify" in data and not isinstance(data["notify"], bool):
            return f"{path.name} has a non-boolean notify setting."
    except (OSError, ValueError, UnicodeDecodeError, RecursionError) as exc:
        return f"{path.name} could not be read: {exc}."
    return None


def load_settings(path: Path | None = None) -> tuple[dict | None, str | None]:
    """(None, None) when the file is absent; (dict, None) when valid;
    (None, "setting_unreadable") when it is there but cannot be used."""
    path = SETTINGS_FILE if path is None else path
    if not path.exists() and not path.is_symlink():
        return None, None
    why = settings_problem(path)
    if why is not None:
        print(f"note: {why}", file=sys.stderr)
        return None, "setting_unreadable"
    try:
        return json.loads(path.read_bytes().decode("utf-8")), None
    except (OSError, ValueError, UnicodeDecodeError, RecursionError):
        return None, "setting_unreadable"


def _write_switch(content: dict) -> None:
    """Mode 0600 from the start, then replaced in one step."""
    SETTINGS_FILE.parent.mkdir(parents=True, exist_ok=True)
    tmp = SETTINGS_FILE.with_name(".morning-note-new.local.json")   # *.local.json: ignored by git too
    try:
        os.unlink(tmp)
    except OSError:
        pass
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(content, f)
        f.write("\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, SETTINGS_FILE)


def _switch_content(engine: str) -> dict:
    """{"engine", "notify": true}, keeping a helper's valid "model" and "claude_path"."""
    content = {"engine": engine, "notify": True}
    old, _ = load_settings()
    if old:
        for key in ("model", "claude_path"):
            if key in old:
                content[key] = old[key]
    return content


# ---------------------------------------------------------------- self-test results

def _read_selftests() -> dict:
    try:
        data = json.loads(SELFTEST_FILE.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _store_selftest(context: str, result: dict) -> None:
    data = _read_selftests()
    data[context] = result
    SELFTEST_FILE.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".note-selftest-", dir=SELFTEST_FILE.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=1)
        os.replace(tmp, SELFTEST_FILE)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def _at(entry) -> datetime | None:
    try:
        return datetime.fromisoformat(entry["at"])
    except (TypeError, KeyError, ValueError):
        return None


def _terminal_ok_recent() -> bool:
    """A Terminal self-test with result ok in the last 30 days."""
    entry = _read_selftests().get("terminal")
    at = _at(entry)
    return (isinstance(entry, dict) and entry.get("result") == "ok" and at is not None
            and datetime.now() - at <= timedelta(days=TERMINAL_OK_DAYS))


def self_test(context: str) -> dict:
    """Send the made-up SELFTEST_BUNDLE once. Never opens ring.db. context is
    "terminal" or "background". Returns the stored result."""
    started = time.monotonic()
    result = {"at": None, "result": "internal_error", "wording_ok": None, "version": None, "auth_method": None}
    try:
        settings, _ = load_settings()
        settings = settings or {}
        override = settings.get("claude_path")
        claude = note_ai.find_claude(override if isinstance(override, str) else None)
        if claude is None:
            result["result"] = "not_installed"
        else:
            result["version"] = _tool_version(claude)
            bundle = note_facts.SELFTEST_BUNDLE
            payload = note_facts.payload_text(bundle["facts"])
            recent = context == "background" and _terminal_ok_recent()
            ai = note_ai.ask(bundle, payload, settings, started, recent, lambda: None)
            result["auth_method"] = ai.auth_method
            if ai.reason == "ok":
                result["result"], result["wording_ok"] = "ok", True
            elif ai.reason in _WORDING_CODES:
                result["result"], result["wording_ok"] = "ok", False   # the tool answered; only the wording failed
            else:
                result["result"] = ai.reason
    except Exception:
        result["result"] = "internal_error"
    result["at"] = datetime.now().isoformat(timespec="seconds")
    try:
        _store_selftest(context, result)
    except Exception:
        pass
    if context == "background":
        code = result["result"]
        if code == "ok":
            notify(TITLE_CHECK, "OK: Ring Sync can reach Claude. Only a made-up test was sent.")
        else:
            notify(TITLE_CHECK, "Problem: " + note_facts.ACTION_SHORT.get(
                code, note_facts.REASON_TEXT.get(code, note_facts.REASON_TEXT["internal_error"])))
        print(f"note-selftest: background {code}", flush=True)
    return result


def _tool_version(claude: Path) -> str | None:
    """The first x.y.z of `claude --version`, or None. Self-test only, never daily."""
    folder, temporary = None, False
    try:
        folder, temporary = note_ai.prepare_workdir()
        res = note_ai.run_limited([str(claude), "--version"], "", note_ai.child_env(claude), folder,
                                  VERSION_LIMIT_S, ladder=note_ai.AUTH_LADDER)
        m = re.search(r"\d+\.\d+\.\d+", res.stdout or "")
        return m.group(0) if m else None
    except Exception:
        return None
    finally:
        try:
            note_ai._clean_workdir(folder, temporary)
        except Exception:
            pass


# ---------------------------------------------------------------- the daily step

def _now_minutes() -> str:
    return datetime.now().isoformat(timespec="minutes")


def _log(source: str, reason: str, seconds: float) -> None:
    print(f"note: {source} ({reason}) {seconds:.1f} s", flush=True)


def run_after_sync(db_path: Path, today: date, settings: dict | None, problem: str | None,
                   notifier: Callable[[str, str], bool] | None = None,
                   clock: Callable[[], float] = time.monotonic) -> None:
    """Spec 6.3. Stores the plain note first, then (if switched on) asks Claude once,
    then sends one notification and prints one log line. Never raises."""
    started = clock()
    if settings is None and problem is None:
        return                                           # switch absent: nothing happens at all
    db = None
    row = None
    try:
        db = store.connect(str(db_path))
        existing = store.note_for_day(db, today)
        if existing is not None and existing.get("sent") is not None:
            _close(db)
            return                                       # at most one request per day
        first_today = existing is None                   # at most one notification per day

        bundle = note_facts.compute(db, today)
        facts = bundle["facts"]
        row = {"day": today.isoformat(), "created_at": None, "facts": facts,
               "note_values": {"values": bundle["values"], "local": bundle["local"]},
               "plain": note_facts.plain_text(bundle), "fixed": note_facts.fixed_sentence(bundle),
               "source": "plain", "ai_text": None, "reason": "internal_error",
               "sent": None, "sent_instructions": None, "sent_at": None}
        store.save_note(db, row)                         # the plain note is stored from here on

        if problem is not None:
            reason = "setting_unreadable"
        elif settings.get("engine") != "claude":
            reason = "engine_plain"
        elif facts.get("last_night") != "recorded":
            reason = "nothing_to_send"
        elif facts.get("body_signals") is True:
            reason = "body_signals"
        else:
            reason = None
        if reason is not None:
            row.update(reason=reason, created_at=None)
            store.save_note(db, row)
        else:
            payload = note_facts.payload_text(facts)
            note_facts.check_payload(payload)            # ValueError: internal_error, nothing sent
            instructions = note_ai.PROMPT_FILE.read_bytes().decode("utf-8")   # the same bytes the tool gets

            def on_send():
                row.update(sent=payload, sent_instructions=instructions, sent_at=_now_minutes(),
                           reason="started", created_at=None)
                store.save_note(db, row)

            result = note_ai.ask(bundle, payload, settings, started, _terminal_ok_recent(), on_send,
                                 clock=clock)
            if result.reason == "ok" and result.text:
                row.update(source="ai", ai_text=result.text, reason="ok")
            else:
                row.update(source="plain", ai_text=None, reason=result.reason)
            if not result.sent:
                # The child never read the phrases (or never started): the row must not say otherwise.
                row.update(sent=None, sent_instructions=None, sent_at=None)
            row["created_at"] = None
            store.save_note(db, row)
    except Exception:
        _log("plain", "internal_error", clock() - started)
        _close(db)
        return

    try:
        previous = store.note_for_day(db, today - timedelta(days=1))
        previous_reason = previous["reason"] if previous else None
        wanted = True if settings is None else settings.get("notify", True) is not False
        if wanted and first_today:
            (notifier or notify)(*notification_for(row, previous_reason))
    except Exception:
        pass
    finally:
        _close(db)
    _log(row["source"], row["reason"], clock() - started)


def _close(db) -> None:
    try:
        if db is not None:
            db.close()
    except Exception:
        pass


# ---------------------------------------------------------------- notifications

def _opening(text: str, limit: int = NOTIFY_MAX) -> str:
    """Whole sentences from the start while the total stays within limit. A first
    sentence that is too long alone is cut at the last space before character 109."""
    text = " ".join((text or "").split())
    sentences = re.split(r"(?<=\.)\s+", text) if text else []
    out = ""
    for s in sentences:
        candidate = f"{out} {s}" if out else s
        if len(candidate) > limit:
            break
        out = candidate
    if out or not sentences:
        return out
    head = sentences[0][:limit - 1]
    cut = head.rfind(" ")
    return (head[:cut] if cut > 0 else head[:limit - 2]) + "…"


def notification_for(row: dict, previous_reason: str | None) -> tuple[str, str]:
    """(title, body). The fixed learning sentence is never in it."""
    reason = row.get("reason")
    if row.get("source") == "ai" and row.get("ai_text"):
        return TITLE_AI, _opening(row["ai_text"])
    if reason in note_facts.ACTION_SHORT and previous_reason != reason:
        return TITLE_PLAIN, f"AI note paused: {note_facts.ACTION_SHORT[reason]}. The plain note is on the dashboard."
    return TITLE_PLAIN, _opening(row.get("plain") or "") or "The plain note is on the dashboard."


def notify(title: str, body: str) -> bool:
    """Show a macOS notification. The texts go to osascript as arguments, never into
    the script. Returns False when it could not be shown. Never raises."""
    try:
        if not OSASCRIPT.exists():
            return False
        title, body = str(title).lstrip("-"), str(body).lstrip("-")
        res = subprocess.run([str(OSASCRIPT), "-e", "on run argv",
                              "-e", "display notification (item 2 of argv) with title (item 1 of argv)",
                              "-e", "end run", title, body],
                             timeout=NOTIFY_LIMIT_S, capture_output=True, stdin=subprocess.DEVNULL)
        return res.returncode == 0
    except Exception:
        return False


# ---------------------------------------------------------------- owner commands

def enable(engine: str) -> int:
    """engine "claude" or "plain". Prints plain sentences. Returns 0."""
    if not CLEAN_SYNC_FILE.exists():
        print(MSG_NOT_YET)
        return 0
    if engine == "plain":
        _write_switch(_switch_content("plain"))
        print(MSG_PLAIN_ON)
        return 0
    if not APP.exists():
        print(MSG_NO_APP)
        return 0

    terminal = self_test("terminal")
    if terminal["result"] == "ok":
        print("Terminal test: OK.")
    else:
        print("Terminal test: problem: " + note_facts.REASON_TEXT.get(
            terminal["result"], note_facts.REASON_TEXT["internal_error"]))

    began = datetime.now().replace(microsecond=0)
    try:
        subprocess.run([str(OPEN), "-n", "-g", "-W", str(APP), "--args", "--note-selftest"],
                       timeout=OPEN_LIMIT_S, capture_output=True, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError):
        pass
    background = _read_selftests().get("background")
    at = _at(background)
    if not isinstance(background, dict) or at is None or at < began:
        print(MSG_STALE + _still_on())
        return 0
    code = background.get("result")
    if code == "ok":
        _write_switch(_switch_content("claude"))
        print(MSG_ON)
        return 0
    if code == "login_not_readable_sent":   # the dashboard text says "the phrases below"; here there is nothing below
        text = MSG_SIGNIN_TEST_SENT
    else:
        text = note_facts.REASON_TEXT.get(code, note_facts.REASON_TEXT["internal_error"])
    message = f"The morning note was not switched on: {text}"
    if code in ("login_not_readable", "login_not_readable_sent"):
        message += " " + MSG_PLAIN_HINT
    print(message + _still_on())
    return 0


def _still_on() -> str:
    """A sentence for a failed --enable while an earlier --enable left the AI note on."""
    settings, _ = load_settings()
    return (" " + MSG_STILL_ON) if isinstance(settings, dict) and settings.get("engine") == "claude" else ""


def disable() -> int:
    """Delete the switch file. Rows already in ring.db stay."""
    try:
        os.unlink(SETTINGS_FILE)
        print(MSG_OFF)
    except FileNotFoundError:
        print(MSG_ALREADY_OFF)
    return 0


# ---------------------------------------------------------------- entry point

def _on_sigterm(signum, frame):
    """The watchdog in auto_sync.sh stopped this step: end the tool's whole process
    group and leave at once. The row keeps reason 'started', which the dashboard explains."""
    for p in list(note_ai.ACTIVE):
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except Exception:
            pass
    os._exit(0)


def _parse(argv: list[str]):
    """(command, db path, today) or None. No argparse: it would exit on a bad argument."""
    commands = {"--after-sync", "--self-test-background", "--enable", "--enable-plain", "--disable"}
    command, db_path, today = None, None, None
    it = iter(argv)
    for a in it:
        if a in commands:
            if command is not None:
                return None
            command = a
        elif a == "--db":
            db_path = Path(next(it, ""))
            if not str(db_path) or str(db_path) == ".":
                return None
        elif a == "--today":
            try:
                today = date.fromisoformat(next(it, ""))
            except ValueError:
                return None
        else:
            return None
    if command is None:
        return None
    return command, db_path, today


def main(argv: list[str] | None = None) -> int:
    """Always returns 0."""
    previous, command = None, None
    try:
        previous = signal.signal(signal.SIGTERM, _on_sigterm)
    except (ValueError, OSError):
        pass
    try:
        parsed = _parse(sys.argv[1:] if argv is None else list(argv))
        if parsed is None:
            print(USAGE)
            return 0
        command, db_path, today = parsed
        if command == "--after-sync":
            settings, problem = load_settings()
            if settings is None and problem is None:
                return 0                                 # switch absent: off
            if today is None and datetime.now().hour < DAY_STARTS_HOUR:
                # auto_sync.sh counts a sync as this morning's only from 05:00. A night-time run
                # (for example at login after an overnight update) must not use up the day's note.
                print(f"note: not before {DAY_STARTS_HOUR:02d}:00", flush=True)
                return 0
            run_after_sync(DB if db_path is None else db_path, today or date.today(), settings, problem)
        elif command == "--self-test-background":
            self_test("background")
        elif command == "--enable":
            enable("claude")
        elif command == "--enable-plain":
            enable("plain")
        elif command == "--disable":
            disable()
    except BaseException:
        if command == "--after-sync":
            try:
                _log("plain", "internal_error", 0.0)
            except Exception:
                pass
    finally:
        if previous is not None:
            try:
                signal.signal(signal.SIGTERM, previous)
            except (ValueError, OSError):
                pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
