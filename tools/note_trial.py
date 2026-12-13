"""Try Claude's wording of the morning note on 30 made-up mornings, before any phone sends a real one.

    python3 tools/note_trial.py --cli --model MODEL_ID
    python3 tools/note_trial.py --api --model MODEL_ID [--price-in DOLLARS --price-out DOLLARS]

The model id is typed on the command line every time. There is no default, and this repository
names no model. With --api it must follow the phone's rule: a lowercase letter first, then lowercase
letters, digits or '-', 2 to 31 in all. With --cli it must follow the Mac's rule.

--cli   sends the 30 made-up mornings through this Mac's Claude tool, with the Mac's own note step
        (note_ai.ask, which uses the Claude subscription). Its results are only indicative: the tool
        adds its own details and settings, so it is not the phone's request. It asks for a typed
        yes first.
--api   sends the same 30 mornings as the phone's exact request (spec 3.4) with an Anthropic key
        typed in at run time. It reads the key with getpass (not shown on screen), prints the most
        the run can use (in tokens, and in dollars only from the prices typed with --price-in and
        --price-out, per million tokens), and sends nothing until the person types yes. Each reply
        is read by the phone's rules M1 to M4 (spec 3.7), then by the Mac's checks 3 to 16. Then it
        sends one more request with a made-up model id, to see which status a missing model gives.

Before sending, it says what it will send (and, with --api, the most it can use) and asks for yes.
After the run it prints the counts by reason code, how many replies were accepted of 30, how many
ended on max_tokens (--api), the input and output tokens (--api), the slowest request in seconds,
and the status for the made-up model id (--api). It never prints a reply's text, the key or a
request.

Why the request is built by hand with urllib: the trial must send the same request as the phone,
and the phone has no SDK; it uses the system's HTTP client. urllib is part of Python, so nothing is
installed on the Mac for it. urllib writes the header names with capitals (X-Api-Key); HTTP header
names do not depend on case. urllib also adds Host, Content-Length, Accept-Encoding and Connection.

The key: it is read once with getpass and lives in one local variable of run_api, which passes it
to each request's x-api-key header and nowhere else. It is never stored, printed, logged, written
to a file, put in an environment variable or a command-line argument, or put in an error text.
Every error of a request is caught where the request is made, and only its reason code is printed,
never the exception's text, the request or its headers. Certificate checking stays on (Python's
default context), redirects are not followed (a redirect would carry the key to another address),
no proxy is taken from the environment, a request gives up when connecting or any one read waits
25 seconds, and nothing is retried. A rejected reply leaves only its reason code; no reply text is
printed or kept.

--api writes no file. --cli runs the Mac's note step, which writes a copy of note_prompt.txt (as
system-prompt.txt) into its own folder under /tmp for the Claude tool and removes it afterwards,
as it does every morning.
"""
import argparse
import getpass
import http.client
import json
import math
import re
import ssl
import sys
import time
import urllib.error
import urllib.request
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "mac"))

import note_ai  # noqa: E402
import note_facts  # noqa: E402

GOLDEN = REPO / "ios" / "RingKit" / "Tests" / "RingScoresTests" / "Golden" / "note_wording.json"
ENDPOINT = "https://api.anthropic.com/v1/messages"
API_VERSION = "2026-10-21"
# The six headers the phone sets, in this order (spec 3.4). The first one carries the key.
HEADER_NAMES = ("x-api-key", "anthropic-version", "content-type", "accept", "accept-language", "user-agent")
FIXED_VALUES = (API_VERSION, "application/json", "application/json", "en", "ring-note")
MAX_TOKENS = 2048
EFFORT = "low"
TIMEOUT_S = 25
MAX_BODY = 64 * 1024                 # M2: a longer reply body is odd_reply
SEND_COUNT = 30
MODEL_PLACEHOLDER = "MODEL_ID"       # how the golden file writes the model id in its request bodies
MISSING_MODEL = "ring-note-made-up-model-id"
KEY_RE = re.compile(r"[A-Za-z0-9_-]{20,512}")
# The phone's rule for a model id (the same as morning_note.py's _MODEL_SETTING_RE), used with --api.
PHONE_MODEL_RE = re.compile(r"[a-z][a-z0-9-]{1,30}")
STATUS_REASONS = {401: "key_rejected", 402: "credit_needed", 403: "key_refused", 404: "model_unavailable",
                  429: "usage_limit", 500: "service_busy", 503: "service_busy", 529: "service_busy"}


# ---------------------------------------------------------------- the request

def headers(key: str) -> list[tuple[str, str]]:
    """The six headers, names and values, in the phone's order."""
    return list(zip(HEADER_NAMES, (key,) + FIXED_VALUES))


def request_body(payload: str, model: str) -> bytes:
    """Exactly these five fields, sorted keys, no spaces (spec 3.4)."""
    instructions = note_ai.PROMPT_FILE.read_bytes().decode("utf-8")
    return json.dumps({"max_tokens": MAX_TOKENS,
                       "messages": [{"content": payload, "role": "user"}],
                       "model": model,
                       "output_config": {"effort": EFFORT},
                       "system": instructions}, sort_keys=True, separators=(",", ":")).encode("ascii")


class _HTTPS(urllib.request.HTTPSHandler):
    """HTTPS with Python's default context (certificates checked) and a connection class that a
    test can replace."""

    def __init__(self, connection=http.client.HTTPSConnection):
        super().__init__(context=ssl.create_default_context())
        self._connection = connection

    def https_open(self, req):
        return self.do_open(self._connection, req, context=self._context)


def make_opener(connection=http.client.HTTPSConnection) -> urllib.request.OpenerDirector:
    """Only an HTTPS handler: no proxy handler (so no proxy from the environment), no redirect
    handler (so a redirect comes back as its own status and is never followed), no error handler
    (so every status comes back as a response), and no added headers."""
    opener = urllib.request.OpenerDirector()
    opener.add_handler(_HTTPS(connection))
    opener.addheaders = []
    return opener


@dataclass
class Sent:
    reason: str | None                       # a transport reason code, or None when a status came back
    status: int | None
    body: bytes | None = field(default=None, repr=False)
    seconds: float = 0.0


def send(body: bytes, key: str, opener) -> Sent:
    """One POST, no retry. Any error or Ctrl-C during it gives a reason code; its text is never shown."""
    t0 = time.monotonic()
    req = resp = None
    try:
        req = urllib.request.Request(ENDPOINT, data=body, method="POST")
        for name, value in headers(key):
            req.add_header(name, value)
        resp = opener.open(req, timeout=TIMEOUT_S)
        if resp is None:
            return Sent("no_network", None, seconds=time.monotonic() - t0)
        status = resp.status
        data = resp.read(MAX_BODY + 1)
        return Sent(None, status, data, time.monotonic() - t0)
    except KeyboardInterrupt:
        return Sent("interrupted", None, seconds=time.monotonic() - t0)
    except TimeoutError:
        return Sent("timeout", None, seconds=time.monotonic() - t0)
    except urllib.error.URLError as e:
        reason = "timeout" if isinstance(e.reason, TimeoutError) else "no_network"
        return Sent(reason, None, seconds=time.monotonic() - t0)
    except Exception:
        return Sent("no_network", None, seconds=time.monotonic() - t0)
    finally:
        req = None
        if resp is not None:
            try:
                resp.close()
            except Exception:
                pass


# ---------------------------------------------------------------- reading the reply (spec 3.7)

@dataclass
class Reply:
    reason: str | None                       # None: a text to check
    text: str | None = field(default=None, repr=False)
    input_tokens: int = 0
    output_tokens: int = 0
    stop_reason: str | None = None


def _error_message(body: bytes | None) -> str:
    """error.message of an error body, read only to match two phrases, then dropped."""
    try:
        if body is None or len(body) > MAX_BODY:
            return ""
        data = json.loads(body.decode("utf-8"))
        message = data["error"]["message"]
        return message if isinstance(message, str) else ""
    except Exception:
        return ""


def _count(usage, name: str) -> int:
    n = usage.get(name) if isinstance(usage, dict) else None
    return n if isinstance(n, int) and not isinstance(n, bool) and n >= 0 else 0


def read_reply(status: int, body: bytes | None) -> Reply:
    """M1 status, M2 body, M3 end, M4 text."""
    if status != 200:                                                          # M1
        if status == 400:
            message = _error_message(body)
            if "anthropic-workspace-id" in message:
                return Reply("key_needs_workspace")
            if "credit balance" in message:
                return Reply("credit_needed")
            return Reply("error_reply")
        return Reply(STATUS_REASONS.get(status, "error_reply"))
    if body is None or len(body) > MAX_BODY:                                   # M2
        return Reply("odd_reply")
    try:
        data = json.loads(body.decode("utf-8"))
    except (ValueError, RecursionError):
        return Reply("odd_reply")
    if not isinstance(data, dict) or data.get("type") != "message" or data.get("role") != "assistant":
        return Reply("odd_reply")
    usage = data.get("usage")
    tokens = {"input_tokens": _count(usage, "input_tokens"), "output_tokens": _count(usage, "output_tokens")}
    stop = data.get("stop_reason")
    stop = stop if isinstance(stop, str) else None
    if stop == "refusal":                                                      # M3
        return Reply("declined", stop_reason=stop, **tokens)
    if stop != "end_turn":
        return Reply("error_reply", stop_reason=stop, **tokens)
    content = data.get("content")
    if not isinstance(content, list):                                          # M4
        return Reply("odd_reply", stop_reason=stop, **tokens)
    texts = []
    for block in content:
        kind = block.get("type") if isinstance(block, dict) else None
        if kind in ("thinking", "redacted_thinking"):
            continue
        if kind != "text":
            return Reply("error_reply", stop_reason=stop, **tokens)
        if not isinstance(block.get("text"), str):
            return Reply("odd_reply", stop_reason=stop, **tokens)
        texts.append(block["text"])
    text = "".join(texts)
    if not text.strip():
        return Reply("empty_reply", stop_reason=stop, **tokens)
    return Reply(None, text, stop_reason=stop, **tokens)


def verdict(reply: Reply, bundle: dict) -> str:
    """"ok" or the reason code; the reply's text is checked and then dropped."""
    if reply.reason is not None:
        return reply.reason
    try:
        note_ai.check_reply(reply.text, bundle)
    except note_ai.AIFailure as e:
        return e.reason
    return "ok"


# ---------------------------------------------------------------- the made-up mornings

class StaleGolden(Exception):
    pass


class MissingGolden(Exception):
    """The golden file is not there or cannot be read. tools/make_note_wording_golden.py writes it."""


class SentThenFailed(Exception):
    """Something failed after the first request had gone out, so "nothing was sent" would be untrue.
    Both runs leave their sending part only by returning, by Ctrl-C or with this, whatever went wrong
    there. It carries no cause, so nothing of a reply travels with it."""


class ReportFailed(SentThenFailed):
    """The result could not be written (the terminal or a redirected file failed) after the requests
    had gone out."""


def _report(out, lines: list[str]) -> None:
    try:
        for line in lines:
            out(line)
    except Exception as error:               # a closed terminal gives a ValueError, not an OSError
        raise ReportFailed() from error


def golden() -> dict:
    try:
        text = GOLDEN.read_text(encoding="utf-8")
    except OSError as error:
        raise MissingGolden() from error
    return json.loads(text)


def sent_bundles(data: dict | None = None) -> list[tuple[dict, str]]:
    """(bundle, payload) for the 30 bundles the golden file marks "send", each checked against the
    Mac's rules: the same payload, a payload the guard accepts, and the same request body."""
    data = golden() if data is None else data
    out = []
    for entry in data["bundles"]:
        if not entry.get("send"):
            continue
        bundle = entry["bundle"]
        payload = note_facts.payload_text(bundle["facts"])
        note_facts.check_payload(payload)
        if payload != entry["payload"] or \
                request_body(payload, MODEL_PLACEHOLDER).decode("ascii") != entry["request_body"]:
            raise StaleGolden()
        out.append((bundle, payload))
    if len(out) != SEND_COUNT:
        raise StaleGolden()
    return out


def selftest_payload() -> str:
    return note_facts.payload_text(note_facts.SELFTEST_BUNDLE["facts"])


# ---------------------------------------------------------------- the two runs

def _summary(counts: Counter, n: int) -> list[str]:
    codes = ", ".join(f"{code} {counts[code]}" for code in sorted(counts))
    return [f"Reason codes: {codes or 'none'}", f"Accepted: {counts['ok']} of {n}"]


def run_api(model: str, price_in: float | None = None, price_out: float | None = None, *, opener=None,
            read_key=None, ask=None, out=print) -> int:
    read_key = getpass.getpass if read_key is None else read_key
    ask = input if ask is None else ask
    bundles = sent_bundles()
    bodies = [request_body(payload, model) for _, payload in bundles]
    missing_body = request_body(selftest_payload(), MISSING_MODEL)
    key = read_key("Anthropic key (not shown, not kept): ").strip()
    if not KEY_RE.fullmatch(key):
        key = None
        out("That does not look like a key (letters, digits, - and _ only, at least 20). Nothing was sent.")
        return 1
    # Assumed: no token holds less than one byte, and the JSON around the texts is more than the few
    # tokens the API adds around a message. So each request's bytes bound its input tokens.
    in_most = sum(len(b) for b in bodies) + len(missing_body)
    out_most = (len(bodies) + 1) * MAX_TOKENS
    out(f"This sends {len(bodies)} made-up mornings as the phone's exact request, then 1 request with a "
        f"made-up model id.")
    out(f"Largest possible use: {in_most} input tokens and {out_most} output tokens "
        f"(if no token holds less than one byte, and the API adds fewer tokens than the request's JSON "
        f"punctuation).")
    if price_in is not None and price_out is not None:
        out(f"At the prices you typed, at most ${(in_most * price_in + out_most * price_out) / 1_000_000:.4f}.")
    else:
        out("No prices were typed (--price-in, --price-out), so no amount in dollars is shown.")
    if ask("Type yes to send them: ").strip() != "yes":
        key = None
        out("Nothing was sent.")
        return 1
    opener = make_opener() if opener is None else opener
    counts, max_tokens, tokens_in, tokens_out, slowest = Counter(), 0, 0, 0, 0.0
    interrupted = failed = False
    sent = reply = None
    try:                                     # the sending part: requests go out from here on
        for (bundle, _), body in zip(bundles, bodies):
            sent = send(body, key, opener)
            slowest = max(slowest, sent.seconds)
            if sent.reason is not None:
                counts[sent.reason] += 1
                if sent.reason == "interrupted":
                    interrupted = True
                    break
                continue
            reply = read_reply(sent.status, sent.body)
            sent = None
            tokens_in += reply.input_tokens
            tokens_out += reply.output_tokens
            max_tokens += reply.stop_reason == "max_tokens"
            counts[verdict(reply, bundle)] += 1
            reply = None
        missing = "not sent (the run was interrupted)"
        if not interrupted:
            sent = send(missing_body, key, opener)
            if sent.reason is not None:
                if sent.reason == "interrupted":
                    interrupted = True
                missing = f"no status ({sent.reason})"
            else:
                missing = f"status {sent.status} ({read_reply(sent.status, sent.body).reason or 'answered'})"
        lines = ["Request: the phone's exact request (six headers, five fields).",
                 *_summary(counts, len(bodies)),
                 f"Ended on max_tokens: {max_tokens}",
                 f"Tokens: {tokens_in} input, {tokens_out} output",
                 f"Slowest request: {slowest:.1f} s",
                 f"Made-up model id: {missing}"]
    except Exception:                        # not Ctrl-C: main's "Nothing more was sent." is true for it
        failed = True
    key = sent = reply = None
    if failed:
        raise SentThenFailed()               # raised outside the handler, so that it carries no cause
    _report(out, lines)
    return 130 if interrupted else 0


def run_cli(model: str, *, ask=None, out=print, ask_claude=None) -> int:
    ask = input if ask is None else ask
    ask_claude = note_ai.ask if ask_claude is None else ask_claude
    if note_ai._model({"model": model}) is None:
        out("The Mac's note step does not accept that model id. Nothing was sent.")
        return 2
    bundles = sent_bundles()
    out(f"Indicative only: this sends {len(bundles)} made-up mornings through this Mac's Claude tool, which "
        f"adds its own details and settings, so it is not the phone's request. It uses your Claude plan.")
    if ask("Type yes to send them: ").strip() != "yes":
        out("Nothing was sent.")
        return 1
    counts, slowest = Counter(), 0.0
    failed, result = False, None
    try:                                     # the sending part: requests go out from here on
        for bundle, payload in bundles:
            result = ask_claude(bundle, payload, {"model": model}, time.monotonic(), False, lambda: None)
            counts[result.reason] += 1
            slowest = max(slowest, result.seconds)
        lines = ["Request: indicative (the Mac's Claude tool, not the phone's request).",
                 *_summary(counts, len(bundles)),
                 f"Slowest request: {slowest:.1f} s"]
    except Exception:                        # not Ctrl-C: main's "Nothing more was sent." is true for it
        failed = True
    result = None
    if failed:
        raise SentThenFailed()               # raised outside the handler, so that it carries no cause
    _report(out, lines)
    return 0


def _price(text: str) -> float:
    value = float(text)
    if not math.isfinite(value) or value < 0:
        raise argparse.ArgumentTypeError("a price is a number of dollars, 0 or more")
    return value


class _Parser(argparse.ArgumentParser):
    """argparse would print a wrong argument back, and a key typed there by mistake with it. This
    prints the usage and a fixed text instead, and exits with 2."""

    def error(self, message):
        self.refuse("unknown or wrong arguments; they are not shown, in case one is a key. "
                    "The key is never given on the command line.")

    def refuse(self, text: str):
        self.print_usage(sys.stderr)
        self.exit(2, f"{self.prog}: error: {text}\n")


def parse(argv=None) -> argparse.Namespace:
    ap = _Parser(description=__doc__.split("\n")[0])
    mode = ap.add_mutually_exclusive_group(required=True)
    mode.add_argument("--cli", action="store_true", help="through this Mac's Claude tool (indicative)")
    mode.add_argument("--api", action="store_true", help="the phone's exact request, with a key typed in")
    ap.add_argument("--model", required=True, metavar="MODEL_ID", help="the model id to try; there is no default")
    ap.add_argument("--price-in", type=_price, metavar="DOLLARS", help="dollars per million input tokens")
    ap.add_argument("--price-out", type=_price, metavar="DOLLARS", help="dollars per million output tokens")
    a = ap.parse_args(argv)
    if a.api and not PHONE_MODEL_RE.fullmatch(a.model):
        ap.refuse("--model with --api: a lowercase letter first, then lowercase letters, digits or '-', "
                  "2 to 31 in all (the phone's rule)")
    if a.cli and not note_ai._MODEL_RE.fullmatch(a.model):
        ap.refuse("--model: a letter or digit first, then letters, digits, '.', '_', '-', '[' or ']', "
                  "at most 64 in all")
    if (a.price_in is None) != (a.price_out is None):
        ap.refuse("--price-in and --price-out go together")
    return a


def main(argv=None) -> int:
    a = parse(argv)
    try:
        if a.cli:
            return run_cli(a.model)
        return run_api(a.model, a.price_in, a.price_out)
    except KeyboardInterrupt:
        print("Stopped: interrupted. Nothing more was sent.")
        return 130
    except ReportFailed:
        print("Stopped: the result could not be written. The requests had been sent.")
        return 1
    except SentThenFailed:
        print("Stopped: internal_error. Sending had already started.")
        return 1
    except MissingGolden:
        print(f"Stopped: {GOLDEN.name}, the file of made-up mornings, is missing or cannot be read "
              f"(run tools/make_note_wording_golden.py). Nothing was sent.")
        return 1
    except OSError:
        print("Stopped: could not read a local file. Nothing was sent.")
        return 1
    except (StaleGolden, ValueError, KeyError):
        print("Stopped: the made-up mornings do not match the Mac's rules (run tools/make_note_wording_golden.py). "
              "Nothing was sent.")
        return 1
    except Exception:
        print("Stopped: internal_error.")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
