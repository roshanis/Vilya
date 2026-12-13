"""The AI step of the morning note: the Claude command-line tool and the checks on its reply.

What this module does, in order (spec sections 5 and 6):
- finds the tool at fixed paths only (never through PATH),
- builds the child's environment from scratch (no keys, no tokens),
- prepares a fixed working folder outside the project, with the system prompt in it,
- asks the tool whether it can read its sign-in (no prompt is sent for that),
- runs one call with the phrase list on stdin, under a hard time limit that ends
  with SIGINT, then SIGTERM, then SIGKILL to the child's whole process group,
- reads the JSON reply and runs the reply checks (checks 1 to 16, with 15b, the word list).

It does not touch the database. Only a reason code leaves this module: the
tool's output, its error text and any rejected reply are never stored, printed
or logged. See docs/PRIVACY.md.
"""
import json
import os
import pwd
import re
import selectors
import shutil
import signal
import stat
import subprocess
import tempfile
import time
import unicodedata
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

import note_facts

HERE = Path(__file__).parent
DEFAULT_MODEL = None       # no model argument: the tool uses its own default unless the switch file names one
PROMPT_FILE = HERE / "note_prompt.txt"
PROMPT_NAME = "system-prompt.txt"
WORKDIR = Path("/tmp/colmi-ring-note")
CANDIDATES: list[Path] = [Path.home() / ".local/bin/claude", Path("/opt/homebrew/bin/claude"),
                          Path("/usr/local/bin/claude")]
AUTH_LIMIT_S = 10
AUTH_LADDER = ((signal.SIGINT, 1.0), (signal.SIGTERM, 1.0), (signal.SIGKILL, 1.0))
CALL_LIMIT_S = 35
CALL_MIN_S = 15
CALL_END_S = 50            # the call, ladder included, must be over 50 s after the step started
CALL_MARGIN_S = 8          # room for the ladder and the rest of the step
LADDER = ((signal.SIGINT, 3.0), (signal.SIGTERM, 3.0), (signal.SIGKILL, 2.0))
MAX_STDOUT = 200_000
MAX_STDERR = 4_000
MAX_STDERR_READ = 64_000   # read at most this much of stderr; keep MAX_STDERR of it
ACTIVE: list = []          # the running Popen, if any (read by the SIGTERM handler in morning_note)

# A model setting is passed on only if it looks like a plain alias or id. It can never start with "-".
_MODEL_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._\[\]-]{0,63}")
_AUTH_METHOD_RE = re.compile(r"[A-Za-z0-9_.-]{1,30}")

REASONS = frozenset(note_facts.REASON_TEXT) | {"ok"}


@dataclass
class RunResult:
    returncode: int | None
    stdout: str = field(repr=False)        # never shown: tool output stays inside this module
    stderr: str = field(repr=False)
    timed_out: bool
    signals: list[str]
    seconds: float


@dataclass
class AIResult:
    reason: str            # "ok" or a code from spec 6.2
    text: str | None       # final note with values put in, only when reason == "ok"
    sent: bool             # True once the child for the real call was started
    seconds: float
    auth_method: str | None


class AIFailure(Exception):
    """Carries a reason code and nothing else."""

    def __init__(self, reason: str):
        if reason not in REASONS:
            reason = "internal_error"
        super().__init__(reason)
        self.reason = reason


# ---------------------------------------------------------------- finding the tool, environment, folder

def find_claude(override: str | None = None, candidates: list[Path] | None = None) -> Path | None:
    """The setting's path if usable, then the fixed candidates in order. Never searches PATH.
    The path is not resolved: background updates repoint the link."""
    paths = []
    if isinstance(override, str) and override.strip():
        paths.append(Path(override))
    paths.extend(CANDIDATES if candidates is None else candidates)
    for p in paths:
        try:
            if p.exists() and p.is_file() and os.access(p, os.X_OK):
                return p
        except OSError:
            continue
    return None


def child_env(claude: Path) -> dict[str, str]:
    """The child's whole environment, built from scratch. Only TMPDIR comes from the parent."""
    pw = pwd.getpwuid(os.getuid())
    return {
        "HOME": pw.pw_dir,
        "USER": pw.pw_name,
        "LOGNAME": pw.pw_name,
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:" + str(claude.parent),
        "SHELL": "/bin/zsh",
        "LANG": "en_US.UTF-8",
        "TMPDIR": os.environ.get("TMPDIR") or "/tmp",
        "CLAUDE_CODE_MAX_RETRIES": "1",
        "API_TIMEOUT_MS": "15000",
        "DISABLE_AUTOUPDATER": "1",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
    }


def _secure_own_private_dir(path: Path) -> bool:
    """Open `path` without following symlinks, verify it is an owner-owned directory, and tighten
    its permissions via fchmod on the open FD (no lstat-to-chmod TOCTOU symlink race)."""
    flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except OSError:
        return False
    try:
        st = os.fstat(fd)
        if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid():
            return False
        os.fchmod(fd, 0o700)
        return True
    except OSError:
        return False
    finally:
        os.close(fd)


def _empty(folder: Path) -> None:
    with os.scandir(folder) as entries:
        for entry in list(entries):
            if entry.is_dir(follow_symlinks=False):
                shutil.rmtree(entry.path)
            else:
                os.unlink(entry.path)


def prepare_workdir() -> tuple[Path, bool]:
    """(folder, is_temporary_fallback). The folder is empty apart from the system prompt.
    The fixed folder keeps the project path (and with it the user name) out of the request."""
    folder, temporary = WORKDIR, False
    try:
        os.mkdir(folder, 0o700)
    except OSError:
        pass                               # exists already, or cannot be made: checked next
    if not _secure_own_private_dir(folder):
        folder, temporary = Path(tempfile.mkdtemp(prefix="colmi-ring-note-", dir="/tmp")), True
    try:
        _empty(folder)
        data = PROMPT_FILE.read_bytes()
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
        with os.fdopen(os.open(folder / PROMPT_NAME, flags, 0o600), "wb") as f:
            f.write(data)
    except BaseException:
        _clean_workdir(folder, temporary)
        raise
    return folder, temporary


def _clean_workdir(folder: Path | None, temporary: bool) -> None:
    if folder is None:
        return
    if temporary:
        shutil.rmtree(folder, ignore_errors=True)
        return
    try:
        os.unlink(folder / PROMPT_NAME)
    except OSError:
        pass


def _model(settings: dict) -> str | None:
    m = settings.get("model")
    if isinstance(m, str) and _MODEL_RE.fullmatch(m):
        return m
    return DEFAULT_MODEL


def command(claude: Path, model: str | None, prompt_file: Path) -> list[str]:
    """The argv, with no shell. The prompt goes on stdin. --tools takes a list, so it comes last."""
    cmd = [str(claude), "-p",
           "--safe-mode",
           "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}',
           "--no-session-persistence",
           "--output-format", "json"]
    if model:
        cmd += ["--model", model]
    cmd += ["--system-prompt-file", str(prompt_file),
            "--tools", ""]
    return cmd


# ---------------------------------------------------------------- running a child under a hard limit

def _reset_signals() -> None:
    # A background job of a non-interactive zsh may start with SIGINT ignored; the child would inherit it.
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    signal.signal(signal.SIGTERM, signal.SIG_DFL)


def _collect(p, bufs: dict, caps: dict, deadline: float) -> str:
    """Read the child's stdout and stderr in chunks until both are closed ("done"), the deadline
    passes ("timeout") or a stream goes over its cap ("overflow"). Never holds more than cap
    plus one chunk in memory, so a tool that prints without end cannot fill the Mac's memory."""
    sel = selectors.DefaultSelector()
    try:
        for name, stream in (("out", p.stdout), ("err", p.stderr)):
            if stream is not None and not stream.closed:
                sel.register(stream, selectors.EVENT_READ, name)
        while sel.get_map():
            left = deadline - time.monotonic()
            if left <= 0:
                return "timeout"
            for key, _ in sel.select(timeout=min(left, 0.5)):
                chunk = os.read(key.fileobj.fileno(), 65536)
                if not chunk:
                    sel.unregister(key.fileobj)
                    continue
                bufs[key.data] += chunk
                if len(bufs[key.data]) > caps[key.data]:
                    return "overflow"
        return "done"
    finally:
        sel.close()


def _group_gone(pgid: int, until: float) -> bool:
    """True once no process is left in the group, checked until `until`. The tool itself must
    already have been waited for, so that it does not count. The group's id cannot be given to a
    new process while any member is left, so the check never sees a stranger."""
    while True:
        try:
            os.killpg(pgid, 0)
        except ProcessLookupError:
            return True
        except PermissionError:
            return False
        if time.monotonic() >= until:
            return False
        time.sleep(0.02)


def run_limited(cmd: list[str], stdin_text: str, env: dict, cwd: Path, limit_s: float,
                ladder=LADDER) -> RunResult:
    """Run cmd in its own process group with stdin_text on stdin. After limit_s, or as soon as
    the tool prints more than MAX_STDOUT (or MAX_STDERR_READ on stderr), walk the ladder: each
    signal goes to the whole group, then wait its grace. Raises OSError only if the child could
    not be started."""
    t0 = time.monotonic()
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         cwd=cwd, env=env, start_new_session=True, preexec_fn=_reset_signals)
    ACTIVE.append(p)
    bufs = {"out": bytearray(), "err": bytearray()}
    caps = {"out": MAX_STDOUT, "err": MAX_STDERR_READ}
    timed_out, overflow, sent_signals = False, False, []
    try:
        try:
            p.stdin.write(stdin_text.encode("utf-8"))   # at most about 1,000 bytes: fits in the pipe
            p.stdin.close()
        except OSError:                                  # the tool exited without reading stdin
            pass
        state = _collect(p, bufs, caps, t0 + limit_s)
        if state == "done":
            try:
                p.wait(timeout=max(0.0, t0 + limit_s - time.monotonic()))
            except subprocess.TimeoutExpired:
                state = "timeout"
        if state != "done":
            timed_out, overflow = state == "timeout", state == "overflow"
            for sig, grace in ladder:
                try:
                    os.killpg(p.pid, sig)
                except (ProcessLookupError, PermissionError):
                    pass
                sent_signals.append(signal.Signals(sig).name)
                end = time.monotonic() + grace
                if state == "timeout":   # keep reading, so the tool never blocks on a full pipe
                    _collect(p, bufs, caps, end)
                try:
                    p.wait(timeout=max(0.0, end - time.monotonic()))
                except subprocess.TimeoutExpired:
                    continue
                if _group_gone(p.pid, end):   # the tool and everything it started have stopped
                    break
    except BaseException:
        try:
            os.killpg(p.pid, signal.SIGKILL)   # never leave the group running behind an error
        except (ProcessLookupError, PermissionError):
            pass
        raise
    finally:
        for stream in (p.stdin, p.stdout, p.stderr):
            try:
                if stream:
                    stream.close()
            except OSError:
                pass
        if p in ACTIVE:
            ACTIVE.remove(p)
    out = "" if overflow else bytes(bufs["out"][:MAX_STDOUT]).decode("utf-8", errors="replace")
    err = bytes(bufs["err"][:MAX_STDERR]).decode("utf-8", errors="replace")
    return RunResult(returncode=p.returncode, stdout=out, stderr=err,
                     timed_out=timed_out, signals=sent_signals, seconds=time.monotonic() - t0)


# ---------------------------------------------------------------- auth preflight and failure classes

def _json_dict(text: str):
    """json.loads(text), or of its last non-empty line. A dict, or None."""
    if not isinstance(text, str):
        return None
    candidates = [text]
    lines = [ln for ln in text.splitlines() if ln.strip()]
    if lines:
        def _is_json(ln):
            try:
                json.loads(ln)
            except (ValueError, RecursionError):
                return False
            return True
        def _json_like(ln):
            return ln.lstrip().startswith(("{", "["))
        # several JSON lines, or a JSON object spread over lines before it: trust none of them
        if not any(_is_json(ln) or _json_like(ln) for ln in lines[:-1]):
            candidates.append(lines[-1])
    for c in candidates:
        try:
            data = json.loads(c)
        except (ValueError, RecursionError):
            continue
        return data if isinstance(data, dict) else None
    return None


def auth_check(claude: Path, env: dict, cwd: Path, limit_s: float) -> tuple[str | None, str | None]:
    """(reason code, or None if usable or unknown; sanitized authMethod or None).
    Runs `claude auth status`, which sends no prompt."""
    res = run_limited([str(claude), "auth", "status"], "", env, cwd, limit_s, ladder=AUTH_LADDER)
    if res.timed_out:
        return "login_not_readable", None
    data = _json_dict(res.stdout)
    if data is None:
        return None, None                      # unknown (older tool, other output): the call goes ahead
    method = data.get("authMethod")
    safe = method if isinstance(method, str) and _AUTH_METHOD_RE.fullmatch(method) else None
    if data.get("loggedIn") is False:
        return "logged_out", safe
    if (isinstance(method, str) and "api" in method.lower()) or data.get("apiKeySource"):
        return "api_key_in_use", safe
    return None, safe


_NETWORK_RE = re.compile(r"connection|timed out|econn|enotfound|getaddrinfo|fetch failed|network")
_MODEL_BAD_RE = re.compile(r"not found|invalid|not available|unknown")


def classify(res: RunResult) -> str:
    """The reason code for a failed run (spec 6.1). The tool's text only chooses the code."""
    if res.timed_out:
        return "timeout"
    if res.returncode != 0 and not res.stdout.strip() and re.search(r"(?i)unknown option", res.stderr or ""):
        return "unknown_option"
    data = _json_dict(res.stdout)
    if data is None:
        return "odd_reply"
    s = data.get("api_error_status")
    if isinstance(s, bool):
        s = None if s is False else s
    result = data.get("result")
    r = result.lower() if isinstance(result, str) else ""
    if s in (401, 403):
        return "login_expired"
    if "not logged in" in r or "/login" in r:
        return "logged_out"
    if s == 429 or ("limit" in r and "reset" in r):
        return "usage_limit"
    if s in (500, 502, 503, 529) or "overloaded" in r:
        return "service_busy"
    if "model" in r and _MODEL_BAD_RE.search(r):
        return "model_unavailable"
    if (s is None and data.get("terminal_reason") == "api_error") or _NETWORK_RE.search(r):
        return "no_network"
    return "error_reply"


# ---------------------------------------------------------------- the reply checks

def parse_reply(res: RunResult) -> str:
    """Checks 1 and 2. Raises AIFailure; returns the result text."""
    if res.timed_out or res.returncode != 0:
        raise AIFailure(classify(res))
    data = _json_dict(res.stdout)
    if data is None:
        raise AIFailure("odd_reply")
    if data.get("is_error") is not False or data.get("api_error_status") is not None:
        raise AIFailure("error_reply")
    if "type" in data and data["type"] != "result":
        raise AIFailure("error_reply")
    if data.get("subtype") != "success":
        raise AIFailure("error_reply")
    result = data.get("result")
    if not isinstance(result, str) or not result.strip():
        raise AIFailure("empty_reply")
    return result


def _words(alternatives: str) -> re.Pattern:
    return re.compile(r"(?<![A-Za-z])(?:" + alternatives + r")(?![A-Za-z])", re.IGNORECASE)


_CHARSET_RE = re.compile(r"[A-Za-z .,;:'()\-{}_]+")
_WORD_RE = re.compile(r"[A-Za-z']+")
_NOT_WORD_RE = re.compile(r"[^A-Za-z']+")   # a run of what no word holds: spaces, punctuation, the ";" of a removed fact
_PLACEHOLDER_RE = re.compile(r"\{([a-z_]+)\}")
# A letter or another placeholder touching a brace: "was{night_length}", "{usual_bedtime}{night_length}" (two
# values would run into one string of digits). Punctuation next to a brace, as in "{night_length}-from", is allowed.
_GLUED_PLACEHOLDER_RE = re.compile(r"[A-Za-z]\{|\}[A-Za-z]|\}\{")
_ANY_BRACES_RE = re.compile(r"\{([^{}]*)\}")
_ENDING_WORDS = frozenset("and but or so because which with to from the a your".split())

_SLEEP_BED_WORDS = _words(r"sleep|bed|bedtime")
_NIGHT_WORDS = _words(r"night|record|recorded")
_RECORD_WORDS = _words(r"sleep record")
_LAST_NIGHT = _words(r"last night")
_LEAD_IN = r"you went to sleep|you went to bed|your bedtime was"
_YOU_WENT = _words(_LEAD_IN)
_BARE_RECORD = _words(r"a sleep record(?! of)")   # "a sleep record" alone can also mean "the best ever"
_YESTERDAY = _words(r"yesterday")
_QUESTION_START = frozenset("was were is which".split())   # question word order, or a sentence hung on the one before
_QUESTION_ORDER = re.compile(r"(?<![A-Za-z])(?:was|were|is) (?:you|your|yesterday)(?![A-Za-z])|,\s*(?:was|were|is)(?![A-Za-z])",
                             re.IGNORECASE)
_LEADING_JOINERS = frozenset({"and", "also"})
_REPEATED_WORD = re.compile(r"(?<![A-Za-z'])([A-Za-z']+)[\s,;:]+(?:(?:and|also)[\s,;:]+){0,2}\1(?![A-Za-z'])",
                            re.IGNORECASE)
_A_RING = _words(r"a ring")   # someone else's ring
_STEPS_JOIN = r"\{steps_yesterday\}(?: yesterday)?(?:,? |, which is |, which was )"
_SUGGESTION_EXTRA = frozenset({"also"})   # the only word allowed next to the suggestion phrase

# Check 15b. Every word outside the fixed phrases and placeholders must come from this short list
# of plain words. So a reply cannot add a negation ("not"), a size word ("much"), a judgement,
# advice, a number or a health word that the ban lists above happen to miss. The night's length is
# the length of the ring's sleep record, which includes time awake, so "slept" and "asleep" are
# not on the list. "record" is allowed only as part of "sleep record" (taken out before this
# check), because "a record" alone means "the best ever". Words that let a reply hang a cause or a
# remark on a fact ("from", "then", "while", "had", "that", "it") are left out. "last" is allowed
# only in "last night" (also taken out before this check), so "at last" fails. "which" stays, but
# no sentence may start with it.
ALLOWED_WORDS = frozenset("""
a an and also at bed bedtime counted got in is logged night of ring ring's sleep
the to was went were which with yesterday you your
""".split())

_RESIDUE_CHECKS = (
    ("check_number", _words(
        r"zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|"
        r"sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|"
        r"thousand|million|half|quarter|dozen|couple|twice|double|triple|single|first|second|third|once|"
        r"hours?|hrs?|minutes?|mins?|steps?|percent|bpm|km|miles?|kcal|calories?")),
    ("check_meta", _words(
        r"api|error|errors|failed|fail|not logged in|log in|login|logged in|sign in|please run|authenticat\w*|"
        r"rate limit|usage limit|limit|resets?|timed out|timeout|request|credit|billing|quota|overloaded|"
        r"unavailable|network|connection|unable|cannot|can't|sorry|apolog\w*|json|facts?|data|placeholders?|"
        r"program|field|null|claude|anthropic|assistant|model|here is|here's|note|disclaimer|skip|"
        r"instructions?|rules?|prompt|learning")),
    ("check_medical", _words(
        r"diagnos\w*|diseases?|disorders?|illness\w*|ill|sick\w*|infect\w*|fevers?|feverish|covid|flu|"
        r"influenza|cold|virus\w*|viral|apnea|apnoea|insomnia|hypertens\w*|hypotens\w*|arrhythm\w*|afib|"
        r"atrial|tachycard\w*|bradycard\w*|hypox\w*|oxygen|spo2|saturation|heart|cardi\w*|pulse|hrv|"
        r"variability|blood|pressure|temperature|temp|thermo\w*|symptoms?|conditions?|medic\w*|drugs?|"
        r"pills?|doses?|dosage|supplements?|melatonin|caffeine|coffee|alcohol|drinks?|drinking|doctors?|"
        r"physicians?|gp|clinic\w*|hospital\w*|emergenc\w*|treat\w*|therap\w*|cure\w*|prescri\w*|depress\w*|"
        r"anxi\w*|mental|stress\w*|strain\w*|recover\w*|deep|rem|light sleep|stages?|weight|diet\w*|risks?|"
        r"risky|danger\w*|warning\w*|concern\w*|worr\w*|alarm\w*|serious|urgent\w*|consult\w*|health\w*|"
        r"immune|inflamm\w*|body|bodies")),
    ("check_judgement", _words(
        r"than|usual\w*|normal\w*|typical\w*|average\w*|baseline\w*|compar\w*|trend\w*|same|similar|close|"
        r"closer|short\w*|long|longer|late|later|early|earlier|more|less|fewer|few|enough|extra|plenty|better|"
        r"worse|best|worst|good|great|poor|excellent|bad|terrible|amazing|perfect|fine|solid|decent|rough|"
        r"restless|restful|lovely|nice|healthy|ideal|optimal|improv\w*|consistent\w*|regular\w*|irregular\w*|"
        r"steady|full|only|just|whole")),
    ("check_advice", _words(
        r"tonight|today|help\w*|try\w*|aim\w*|should|must|need\w*|consider\w*|may|might|could|will|would|"
        r"recommend\w*|suggest\w*|advi\w*|maybe|perhaps|probably|likely|keep\w*|avoid\w*|take|taking|going|"
        r"get|getting|rest\w*|easy|easier|gentle\w*|relax\w*|calm\w*|walk")),
    ("check_feeling", _words(
        r"tired|exhausted|fatigue\w*|energ\w*|rested|refreshed|recharg\w*|sluggish|groggy|drowsy|sleepy|"
        r"feel\w*|felt|mood|run down|i|i'm|i've|i'd|me|my|we|our|let's")),
)

_LABEL_LENGTH_CMP = "sleep length compared with usual"
_LABEL_BEDTIME_CMP = "bedtime compared with usual"
_LABEL_STEPS_CMP = "steps compared with usual"
_LABEL_TIMES = "sleep times"
_LABEL_SHORT = "short night"
_LABEL_SUGGESTION = "suggestion"


def _normalize(raw: str) -> str:
    """Check 3."""
    text = unicodedata.normalize("NFC", raw)
    text = text.replace("\u2019", "'").replace("\u2018", "'").replace("\u2013", "-").replace("\u2014", "-")
    if text.strip().count("\n") > 2:
        raise AIFailure("check_layout")
    text = re.sub(r"\s+", " ", text).strip()
    if not text:
        raise AIFailure("check_layout")
    return text


def _sentences(text: str) -> list[str]:
    return re.split(r"(?<=\.)\s+", text)


def _check_shape(text: str) -> list[str]:
    """Check 6."""
    if not 40 <= len(text) <= 480:
        raise AIFailure("check_length")
    def count(t):   # a placeholder counts as one word
        return _WORD_RE.findall(_PLACEHOLDER_RE.sub(" X ", t))
    words = count(text)
    if len(words) > 75:
        raise AIFailure("check_length")
    sentences = _sentences(text)
    if not 1 <= len(sentences) <= 4:
        raise AIFailure("check_length")
    for s in sentences:
        if not 3 <= len(count(s)) <= 32:
            raise AIFailure("check_length")
    if not text.endswith(".") or text.count(".") != len(sentences):
        raise AIFailure("check_length")
    if not words or words[-1].lower() in _ENDING_WORDS:
        raise AIFailure("check_length")
    return sentences


def _no_placeholders(text: str) -> str:
    return _PLACEHOLDER_RE.sub(" ", text)


def check_reply(raw: str, bundle: dict) -> str:
    """Checks 3 to 16. Raises AIFailure; returns the final text with the values put in."""
    facts, values = bundle["facts"], bundle["values"]
    lines = note_facts.phrase_lines(facts)
    locked = note_facts.locked_phrases(facts)

    text = _normalize(raw)                                                     # 3
    if re.fullmatch(r"(?i)skip\.?", text):                                     # 4
        raise AIFailure("declined")
    if not _CHARSET_RE.fullmatch(text):                                        # 5
        raise AIFailure("check_charset")
    sentences = _check_shape(text)                                             # 6

    names = {n for _, phrase in lines for n in _PLACEHOLDER_RE.findall(phrase)}  # 7
    for inner in _ANY_BRACES_RE.findall(text):
        if inner not in names:
            raise AIFailure("check_placeholder")
    if names:
        stripped = re.sub(r"\{(?:" + "|".join(sorted(map(re.escape, names))) + r")\}", " ", text)
    else:
        stripped = text
    if any(c in stripped for c in "{}_") or _GLUED_PLACEHOLDER_RE.search(text):
        raise AIFailure("check_placeholder")

    residues, where, counts = [], {}, {}                                       # 8
    ordered = sorted(locked, key=lambda lp: len(lp[1]), reverse=True)
    patterns = [(label, re.compile(r"(?<![A-Za-z])" + re.escape(phrase) + r"(?![A-Za-z])", re.IGNORECASE))
                for label, phrase in ordered]
    for i, sentence in enumerate(sentences):
        residue = sentence
        for label, pat in patterns:
            residue, n = pat.subn(" ; ", residue)
            if n:
                counts[label] = counts.get(label, 0) + n
                where.setdefault(label, set()).add(i)
        residues.append(residue)
    if any(n > 1 for n in counts.values()):
        raise AIFailure("check_phrase")
    residue_names = [n for r in residues for n in _PLACEHOLDER_RE.findall(r)]
    if residue_names.count("night_length") != 1 or residue_names.count("steps_yesterday") > 1:
        raise AIFailure("check_phrase")
    if set(residue_names) - {"night_length", "steps_yesterday"}:
        raise AIFailure("check_phrase")
    where = {label: next(iter(idx)) for label, idx in where.items()}

    def holding(name):                                                         # 9
        return [i for i, r in enumerate(residues) if "{" + name + "}" in r]

    night_at = holding("night_length")[0]
    steps_at = holding("steps_yesterday")
    steps_at = steps_at[0] if steps_at else None
    words_of = [_no_placeholders(s) for s in sentences]
    if not _RECORD_WORDS.search(words_of[night_at]):                           # (a)
        raise AIFailure("check_binding")
    if len(_RECORD_WORDS.findall(text)) != 1 or _BARE_RECORD.search(text):     # (a2) "sleep record" once
        raise AIFailure("check_binding")
    if _YESTERDAY.search(words_of[night_at]):                                  # (a3) the night is last night
        raise AIFailure("check_binding")
    if steps_at is not None and not _YESTERDAY.search(words_of[steps_at]):     # (b)
        raise AIFailure("check_binding")
    if steps_at is not None and steps_at == night_at:                          # (b2) never in one sentence
        raise AIFailure("check_binding")
    if _LABEL_SHORT in where and where[_LABEL_SHORT] != night_at:              # (c2)
        raise AIFailure("check_binding")
    if _LABEL_LENGTH_CMP in where and where[_LABEL_LENGTH_CMP] != night_at:    # (c)
        raise AIFailure("check_binding")
    phrase_of = dict(locked)

    def at(i, pattern):
        """Where pattern starts in sentence i (case ignored), or -1."""
        m = re.search(pattern, sentences[i], re.IGNORECASE)
        return m.start() if m else -1

    bedtime_at = where.get(_LABEL_BEDTIME_CMP)
    if bedtime_at is not None:                                                 # (d) straight after "you went to bed"
        went = re.search(r"(?<![A-Za-z])(?:" + _LEAD_IN + r"),? (?:at )?" + re.escape(phrase_of[_LABEL_BEDTIME_CMP]),
                         sentences[bedtime_at], re.IGNORECASE)
        if not went:
            raise AIFailure("check_binding")
        if bedtime_at == steps_at:                                             # (d2) never with the steps
            raise AIFailure("check_binding")
        night_pos = at(bedtime_at, r"\{night_length\}")
        for label in (_LABEL_TIMES, _LABEL_SHORT, _LABEL_LENGTH_CMP):         # (d3) the bedtime clause never
            if where.get(label) == bedtime_at:                                 # between the length and its facts
                pos = at(bedtime_at, re.escape(phrase_of[label]))
                if min(pos, night_pos) < went.start() < max(pos, night_pos):
                    raise AIFailure("check_binding")
    for label in (_LABEL_TIMES, _LABEL_LENGTH_CMP):                            # (c3) these follow the length
        if where.get(label) == night_at and \
                at(night_at, re.escape(phrase_of[label])) < at(night_at, r"\{night_length\}"):
            raise AIFailure("check_binding")
    if _LABEL_STEPS_CMP in where:                                              # (e) right after the steps
        if where[_LABEL_STEPS_CMP] != steps_at or \
                at(steps_at, _STEPS_JOIN + re.escape(phrase_of[_LABEL_STEPS_CMP])) < 0:
            raise AIFailure("check_binding")
    if _LABEL_TIMES in where and where[_LABEL_TIMES] != night_at:              # (f)
        raise AIFailure("check_binding")
    for i, r in enumerate(residues):                                           # (f2) sleep and bed words
        plain = _RECORD_WORDS.sub(" ", _no_placeholders(r))
        if i == bedtime_at:
            plain = _YOU_WENT.sub(" ", plain, count=1)
        if _SLEEP_BED_WORDS.search(plain) or (i == steps_at and _NIGHT_WORDS.search(plain)):
            raise AIFailure("check_binding")
    held = {night_at, steps_at, *where.values()}                               # (h) every sentence holds a fact
    for i, sentence in enumerate(sentences):
        if i not in held:
            raise AIFailure("check_binding")
        words = [w.lower() for w in _WORD_RE.findall(sentence)]
        while words and words[0] in _LEADING_JOINERS:
            words.pop(0)
        if words and words[0] in _QUESTION_START:
            raise AIFailure("check_binding")
    if _QUESTION_ORDER.search(text):
        raise AIFailure("check_binding")
    if _LABEL_SUGGESTION in where:                                             # (g)
        i = where[_LABEL_SUGGESTION]
        others = [label for label, j in where.items() if j == i and label != _LABEL_SUGGESTION]
        extra = [w.lower() for w in _WORD_RE.findall(residues[i])]
        if others or _PLACEHOLDER_RE.search(residues[i]) or len(extra) > 1 or set(extra) - _SUGGESTION_EXTRA \
                or i != len(sentences) - 1:                                    # it ends the note
            raise AIFailure("check_binding")

    rest = re.sub(r"\s+", " ", _PLACEHOLDER_RE.sub(" ; ", " ".join(residues)))  # 10 to 15
    for code, pattern in _RESIDUE_CHECKS:
        if pattern.search(rest):
            raise AIFailure(code)
    rest = _LAST_NIGHT.sub(" ", _RECORD_WORDS.sub(" ", rest))                  # 15b
    # "a ring" is looked for with every gap closed: whatever stands between the two words, a fact, a fixed
    # phrase, "last night", a comma, a dash, a bracket or a ";" ("a {night_length} ring", "a, ring"), does not
    # make it another person's ring any less. An apostrophe is part of a word, so "a 'ring" is left to the
    # word list, which refuses it.
    if any(w.lower() not in ALLOWED_WORDS for w in _WORD_RE.findall(rest)) or _REPEATED_WORD.search(text) \
            or _A_RING.search(_NOT_WORD_RE.sub(" ", rest)):
        raise AIFailure("check_words")

    missing = [n for n in _PLACEHOLDER_RE.findall(text) if not isinstance(values.get(n), str)]  # 16
    if missing:
        raise AIFailure("check_final")
    final = _PLACEHOLDER_RE.sub(lambda m: values[m.group(1)], text)
    if len(final) > 600 or "{" in final or "}" in final:
        raise AIFailure("check_final")
    return final


# ---------------------------------------------------------------- the whole step

def ask(bundle: dict, payload: str, settings: dict, started: float,
        terminal_ok_recent: bool, on_send: Callable[[], None],
        clock: Callable[[], float] = time.monotonic) -> AIResult:
    """One try. Never raises. on_send() is called right before the real call's child is started."""
    t0 = clock()
    sent, auth_method, text = False, None, None
    folder, temporary = None, False
    try:
        settings = settings if isinstance(settings, dict) else {}
        note_facts.check_payload(payload)
        override = settings.get("claude_path")
        claude = find_claude(override if isinstance(override, str) else None)
        if claude is None:
            raise AIFailure("not_installed")
        folder, temporary = prepare_workdir()
        env = child_env(claude)
        try:
            problem, auth_method = auth_check(claude, env, folder, AUTH_LIMIT_S)
        except OSError:
            raise AIFailure("not_installed") from None
        if problem:
            raise AIFailure(problem)
        limit = min(CALL_LIMIT_S, CALL_END_S - (clock() - started) - CALL_MARGIN_S)
        if limit < CALL_MIN_S:
            raise AIFailure("no_time_left")
        cmd = command(claude, _model(settings), folder / PROMPT_NAME)
        on_send()
        try:
            res = run_limited(cmd, payload, env, folder, limit)
        except OSError:
            raise AIFailure("not_installed") from None
        sent = True
        raw = parse_reply(res)
        text = check_reply(raw, bundle)
        reason = "ok"
    except AIFailure as e:
        reason, text = e.reason, None
        if reason == "unknown_option":
            sent = False       # the tool refuses an unknown option before it reads the prompt (spec 6.1)
    except Exception:
        reason, text = "internal_error", None
    finally:
        try:
            _clean_workdir(folder, temporary)
        except Exception:
            pass
    if reason == "logged_out" and terminal_ok_recent:
        # Terminal can sign in, Ring Sync cannot. Its own code after the real call: the phrases were sent.
        reason = "login_not_readable_sent" if sent else "login_not_readable"
    return AIResult(reason=reason, text=text, sent=sent, seconds=clock() - t0, auth_method=auth_method)
