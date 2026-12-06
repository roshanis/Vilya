"""The phone's morning note wording rules (ios/RingKit/Sources/RingScores/NoteWording.swift) and their
golden file (ios/RingKit/Tests/RingScoresTests/Golden/note_wording.json): the file is what
tools/make_note_wording_golden.py writes now, its request bodies are what tools/note_trial.py sends,
and the Swift source holds the Mac's prompt, word lists, limits, patterns and reason codes.
All data here is made up."""
import ast
import inspect
import json
import re
import sys
import textwrap
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "tools"))

import make_note_wording_golden as gen  # noqa: E402
import note_ai  # noqa: E402
import note_facts  # noqa: E402
import note_trial  # noqa: E402

SWIFT = REPO / "ios" / "RingKit" / "Sources" / "RingScores" / "NoteWording.swift"
CODES = {"declined", "check_layout", "check_charset", "check_length", "check_placeholder", "check_phrase",
         "check_binding", "check_number", "check_meta", "check_medical", "check_judgement", "check_advice",
         "check_feeling", "check_words", "check_final"}


def golden() -> dict:
    return json.loads(gen.OUT.read_text(encoding="utf-8"))


def swift() -> str:
    return SWIFT.read_text(encoding="utf-8")


# ---------------------------------------------------------------- the golden file

def test_golden_file_is_up_to_date_and_the_generator_repeats_itself():
    text = gen.make()
    assert gen.OUT.read_text(encoding="utf-8") == text, "run tools/make_note_wording_golden.py"
    assert gen.make() == text


def test_thirty_made_up_mornings_are_marked_to_send():
    data = golden()
    sent = [b for b in data["bundles"] if b["send"]]
    assert len(sent) == 30
    for b in sent:
        facts = b["bundle"]["facts"]
        assert facts["last_night"] == "recorded" and facts["body_signals"] is False
        assert b["payload_ok"] and b["payload"] == note_facts.payload_text(facts)
        note_facts.check_payload(b["payload"])
    assert data["bundles"][0]["name"] == "self-test"
    assert data["bundles"][0]["bundle"] == note_facts.SELFTEST_BUNDLE


def test_request_body_equals_what_note_trial_builds():
    data = golden()
    bodies = [b for b in data["bundles"] if "request_body" in b]
    assert len(bodies) == 31                                   # the 30 and the self-test bundle
    for b in bodies:
        built = note_trial.request_body(b["payload"], data["model_placeholder"])
        assert built.decode("ascii") == b["request_body"], b["name"]
        parsed = json.loads(built)
        assert list(parsed) == ["max_tokens", "messages", "model", "output_config", "system"]
        assert parsed["max_tokens"] == 2048 and parsed["output_config"] == {"effort": "low"}
        assert parsed["messages"] == [{"content": b["payload"], "role": "user"}]
        assert parsed["system"] == note_ai.PROMPT_FILE.read_text(encoding="utf-8")
        assert b" " not in built.replace(b"\\n", b"").split(b'"content":')[0]   # no spaces between fields
        for word in ("temperature", "top_p", "top_k", "thinking", "tools", "metadata", "stream"):
            assert f'"{word}"' not in b["request_body"]
    assert note_trial.sent_bundles(data) and len(note_trial.sent_bundles(data)) == 30


def test_every_reason_code_has_a_failing_reply_and_some_replies_pass():
    data = golden()
    codes = {r["code"] for r in data["replies"] if "code" in r}
    assert codes == CODES
    assert sum(1 for r in data["replies"] if "final" in r) > 100
    sources = data["reply_sources"]
    for needed in ("tests/test_note_checks.py::test_evil_reply_grid", "tests/test_note_checks.py::test_medical_words",
                   "COACH-SPEC 5.7 (a)", "COACH-SPEC test 22", "added: 481 characters"):
        assert needed in sources, needed


def test_every_reply_fixture_of_the_mac_tests_is_in_the_golden():
    data = golden()
    have = {(r["raw"], json.dumps(data["reply_bundles"][r["bundle"]], sort_keys=True)) for r in data["replies"]}
    calls = gen.fixture_replies()
    assert len(calls) > 6000
    for _src, raw, bundle, _verdict in calls:
        assert (raw, json.dumps(bundle, sort_keys=True)) in have


def test_every_regular_expression_has_a_match_and_a_near_miss():
    data = golden()
    names = {g["name"] for g in data["regex_cases"]}
    assert {code for code, _ in note_ai._RESIDUE_CHECKS} <= names
    assert {n for n in vars(note_ai) if n.endswith(("_RE", "_WORDS", "_NIGHT", "_WENT", "_RECORD", "_ORDER",
                                                     "_WORD", "_RING", "_YESTERDAY"))
            and isinstance(getattr(note_ai, n), re.Pattern)} - {"_MODEL_RE", "_AUTH_METHOD_RE", "_NETWORK_RE",
                                                                 "_MODEL_BAD_RE"} <= names
    for g in data["regex_cases"]:
        results = [r for _, r in g["cases"]]
        assert any(r is True or (isinstance(r, list) and r) for r in results), g["name"]
        assert any(r is False or r == [] for r in results), g["name"]
        for text, _ in g["cases"]:
            assert text == "" or g["name"] == "_CHARSET_RE" or note_ai._CHARSET_RE.fullmatch(text), (g["name"], text)


# ---------------------------------------------------------------- the Swift source

def swift_instructions(text: str) -> str:
    m = re.search(r'\n    public static let instructions = """\n(.*?)\n"""\n', text, re.S)
    assert m, "the instructions literal was not found"
    body = m.group(1)
    assert "\\(" not in body and '"""' not in body
    value = re.sub(r"\\u\{([0-9A-Fa-f]{1,8})\}", lambda e: chr(int(e.group(1), 16)), body)
    assert "\\" not in value
    return value


def test_phone_prompt_is_the_mac_prompt():
    assert swift_instructions(swift()) == note_ai.PROMPT_FILE.read_bytes().decode("utf-8")
    assert f'header = "{note_facts.HEADER}"' in swift()
    assert f'instruction = "{note_facts.INSTRUCTION}"' in swift()
    assert f"payloadMax = {note_facts.PAYLOAD_MAX}\n" in swift()


def _alternatives(pattern: str) -> str:
    return pattern[pattern.index("(?:") + 3:pattern.rindex(")(?!")]


def swift_residue_lists(text: str) -> list[tuple[str, str]]:
    block = text[text.index("static let residueLists"):]
    block = block[:block.index("\n        ]\n")]
    parts = re.split(r'\("(check_[a-z]+)",', block)[1:]
    out = []
    for code, body in zip(parts[::2], parts[1::2]):
        words = "".join(re.findall(r'#"(.*?)"#', body))
        out.append((code, re.sub(r"\[([a-z])\]", r"\1", words)))      # [s] is s (see the Swift comment)
    return out


def swift_set(text: str, name: str) -> set[str]:
    block = text[text.index(f"static let {name}: Set<String> = ["):]
    return set(re.findall(r'"([a-z\']+)"', block[:block.index("]")]))


def test_swift_word_lists_equal_the_macs():
    text = swift()
    assert swift_residue_lists(text) == [(code, _alternatives(p.pattern)) for code, p in note_ai._RESIDUE_CHECKS]
    assert swift_set(text, "allowedWords") == note_ai.ALLOWED_WORDS
    assert swift_set(text, "endingWords") == note_ai._ENDING_WORDS
    assert swift_set(text, "questionStart") == note_ai._QUESTION_START
    assert swift_set(text, "leadingJoiners") == note_ai._LEADING_JOINERS
    assert swift_set(text, "suggestionExtra") == note_ai._SUGGESTION_EXTRA


def test_each_word_of_the_swift_check_12_list_has_one_letter_in_brackets():
    text = swift()
    block = text[text.index('("check_medical",'):text.index('("check_judgement",')]
    words = "".join(re.findall(r'#"(.*?)"#', block)).split("|")
    assert len(words) == len(_alternatives(dict(note_ai._RESIDUE_CHECKS)["check_medical"].pattern).split("|"))
    for word in words:
        assert len(re.findall(r"\[[a-z]\]", word)) == 1, word


def test_swift_limits_equal_the_macs():
    text = swift()
    shape = inspect.getsource(note_ai._check_shape)
    lo, hi = map(int, re.search(r"if not (\d+) <= len\(text\) <= (\d+):", shape).groups())
    words = int(re.search(r"if len\(words\) > (\d+):", shape).group(1))
    s_lo, s_hi = map(int, re.search(r"if not (\d+) <= len\(sentences\) <= (\d+):", shape).groups())
    w_lo, w_hi = map(int, re.search(r"if not (\d+) <= len\(count\(s\)\) <= (\d+):", shape).groups())
    final = int(re.search(r"if len\(final\) > (\d+)", inspect.getsource(note_ai.check_reply)).group(1))
    assert s_lo == 1
    assert f"static let minLength = {lo}, maxLength = {hi}, maxWords = {words}, maxSentences = {s_hi}\n" in text
    assert f"static let sentenceWords = {w_lo}...{w_hi}\n" in text
    assert f"static let finalMax = {final}\n" in text


def _swift_pattern(text: str, name: str) -> tuple[str, bool]:
    """(the pattern, whether it is made with ignoreCase: true)."""
    m = re.search(r"static let " + name + r" = PyRe\((.*?)(,\s*ignoreCase: true)?\)\n", text, re.S)
    assert m, name
    return "".join(re.findall(r'#"(.*?)"#', m.group(1))), m.group(2) is not None


def test_swift_patterns_equal_the_macs():
    text = swift()
    for name, p, swift_form in [("word", note_ai._WORD_RE, None), ("placeholder", note_ai._PLACEHOLDER_RE, None),
                                ("anyBraces", note_ai._ANY_BRACES_RE, (r"[^\{\}]", "[^{}]")),
                                ("questionOrder", note_ai._QUESTION_ORDER, None),
                                ("repeatedWord", note_ai._REPEATED_WORD, None),
                                ("gluedPlaceholder", note_ai._GLUED_PLACEHOLDER_RE, None),
                                ("notWord", note_ai._NOT_WORD_RE, None)]:
        pattern, ignore_case = _swift_pattern(text, name)
        if swift_form:
            pattern = pattern.replace(*swift_form)
        assert pattern == p.pattern, name
        assert ignore_case == bool(p.flags & re.IGNORECASE), name
    # words(): the Mac's _words, whole words with case ignored, for every list and word pattern.
    head, tail = r"(?<![A-Za-z])(?:", r")(?![A-Za-z])"
    template = re.search(r'static func words\(_ alternatives: String\) -> PyRe \{\s*PyRe\(#"(.*?)"# \+ alternatives '
                         r'\+ #"(.*?)"#(, ignoreCase: true)?\)\s*\}', text)
    assert template and template.groups() == (head, tail, ", ignoreCase: true")
    assert "residueLists.map { ($0.code, words($0.words)) }" in text
    for p in [note_ai._SLEEP_BED_WORDS, note_ai._NIGHT_WORDS, note_ai._RECORD_WORDS, note_ai._LAST_NIGHT,
              note_ai._YOU_WENT, note_ai._BARE_RECORD, note_ai._YESTERDAY, note_ai._A_RING] + \
            [p for _, p in note_ai._RESIDUE_CHECKS]:
        assert p.pattern == head + _alternatives(p.pattern) + tail and p.flags & re.IGNORECASE, p.pattern
    assert re.search(r'static let stepsJoin = #"(.*?)"#', text).group(1) == note_ai._STEPS_JOIN
    assert re.search(r'static let leadIn = "(.*?)"', text).group(1) == note_ai._LEAD_IN
    words = dict(re.findall(r'static let (\w+) = words\((?:"(.*?)"|leadIn)\)', text))
    expected = {"sleepBedWords": note_ai._SLEEP_BED_WORDS, "nightWords": note_ai._NIGHT_WORDS,
                "recordWords": note_ai._RECORD_WORDS, "lastNight": note_ai._LAST_NIGHT,
                "bareRecord": note_ai._BARE_RECORD, "yesterday": note_ai._YESTERDAY, "aRing": note_ai._A_RING}
    for name, pattern in expected.items():
        assert words[name] == _alternatives(pattern.pattern), name
    assert "youWent" in words and _alternatives(note_ai._YOU_WENT.pattern) == note_ai._LEAD_IN
    for p in [note_ai._SLEEP_BED_WORDS, note_ai._YOU_WENT, note_ai._QUESTION_ORDER, note_ai._REPEATED_WORD]:
        assert p.flags & re.IGNORECASE
    # patterns(for:): each PyRe is made with ignoreCase exactly when the Mac's search of that kind
    # passes re.IGNORECASE.
    assert _swift_phrase_ignore_case(text) == _mac_phrase_ignore_case()


def _swift_phrase_ignore_case(text: str) -> dict[str, bool]:
    block = text[text.index("static func patterns(for phrase: String) -> PhrasePatterns {"):]
    block = block[:block.index("\n        }\n") + 1]
    calls = re.findall(r"(\w+): PyRe\((.*?)\)(?=,\n|\)\n)", block)
    assert [name for name, _ in calls] == ["word", "plain", "stepsJoin", "went"], calls
    return {name: args.endswith(", ignoreCase: true") for name, args in calls}


def _mac_phrase_ignore_case() -> dict[str, bool]:
    """The flags of check_reply's searches for a fixed phrase: the whole-phrase pattern (check 8),
    at() for where a phrase starts and for the steps join (9 e), and the bedtime lead-in (9 d)."""
    tree = ast.parse(textwrap.dedent(inspect.getsource(note_ai.check_reply)))
    calls = [n for n in ast.walk(tree) if isinstance(n, ast.Call)]

    def flagged(call: ast.Call) -> bool:
        return any(ast.unparse(a) == "re.IGNORECASE" for a in call.args[1:] + [k.value for k in call.keywords])

    def re_call(fn: str, first: str) -> ast.Call:
        found = [c for c in calls if ast.unparse(c.func) == "re." + fn and first in ast.unparse(c.args[0])]
        assert len(found) == 1, (fn, first)
        return found[0]

    at = next(n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == "at")
    at_search = [c for c in ast.walk(at) if isinstance(c, ast.Call) and ast.unparse(c.func) == "re.search"]
    assert len(at_search) == 1 and ast.unparse(at_search[0].args[0]) == "pattern"
    to_at = [ast.unparse(c.args[1]) for c in calls if ast.unparse(c.func) == "at"]
    assert "re.escape(phrase_of[label])" in to_at                                    # plain
    assert "_STEPS_JOIN + re.escape(phrase_of[_LABEL_STEPS_CMP])" in to_at           # stepsJoin
    return {"word": flagged(re_call("compile", "re.escape(phrase)")), "plain": flagged(at_search[0]),
            "stepsJoin": flagged(at_search[0]), "went": flagged(re_call("search", "_LEAD_IN"))}


def test_swift_reason_codes_equal_the_macs():
    text = swift()
    body = text[text.index("static func finalText"):text.index("// MARK: small text helpers")]
    swift_codes = set(re.findall(r'fail\("([a-z_]+)"\)', body)) | {code for code, _ in swift_residue_lists(text)}
    python = "".join(inspect.getsource(f) for f in (note_ai._normalize, note_ai._check_shape, note_ai.check_reply))
    python_codes = set(re.findall(r'AIFailure\("([a-z_]+)"\)', python)) | {code for code, _ in note_ai._RESIDUE_CHECKS}
    assert swift_codes == python_codes == CODES


def test_swift_phrase_table_and_self_test_bundle_equal_the_macs():
    text = swift()
    for label, kind, mapping in note_facts.PHRASE_TABLE:
        row = re.search(r'PhraseRow\(label: "' + re.escape(label) + r'", kind: "(\w+)", fact: "(\w+)",\s*phrases: '
                        r'\[(.*?)\]\)', text, re.S)
        assert row and row.group(1) == kind and row.group(2) == note_facts.PHRASE_FACT[label], label
        pairs = re.findall(r'\(\.(text|flag)\(("?[\w ]+"?)\), "(.*?)"\)', row.group(3))
        want = [("flag" if isinstance(k, bool) else "text", str(k).lower() if isinstance(k, bool) else f'"{k}"', p)
                for k, p in mapping.items()]
        assert pairs == want, label
    values = note_facts.SELFTEST_BUNDLE["values"]
    for key, name in (("bedtime", "bedtime"), ("wake_time", "wakeTime"), ("night_length", "nightLength"),
                      ("steps_yesterday", "stepsYesterday")):
        assert f'{name}: "{values[key]}"' in text
    assert f'nightsRecordedText: "{note_facts.SELFTEST_BUNDLE["local"]["nights_recorded_text"]}"' in text
