"""tools/note_trial.py: the trial of Claude's wording on 30 made-up mornings. The network is always a
fake (a connection class that records the bytes it is given and answers from a list), so no test
opens a socket. The key below is made up and was never valid."""
import ast
import builtins
import http.client
import io
import json
import os
import re
import socket
import ssl
import sys
import urllib.request
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "tools"))

import note_ai  # noqa: E402
import note_trial as nt  # noqa: E402
from test_note_checks import good_reply  # noqa: E402

KEY = "made-up-test-key-" + "0123456789abcdef" * 3
MODEL = "model-id"                   # a lowercase stand-in that meets the phone's rule
SIX = ["x-api-key", "anthropic-version", "content-type", "accept", "accept-language", "user-agent"]


@pytest.fixture(autouse=True)
def no_sockets(monkeypatch):
    def refuse(*args, **kwargs):
        raise AssertionError("a test tried to open a socket")
    monkeypatch.setattr(socket, "socket", refuse)
    monkeypatch.setattr(socket, "create_connection", refuse)


class _Sock:
    def __init__(self, data: bytes):
        self.data = data

    def makefile(self, mode):
        return io.BytesIO(self.data)


class FakeConnection(http.client.HTTPSConnection):
    """Records each request's bytes; answers from `script`: (status, body, extra headers), an
    exception to raise when the answer is read, or ("on send", exception) to raise while sending."""
    script: list = []
    requests: list = []
    timeouts: list = []

    def __init__(self, host, **kwargs):
        super().__init__(host, **kwargs)
        type(self).requests.append({"host": host, "bytes": []})
        type(self).timeouts.append(kwargs.get("timeout"))
        self._item = type(self).script.pop(0)

    def connect(self):
        raise AssertionError("connect must not be called")

    def send(self, data):
        if isinstance(self._item, tuple) and self._item[0] == "on send":
            raise self._item[1]
        type(self).requests[-1]["bytes"].append(bytes(data))

    def getresponse(self):
        if isinstance(self._item, BaseException):
            raise self._item
        status, body, extra = self._item
        head = f"HTTP/1.1 {status} Status\r\nContent-Length: {len(body)}\r\n"
        head += "".join(f"{k}: {v}\r\n" for k, v in extra) + "\r\n"
        response = http.client.HTTPResponse(_Sock(head.encode("ascii") + body), method="POST")
        response.begin()
        return response


def fake(script) -> urllib.request.OpenerDirector:
    FakeConnection.script = list(script)
    FakeConnection.requests = []
    FakeConnection.timeouts = []
    return nt.make_opener(FakeConnection)


def parsed_requests():
    out = []
    for r in FakeConnection.requests:
        raw = b"".join(r["bytes"])
        head, _, body = raw.partition(b"\r\n\r\n")
        lines = head.decode("ascii").split("\r\n")
        headers = [tuple(part.strip() for part in ln.split(":", 1)) for ln in lines[1:]]
        out.append({"line": lines[0], "headers": headers, "body": body, "host": r["host"]})
    return out


def message(text="", stop="end_turn", content=None, usage=(1100, 90)) -> bytes:
    return json.dumps({"id": "msg_made_up", "type": "message", "role": "assistant",
                       "content": content if content is not None else [{"type": "text", "text": text}],
                       "stop_reason": stop, "usage": {"input_tokens": usage[0], "output_tokens": usage[1]}}).encode()


def good(bundle) -> tuple:
    return (200, message(good_reply(bundle["facts"])), [])


MISSING = (404, json.dumps({"type": "error", "error": {"type": "not_found_error",
                                                       "message": "model: made-up"}}).encode(), [])


def run(script, *, answer="yes", model=MODEL, prices=(None, None)):
    """run_api with the fake network; returns (exit code, opener)."""
    opener = fake(script)
    code = nt.run_api(model, *prices, opener=opener, read_key=lambda prompt: KEY, ask=lambda prompt: answer)
    return code


def bundles():
    return [b for b, _ in nt.sent_bundles()]


# ---------------------------------------------------------------- the command line

@pytest.mark.parametrize("argv", [["--api"], ["--cli"], ["--api", "--model"], []])
def test_without_a_model_it_stops_with_a_usage_message(argv, capsys):
    with pytest.raises(SystemExit) as e:
        nt.main(argv)
    assert e.value.code == 2
    err = capsys.readouterr().err
    assert err.startswith("usage:")


def test_a_model_id_the_mac_would_refuse_stops(capsys):
    for argv in (["--cli", "--model=has space"], ["--cli", "--model", ".x"], ["--cli", "--model", "a" * 65]):
        with pytest.raises(SystemExit) as e:
            nt.main(argv)
        assert e.value.code == 2
        err = capsys.readouterr().err
        assert err.startswith("usage:")
        assert "a letter or digit first, then letters, digits, '.', '_', '-', '[' or ']', at most 64 in all" in err
    assert nt.parse(["--cli", "--model", "MODEL_ID"]).model == "MODEL_ID"      # the Mac's rule allows capitals
    assert nt.parse(["--cli", "--model", "a" * 64]).model == "a" * 64
    with pytest.raises(SystemExit):
        nt.main(["--api", "--model", MODEL, "--price-in", "1"])
    assert "usage:" in capsys.readouterr().err


@pytest.mark.parametrize("model", ["MODEL_ID", "a" * 32, "1model", "a", "model_id", "model.id", "-model"])
def test_with_api_a_model_id_the_phone_would_refuse_stops(model, capsys):
    with pytest.raises(SystemExit) as e:
        nt.main(["--api", "--model=" + model])
    assert e.value.code == 2
    err = capsys.readouterr().err
    assert err.startswith("usage:")
    assert "a lowercase letter first, then lowercase letters, digits or '-', 2 to 31 in all (the phone's rule)" in err


def test_with_api_the_phone_rule_is_claude_note_valid_model():
    # The same rule as ClaudeNote.validModel in RingDiaryCore: 2 to 31, a lowercase letter first,
    # then lowercase letters, digits or '-'.
    assert nt.PHONE_MODEL_RE.pattern == r"[a-z][a-z0-9-]{1,30}"
    swift = (Path(__file__).resolve().parent.parent / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore"
             / "ClaudeNote.swift").read_text(encoding="utf-8")
    assert "(2...31).contains(scalars.count)" in swift
    for model in ("model-id", "ab", "a" * 31, "m0-9"):
        assert nt.parse(["--api", "--model", model]).model == model


@pytest.mark.parametrize("argv", [
    ["--api", "--model", MODEL, KEY],
    ["--api", "--model", MODEL, "--key", KEY],
    ["--api", "--model", MODEL, "--key=" + KEY],
    ["--api", "--model", MODEL, "--price-in", KEY, "--price-out", "1"],
    ["--api", "--model", KEY],
    ["--cli", "--model", KEY + "!"],
    ["--api", "--cli", "--model", MODEL, KEY],
    [KEY],
])
def test_a_wrong_argument_is_never_printed_back(argv, capsys):
    with pytest.raises(SystemExit) as e:
        nt.main(argv)
    assert e.value.code == 2
    out, err = capsys.readouterr()
    assert err.startswith("usage:")
    assert KEY not in out + err and KEY[:20] not in out + err


def test_no_default_model():
    assert nt.parse(["--api", "--model", MODEL]).model == MODEL
    source = (REPO / "tools" / "note_trial.py").read_text(encoding="utf-8")
    assert re.search(r'add_argument\("--model", required=True', source)
    assert "default=" not in source.split('add_argument("--model"', 1)[1].split("\n", 1)[0]


# ---------------------------------------------------------------- the request

def test_the_request_is_the_golden_body_with_the_six_headers_in_order(capsys):
    data = nt.golden()
    sent = [b for b in data["bundles"] if b["send"]]
    script = [good(b["bundle"]) for b in sent] + [MISSING]
    assert run(script) == 0
    requests = parsed_requests()
    assert len(requests) == 31
    for req, entry in zip(requests, sent):
        assert req["line"] == "POST /v1/messages HTTP/1.1"
        assert req["host"] == "api.anthropic.com"
        placeholder = f'"model":"{nt.MODEL_PLACEHOLDER}"'
        assert entry["request_body"].count(placeholder) == 1
        assert req["body"].decode("ascii") == entry["request_body"].replace(placeholder, f'"model":"{MODEL}"')
        names = [n.lower() for n, _ in req["headers"]]
        assert [n for n in names if n in SIX] == SIX
        values = dict((n.lower(), v) for n, v in req["headers"])
        assert [values[n] for n in SIX] == [KEY, "2026-10-21", "application/json", "application/json", "en",
                                            "ring-note"]
        # Only the transport's own headers besides the six; never Authorization or a beta header.
        assert set(names) == set(SIX) | {"host", "content-length", "accept-encoding", "connection"}
        assert len(names) == len(set(names))
        assert values["host"] == "api.anthropic.com"
        assert KEY.encode() not in req["body"]
    last = json.loads(requests[-1]["body"])
    assert last["model"] == nt.MISSING_MODEL
    assert set(FakeConnection.timeouts) == {25}
    assert capsys.readouterr().out.count("\n") > 5


def test_the_key_is_only_in_the_x_api_key_header():
    assert run([good(b) for b in bundles()] + [MISSING]) == 0
    for req in parsed_requests():
        holding = [n.lower() for n, v in req["headers"] if KEY in v]
        assert holding == ["x-api-key"]
        assert KEY.encode() not in req["body"] and KEY not in req["line"]


def test_opener_has_no_proxy_no_redirects_and_checks_certificates(monkeypatch):
    monkeypatch.setenv("HTTPS_PROXY", "http://proxy.invalid:1")
    monkeypatch.setenv("https_proxy", "http://proxy.invalid:1")
    opener = nt.make_opener()
    kinds = [type(h) for h in opener.handlers]
    assert kinds == [nt._HTTPS]
    assert not any(isinstance(h, (urllib.request.ProxyHandler, urllib.request.HTTPRedirectHandler,
                                  urllib.request.HTTPErrorProcessor)) for h in opener.handlers)
    context = opener.handlers[0]._context
    assert context.verify_mode == ssl.CERT_REQUIRED and context.check_hostname
    assert opener.addheaders == []
    assert run([good(b) for b in bundles()] + [MISSING]) == 0
    assert {r["host"] for r in parsed_requests()} == {"api.anthropic.com"}


def test_a_redirect_is_not_followed(capsys):
    redirect = (302, b"", [("Location", "https://example.invalid/v1/messages")])
    assert run([redirect] * 30 + [redirect]) == 0
    assert len(FakeConnection.requests) == 31                     # one connection per request, none to follow
    out = capsys.readouterr().out
    assert "Reason codes: error_reply 30" in out
    assert "example.invalid" not in out and KEY not in out


# ---------------------------------------------------------------- spec 3.7, row by row

WORKSPACE = ("This API key is not scoped to a workspace, so this request must include the anthropic-workspace-id "
             "header with the ID of the workspace to use.")


def error(status, message="made up"):
    return json.dumps({"type": "error", "error": {"type": "made_up_error", "message": message}}).encode()


ROWS = [
    (400, error(400, WORKSPACE), "key_needs_workspace"),
    (400, error(400, "Your credit balance is too low to access the API."), "credit_needed"),
    (400, error(400, "messages: made up"), "error_reply"),
    (400, b"not json", "error_reply"),
    (401, error(401), "key_rejected"),
    (402, error(402), "credit_needed"),
    (403, error(403), "key_refused"),
    (404, error(404), "model_unavailable"),
    (429, error(429), "usage_limit"),
    (500, error(500), "service_busy"),
    (503, b"", "service_busy"),
    (529, error(529), "service_busy"),
    (502, error(502), "error_reply"),
    (413, error(413), "error_reply"),
    (302, b"", "error_reply"),
    (200, b"not json", "odd_reply"),
    (200, b"[]", "odd_reply"),
    (200, b"\xff\xfe", "odd_reply"),
    (200, message("x") + b" " * (64 * 1024), "odd_reply"),
    (200, message("x").ljust(64 * 1024), None),                       # M2: exactly 65,536 bytes pass
    (200, message("x").ljust(64 * 1024 + 1), "odd_reply"),            # one byte more is odd_reply
    (200, json.dumps({"type": "error", "role": "assistant"}).encode(), "odd_reply"),
    (200, json.dumps({"type": "message", "role": "user"}).encode(), "odd_reply"),
    (200, message("x", stop="refusal"), "declined"),
    (200, message("x", stop="max_tokens"), "error_reply"),
    (200, message("x", stop="pause_turn"), "error_reply"),
    (200, message("x", stop=None), "error_reply"),
    (200, message(content=[{"type": "tool_use", "id": "t", "name": "n", "input": {}}]), "error_reply"),
    (200, message(content={"type": "text"}), "odd_reply"),
    (200, message(content=[{"type": "text", "text": 7}]), "odd_reply"),
    (200, message(content=[]), "empty_reply"),
    (200, message("  \n "), "empty_reply"),
    (200, message(content=[{"type": "thinking", "thinking": "made up"}, {"type": "text", "text": " "}]), "empty_reply"),
]


@pytest.mark.parametrize("status, body, reason", ROWS)
def test_each_status_and_body_row_maps_to_its_reason(status, body, reason):
    assert nt.read_reply(status, body).reason == reason


def test_the_two_body_limit_rows_are_on_the_limit():
    assert len(message("x").ljust(64 * 1024)) == 65536 and nt.MAX_BODY == 65536
    assert nt.read_reply(200, message("x").ljust(65536)).text == "x"


@pytest.mark.parametrize("size, reason, text", [(65537, "odd_reply", None), (65536, None, "x")])
def test_send_reads_one_byte_past_the_limit(size, reason, text):
    sent = nt.send(b"{}", KEY, fake([(200, message("x").ljust(size), [])]))
    assert (sent.reason, sent.status) == (None, 200)
    reply = nt.read_reply(sent.status, sent.body)
    assert (reply.reason, reply.text) == (reason, text)


def test_thinking_blocks_are_skipped_and_text_blocks_joined():
    content = [{"type": "thinking", "thinking": "made up", "signature": "s"}, {"type": "redacted_thinking", "data": "d"},
               {"type": "text", "text": "Your ring's sleep record "}, {"type": "text", "text": "last night was {x}."}]
    reply = nt.read_reply(200, message(content=content, usage=(1200, 333)))
    assert reply.reason is None and reply.text == "Your ring's sleep record last night was {x}."
    assert (reply.input_tokens, reply.output_tokens, reply.stop_reason) == (1200, 333, "end_turn")
    assert "Your ring" not in repr(reply)


@pytest.mark.parametrize("item, reason", [
    (TimeoutError(), "timeout"),
    (("on send", TimeoutError()), "timeout"),
    (("on send", ConnectionRefusedError()), "no_network"),
    (("on send", ssl.SSLCertVerificationError("made up")), "no_network"),
    (http.client.RemoteDisconnected("made up"), "no_network"),
    (ValueError("an error text holding " + KEY), "no_network"),
    (KeyboardInterrupt(), "interrupted"),
])
def test_each_transport_row_maps_to_its_reason(item, reason):
    sent = nt.send(b"{}", KEY, fake([item]))
    assert (sent.reason, sent.status) == (reason, None)
    assert KEY not in repr(sent)


def test_the_full_run_counts_reasons_tokens_and_the_gate_numbers(capsys):
    b = bundles()
    script = [good(x) for x in b[:27]]
    script += [(200, message(good_reply(b[27]["facts"]), stop="max_tokens"), [])]
    script += [(200, message("Your ring's sleep record last night was {night_length}, MARKER poor night."), [])]
    script += [(429, error(429), [])]
    script += [MISSING]
    assert run(script) == 0
    out = capsys.readouterr().out
    lines = out.splitlines()
    assert "Reason codes: check_judgement 1, error_reply 1, ok 27, usage_limit 1" in lines
    assert "Accepted: 27 of 30" in lines
    assert "Ended on max_tokens: 1" in lines
    assert "Tokens: 31900 input, 2610 output" in lines       # 29 replies with usage (1100, 90)
    assert any(re.fullmatch(r"Slowest request: \d+\.\d s", ln) for ln in lines)
    assert "Made-up model id: status 404 (model_unavailable)" in lines
    assert "MARKER" not in out and "sleep record last night" not in out
    for word in ("6h", "steps", "{night_length}"):
        assert word not in out


def test_the_most_it_can_cost_is_printed_before_anything_is_sent(capsys):
    assert run([], answer="no", prices=(2.0, 10.0)) == 1
    out = capsys.readouterr().out
    body_bytes = sum(len(nt.request_body(p, MODEL)) for _, p in nt.sent_bundles())
    most_in = body_bytes + len(nt.request_body(nt.selftest_payload(), nt.MISSING_MODEL))
    assert f"Largest possible use: {most_in} input tokens and {31 * 2048} output tokens " in out
    assert f"at most ${(most_in * 2.0 + 31 * 2048 * 10.0) / 1_000_000:.4f}" in out
    assert "Nothing was sent." in out
    assert run([], answer="no") == 1
    assert "no amount in dollars" in capsys.readouterr().out


@pytest.mark.parametrize("answer", ["no", "", "y", "YES", "yes please"])
def test_without_typing_yes_nothing_is_sent(answer, capsys):
    assert run([], answer=answer) == 1
    assert FakeConnection.requests == []
    assert "Nothing was sent." in capsys.readouterr().out


def test_a_key_that_does_not_look_like_a_key_sends_nothing(capsys):
    for bad in ["", "short", KEY[:10] + " " + KEY[10:], KEY + "\n" + KEY, "k\u00e9y" * 10]:
        opener = fake([])
        assert nt.run_api(MODEL, opener=opener, read_key=lambda prompt: bad, ask=lambda prompt: "yes") == 1
        assert FakeConnection.requests == []
        out = capsys.readouterr().out
        assert "Nothing was sent." in out and (not bad or bad not in out)


# ---------------------------------------------------------------- the key and the disk

PATHS = {
    "success": lambda b: [good(x) for x in b] + [MISSING],
    "each error status": lambda b: [(s, error(s, KEY), []) for s in (400, 401, 402, 403, 404, 429, 500, 503, 529)]
    * 4 + [MISSING],
    "a timeout": lambda b: [TimeoutError()] * 31,
    "a redirect": lambda b: [(302, b"", [("Location", "https://example.invalid/?k=" + KEY)])] * 31,
    "ctrl-c": lambda b: [good(b[0]), KeyboardInterrupt()],
    "a malformed body": lambda b: [(200, b'{"type": "message", "role": "assistant", "content": [' + KEY.encode(), [])]
    * 31,
    "an error text with the key": lambda b: [ValueError(KEY)] * 31,
}


@pytest.mark.parametrize("path", sorted(PATHS))
def test_the_key_appears_in_no_output(path, capsys):
    code = run(PATHS[path](bundles()))
    out, err = capsys.readouterr()
    assert code in (0, 130)
    assert KEY not in out and KEY not in err
    assert KEY[:20] not in out + err
    if path == "ctrl-c":
        assert "interrupted 1" in out and len(FakeConnection.requests) == 2


def test_main_keeps_the_key_out_of_every_message(monkeypatch, capsys):
    monkeypatch.setattr(nt.getpass, "getpass", lambda prompt="": KEY)
    opener = fake([ValueError(KEY)] * 31)
    monkeypatch.setattr(nt, "make_opener", lambda: opener)
    monkeypatch.setattr(builtins, "input", lambda prompt="": "yes")
    assert nt.main(["--api", "--model", MODEL]) == 0
    monkeypatch.setattr(nt, "run_api", lambda *a, **k: (_ for _ in ()).throw(RuntimeError(KEY)))
    assert nt.main(["--api", "--model", MODEL]) == 1
    monkeypatch.setattr(nt, "run_api", lambda *a, **k: (_ for _ in ()).throw(KeyboardInterrupt()))
    assert nt.main(["--api", "--model", MODEL]) == 130
    out, err = capsys.readouterr()
    assert KEY not in out + err
    assert "Stopped: internal_error." in out and "Stopped: interrupted." in out


def test_nothing_is_written_to_disk(monkeypatch, tmp_path):
    writes = []
    real_open, real_os_open = builtins.open, os.open

    def watched_open(file, mode="r", *args, **kwargs):
        if any(c in mode for c in "wax+"):
            writes.append(str(file))
        return real_open(file, mode, *args, **kwargs)

    def watched_os_open(path, flags, *args, **kwargs):
        if flags & (os.O_WRONLY | os.O_RDWR | os.O_CREAT):
            writes.append(str(path))
        return real_os_open(path, flags, *args, **kwargs)

    monkeypatch.setattr(builtins, "open", watched_open)
    monkeypatch.setattr(os, "open", watched_os_open)
    monkeypatch.chdir(tmp_path)
    assert run([good(b) for b in bundles()] + [MISSING]) == 0
    assert writes == []
    assert list(tmp_path.iterdir()) == []


def test_note_trial_never_keeps_the_key():
    source = (REPO / "tools" / "note_trial.py").read_text(encoding="utf-8")
    tree = ast.parse(source)
    names = {n.id for n in ast.walk(tree) if isinstance(n, ast.Name)}
    attrs = {n.attr for n in ast.walk(tree) if isinstance(n, ast.Attribute)}
    imported = {a.name for n in ast.walk(tree) if isinstance(n, (ast.Import, ast.ImportFrom)) for a in n.names}
    imported |= {n.module for n in ast.walk(tree) if isinstance(n, ast.ImportFrom)}
    assert "getpass" in attrs and "getpass" in imported              # the key is read with getpass only
    assert "environ" not in names | attrs and "getenv" not in attrs and "argv" not in attrs
    calls = [n for n in ast.walk(tree) if isinstance(n, ast.Call)]
    called_names = {c.func.id for c in calls if isinstance(c.func, ast.Name)}
    called_attrs = {c.func.attr for c in calls if isinstance(c.func, ast.Attribute)}
    assert "open" not in called_names                                 # the only open() is opener.open(request)
    assert {c.func.value.id for c in calls if isinstance(c.func, ast.Attribute) and c.func.attr == "open"} == {"opener"}
    assert not {"write", "write_text", "write_bytes", "mkdir", "touch", "dump", "rename", "replace"} & called_attrs
    assert not {"logging", "tempfile", "pickle", "shelve", "os"} & imported
    # Only fixed sentences and counts are printed: never a key, a reply, a body or an error.
    for c in calls:
        if isinstance(c.func, ast.Name) and c.func.id in ("print", "out"):
            for n in ast.walk(c):
                assert not (isinstance(n, ast.Name) and n.id in {"key", "reply", "text", "body", "data", "e", "sent",
                                                                  "req", "resp", "message", "result"}), ast.unparse(c)
                assert not (isinstance(n, ast.Attribute) and n.attr in {"text", "body", "args"}), ast.unparse(c)
    # No default model: --model is required and has no default.
    model = next(c for c in calls if isinstance(c.func, ast.Attribute) and c.func.attr == "add_argument"
                 and c.args and isinstance(c.args[0], ast.Constant) and c.args[0].value == "--model")
    keywords = {k.arg: k.value for k in model.keywords}
    assert isinstance(keywords["required"], ast.Constant) and keywords["required"].value is True
    assert "default" not in keywords
    # The key cannot come from the command line: parse() gives exactly these options, and main never
    # hands run_api a read_key (or any **keywords), so run_api reads the key with getpass.
    assert set(vars(nt.parse(["--api", "--model", MODEL]))) == {"cli", "api", "model", "price_in", "price_out"}
    main = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "main")
    to_run_api = [c for c in ast.walk(main) if isinstance(c, ast.Call) and isinstance(c.func, ast.Name)
                  and c.func.id == "run_api"]
    assert to_run_api and all(k.arg not in ("read_key", None) for c in to_run_api for k in c.keywords)
    assert all(not isinstance(a, ast.Starred) for c in to_run_api for a in c.args)


# ---------------------------------------------------------------- the indicative run through the Mac's tool

def test_cli_mode_is_labelled_indicative_and_needs_yes(capsys):
    calls = []

    def ask_claude(bundle, payload, settings, started, terminal_ok_recent, on_send):
        calls.append((payload, settings))
        ok = len(calls) % 10 != 0
        return note_ai.AIResult(reason="ok" if ok else "check_words", text="MARKER reply text" if ok else None,
                                sent=True, seconds=1.5, auth_method=None)

    assert nt.run_cli(MODEL, ask=lambda prompt: "no", ask_claude=ask_claude) == 1
    assert calls == []
    assert nt.run_cli(MODEL, ask=lambda prompt: "yes", ask_claude=ask_claude) == 0
    assert len(calls) == 30 and all(s == {"model": MODEL} for _, s in calls)
    assert [p for p, _ in calls] == [p for _, p in nt.sent_bundles()]
    out = capsys.readouterr().out
    assert "Indicative only" in out and "Request: indicative" in out
    assert "Reason codes: check_words 3, ok 27" in out and "Accepted: 27 of 30" in out
    assert "Tokens" not in out
    assert "MARKER" not in out and "reply text" not in out


def test_ctrl_c_on_missing_model_request_returns_130(capsys):
    script = [good(b) for b in bundles()] + [KeyboardInterrupt()]
    assert run(script) == 130
    out = capsys.readouterr().out
    assert "Made-up model id: no status (interrupted)" in out


def test_a_result_that_cannot_be_written_never_says_nothing_was_sent(capsys):
    # The 31 requests have gone out when the result is written: a failing write then must not end as "could not
    # read a local file. Nothing was sent."
    def out(line):
        if line.startswith("Request:"):
            raise BrokenPipeError()

    script = [good(b) for b in bundles()] + [MISSING]
    with pytest.raises(nt.ReportFailed):
        nt.run_api(MODEL, opener=fake(script), read_key=lambda prompt: KEY, ask=lambda prompt: "yes", out=out)
    assert len(FakeConnection.requests) == 31

    def ask_claude(bundle, payload, settings, started, verbose, tick):
        return note_ai.AIResult(reason="ok", text="text", sent=True, seconds=1.0, auth_method=None)

    with pytest.raises(nt.ReportFailed):
        nt.run_cli(MODEL, ask=lambda prompt: "yes", out=out, ask_claude=ask_claude)


def test_main_says_the_requests_had_been_sent_when_the_result_cannot_be_written(monkeypatch, capsys):
    monkeypatch.setattr(nt, "run_api", lambda *a, **k: (_ for _ in ()).throw(nt.ReportFailed()))
    assert nt.main(["--api", "--model", MODEL]) == 1
    out = capsys.readouterr().out
    assert out == "Stopped: the result could not be written. The requests had been sent.\n"


def test_main_distinguishes_oserror_from_stale_golden(monkeypatch, capsys):
    monkeypatch.setattr(nt, "run_api", lambda *a, **k: (_ for _ in ()).throw(OSError("disk full")))
    assert nt.main(["--api", "--model", MODEL]) == 1
    out = capsys.readouterr().out
    assert "could not read a local file" in out
    assert "make_note_wording_golden.py" not in out


# ---------------------------------------------------------------- the last line of a stopped run is true

class Terminal(io.StringIO):
    """Standard output that fails once: on the first text that starts with `fail_on`."""

    def __init__(self, fail_on=None, error=BrokenPipeError):
        super().__init__()
        self.fail_on, self.error = fail_on, error

    def write(self, text):
        if self.fail_on is not None and text.startswith(self.fail_on):
            self.fail_on = None
            raise self.error()
        return super().write(text)


def run_main(mode, script=(), *, terminal=None, step=None):
    """main() as the person runs it, with the fake network (--api) or a stand-in for the Mac's note step
    (--cli), a made-up key and a typed yes. Returns (exit code, all it printed, how many requests went out)."""
    opener = fake(script)
    asked = []

    def ask_claude(bundle, payload, settings, started, terminal_ok_recent, on_send):
        asked.append(payload)
        if step is not None:
            step(len(asked))
        return note_ai.AIResult(reason="ok", text="text", sent=True, seconds=1.0, auth_method=None)

    terminal = Terminal() if terminal is None else terminal
    with pytest.MonkeyPatch.context() as patch:
        patch.setattr(nt.getpass, "getpass", lambda prompt="": KEY)
        patch.setattr(nt, "make_opener", lambda: opener)
        patch.setattr(builtins, "input", lambda prompt="": "yes")
        patch.setattr(note_ai, "ask", ask_claude)
        patch.setattr(sys, "stdout", terminal)
        code = nt.main([mode, "--model", MODEL])
    return code, terminal.getvalue(), len(asked) if mode == "--cli" else len(FakeConnection.requests)


@pytest.mark.parametrize("mode", ["--api", "--cli"])
def test_a_missing_or_stale_golden_file_names_the_fix_and_nothing_is_sent(mode, monkeypatch, tmp_path):
    stale = nt.golden()
    next(e for e in stale["bundles"] if e["send"])["payload"] += "x"
    (tmp_path / "stale.json").write_text(json.dumps(stale), encoding="utf-8")
    (tmp_path / "not-json.json").write_text("not json", encoding="utf-8")
    (tmp_path / "folder.json").mkdir()
    fix = " (run tools/make_note_wording_golden.py). Nothing was sent.\n"
    unreadable = ", the file of made-up mornings, is missing or cannot be read"
    mismatch = "Stopped: the made-up mornings do not match the Mac's rules"
    for name, start in [("absent.json", "Stopped: absent.json" + unreadable),
                        ("folder.json", "Stopped: folder.json" + unreadable),
                        ("stale.json", mismatch), ("not-json.json", mismatch)]:
        monkeypatch.setattr(nt, "GOLDEN", tmp_path / name)
        assert run_main(mode) == (1, start + fix, 0), name


@pytest.mark.parametrize("mode, requests", [("--api", 31), ("--cli", 30)])
@pytest.mark.parametrize("error", [BrokenPipeError, OSError, ValueError])
def test_through_main_a_result_that_cannot_be_written_ends_with_a_true_line(mode, requests, error):
    # The terminal fails on the first line of the result, after every request has gone out. A closed
    # terminal gives a ValueError, which main reads as a stale golden file when it comes from anywhere else.
    script = [good(b) for b in bundles()] + [MISSING]
    code, said, sent = run_main(mode, script, terminal=Terminal("Request:", error))
    assert (code, sent) == (1, requests)
    assert said.splitlines()[-1] == "Stopped: the result could not be written. The requests had been sent."
    assert "Nothing was sent" not in said and "Reason codes" not in said


@pytest.mark.parametrize("error", [OSError("made up"), ValueError("made up"), KeyError("made up"),
                                   RuntimeError("made up")])
def test_whatever_fails_after_the_first_request_main_never_says_nothing_was_sent(error, monkeypatch):
    # Each of these, raised before anything is sent, has its own last line, and three of those end with
    # "Nothing was sent.". Raised in the sending part, that would be untrue.
    last = "Stopped: internal_error. Sending had already started."
    checked = []

    def failing_verdict(reply, bundle):
        checked.append(bundle)
        if len(checked) == 2:
            raise error
        return "ok"

    monkeypatch.setattr(nt, "verdict", failing_verdict)
    code, said, sent = run_main("--api", [good(b) for b in bundles()] + [MISSING])
    assert (code, sent, said.splitlines()[-1]) == (1, 2, last)        # and nothing more went out
    assert "Nothing was sent" not in said and "made up" not in said and KEY not in said

    def failing_step(n):
        if n == 3:
            raise error

    code, said, sent = run_main("--cli", step=failing_step)
    assert (code, sent, said.splitlines()[-1]) == (1, 3, last)
    assert "Nothing was sent" not in said and "made up" not in said
    # The failure leaves the run with nothing attached: no cause that could hold a reply's text.
    with pytest.raises(nt.SentThenFailed) as e:
        nt.run_cli(MODEL, ask=lambda prompt: "yes", out=lambda line: None,
                   ask_claude=lambda *a: (_ for _ in ()).throw(error))
    assert type(e.value) is nt.SentThenFailed and e.value.args == ()
    assert e.value.__cause__ is None and e.value.__context__ is None
    # The same for the run that uses the network: the reply check fails on the first reply.
    monkeypatch.setattr(nt, "verdict", lambda reply, bundle: (_ for _ in ()).throw(error))
    with pytest.raises(nt.SentThenFailed) as e:
        nt.run_api(MODEL, opener=fake([good(b) for b in bundles()] + [MISSING]), read_key=lambda prompt: KEY,
                   ask=lambda prompt: "yes", out=lambda line: None)
    assert type(e.value) is nt.SentThenFailed and e.value.args == ()
    assert e.value.__cause__ is None and e.value.__context__ is None


def test_a_golden_bundle_the_checks_cannot_read_stops_with_a_true_line(monkeypatch, tmp_path):
    # No stand-in here: a golden file whose first bundle has lost its values passes the checks made before
    # sending, and the Mac's reply check fails on it once the first reply is in.
    data = nt.golden()
    del next(e for e in data["bundles"] if e["send"])["bundle"]["values"]
    (tmp_path / "golden.json").write_text(json.dumps(data), encoding="utf-8")
    monkeypatch.setattr(nt, "GOLDEN", tmp_path / "golden.json")
    code, said, sent = run_main("--api", [good(b) for b in bundles()] + [MISSING])
    assert (code, sent) == (1, 1)
    assert said.splitlines()[-1] == "Stopped: internal_error. Sending had already started."
    assert "Nothing was sent" not in said
