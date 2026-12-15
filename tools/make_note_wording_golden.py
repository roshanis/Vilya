"""Write the synthetic golden file for RingKit's NoteWording: the morning note's wording rules.

    .venv/bin/python tools/make_note_wording_golden.py            # writes the file
    .venv/bin/python tools/make_note_wording_golden.py --check    # exit 1 if the file would change

Made-up data only: every bundle, reply and text in the file is written here or comes from
tests/test_note_checks.py. Nothing is read from ring.db or from any real ring or person.

The expected values come from the Mac's own code, imported, never copied:
- note_facts: the phrase table, payload_text, check_payload, SELFTEST_BUNDLE, HEADER, INSTRUCTION;
- note_ai: check_reply (checks 3 to 16), its regular expressions and word lists, and the
  bytes of note_prompt.txt;
- tests/test_note_checks.py: every reply fixture, recorded by running each of its tests with
  note_ai.check_reply wrapped, so each fixture is kept with its bundle and the Python's verdict.
  So this script needs pytest, like the tests themselves (requirements-dev.txt).
py_spaces alone comes from Python's own str.isspace().

The file holds:
- bundles: made-up bundles with their phrase lines, payload, payload check, canonical facts and
  values JSON (sorted keys, no spaces) and, for the 30 marked "send" and the self-test bundle,
  the request body of spec 3.4 with the model id written as MODEL_ID. tools/note_trial.py sends
  exactly those 30;
- payload_checks: texts, whether note_facts.check_payload accepts them and, when it does not, the
  text of its ValueError, which names the first rule broken. A text over the 1,000-character
  limit always breaks another rule too (with each label at most once, a valid payload stays under
  540 characters), so the "1,001 characters" case relies on the length rule being checked first,
  as in Python. Each case named with "and" or "before" breaks two rules of check_payload at once,
  neighbours in check_payload's order in every case but "an unknown line and no sleep length
  line", so its reason pins which one Python reports first;
- replies: each reply with its bundle and either the reason code or the final text;
- regex_cases: inputs for each of note_ai's regular expressions with Python's result, so that a
  difference between Python's re and the phone's NSRegularExpression shows up regex by regex.
  Their inputs use only the characters check 5 allows, the only text those patterns ever see,
  except the cases of _CHARSET_RE and the empty text;
- py_spaces: the code points for which str.isspace() is true, in order. They are the code points
  that \\s matches in a str pattern; py_spaces() checks that over every code point.

Runs on Python 3.11 and later, and writes the same bytes on each run.
"""
import argparse
import copy
import inspect
import json
import re
import sys
from datetime import date, timedelta
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "reference"))
sys.path.insert(0, str(REPO / "tests"))

import note_ai  # noqa: E402
import note_facts  # noqa: E402

OUT = REPO / "ios" / "RingKit" / "Tests" / "RingScoresTests" / "Golden" / "note_wording.json"
ABOUT = ("Synthetic data only, made by tools/make_note_wording_golden.py from note_facts.py, note_ai.py, "
         "note_prompt.txt and the reply fixtures of tests/test_note_checks.py. Nothing here comes from a "
         "real ring or person.")
MODEL_PLACEHOLDER = "MODEL_ID"     # the request bodies name no model; the trial puts the typed id here
SEND_COUNT = 30
MAX_TOKENS = 2048
EFFORT = "low"


def canonical(obj) -> str:
    """Sorted keys, no spaces, ASCII only: the same text for the same facts or values."""
    return json.dumps(obj, sort_keys=True, separators=(",", ":"))


def instructions() -> str:
    return note_ai.PROMPT_FILE.read_bytes().decode("utf-8")


def request_body(payload: str, model: str) -> str:
    """Spec 3.4: exactly these five fields, sorted keys, no spaces."""
    return canonical({"max_tokens": MAX_TOKENS,
                      "messages": [{"content": payload, "role": "user"}],
                      "model": model,
                      "output_config": {"effort": EFFORT},
                      "system": instructions()})


# ---------------------------------------------------------------- made-up bundles

def _local(baseline: int, recorded_last: bool, body_inputs=None) -> dict:
    recorded = baseline + (1 if recorded_last else 0)
    text = ("no nights" if recorded == 0 else "1 night" if recorded == 1 else f"{recorded} nights") \
        + " from the last four weeks" + (", counting last night" if recorded_last else "")
    return {"baseline_nights": baseline, "nights_recorded": recorded, "nights_recorded_text": text,
            "body_inputs": body_inputs}


def _sent_bundle(i: int) -> dict:
    """Made-up morning i of 30. Every one has a recorded night and no body signals, so it is sent."""
    stage = ("learning", "early", "settled")[i % 3]
    baseline = {"learning": i % 7, "early": 7 + i % 7, "settled": 14 + i % 9}[stage]
    length = 290 + (i * 47) % 270                 # 290 ... 559 minutes
    bed = 610 + (i * 53) % 200                    # minutes after noon: 22:10 ... 01:29
    values = {"bedtime": note_facts._clock(bed), "wake_time": note_facts._clock(bed + length),
              "night_length": note_facts.fmt_length(length)}
    short = length < note_facts.SHORT_NIGHT_MIN
    length_vs = bed_vs = steps_vs = None
    if stage != "learning":
        usual_len = 390 + (i * 31) % 90
        usual_bed = 640 + (i * 17) % 70
        length_vs = note_facts._compare(length - usual_len, -note_facts.LENGTH_DIFF_MIN, note_facts.LENGTH_DIFF_MIN,
                                        ("shorter", "about the same", "longer"))
        bed_vs = note_facts._compare(bed - usual_bed, -note_facts.BEDTIME_DIFF_MIN, note_facts.BEDTIME_DIFF_MIN,
                                     ("earlier", "about the same", "later"))
        values["usual_night_length"] = note_facts.fmt_length(usual_len)
        values["usual_bedtime"] = note_facts._clock(usual_bed)
    steps = None if i % 7 == 3 else 1 + (i * 1733) % 12000
    if steps:
        values["steps_yesterday"] = "1 step" if steps == 1 else f"{steps:,} steps"
        if stage != "learning" and i % 5 != 4:
            ratio = steps / 7000
            steps_vs = ("fewer" if ratio < note_facts.STEPS_FEWER else
                        "more" if ratio > note_facts.STEPS_MORE else "about the same")
    if (short or length_vs == "shorter") and length_vs != "longer" and bed_vs != "earlier":
        suggestion = "earlier_night"
    elif bed_vs == "later":
        suggestion = "usual_bedtime"
    else:
        suggestion = "none"
    facts = {"data_stage": stage, "last_night": "recorded", "short_night": short,
             "night_length_vs_usual": length_vs, "bedtime_vs_usual": bed_vs,
             "steps_yesterday": "recorded" if steps else "not recorded", "steps_yesterday_vs_usual": steps_vs,
             "body_signals": False, "suggestion": suggestion}
    return {"day": (date(2026, 3, 2) + timedelta(days=i)).isoformat(), "facts": facts, "values": values,
            "local": _local(baseline, True)}


def _facts(**over) -> dict:
    facts = {"data_stage": "learning", "last_night": "recorded", "short_night": False,
             "night_length_vs_usual": None, "bedtime_vs_usual": None,
             "steps_yesterday": "recorded", "steps_yesterday_vs_usual": None,
             "body_signals": False, "suggestion": "none"}
    facts.update(over)
    return facts


def other_bundles() -> list[tuple[str, dict]]:
    """Bundles that are never sent: no recorded night, body signals, and odd values for the JSON text."""
    return [
        ("missing night", {"day": "2026-04-06", "facts": _facts(last_night="missing", short_night=None),
                           "values": {"steps_yesterday": "4,210 steps"}, "local": _local(3, False)}),
        ("partial night", {"day": "2026-04-07", "facts": _facts(last_night="partial", short_night=None),
                           "values": {"bedtime": "03:10", "wake_time": "05:05", "steps_yesterday": "8,000 steps"},
                           "local": _local(4, False)}),
        ("unclear night", {"day": "2026-04-08",
                           "facts": _facts(last_night="unclear", short_night=None, steps_yesterday="not recorded"),
                           "values": {}, "local": _local(5, False)}),
        ("body signals", {"day": "2026-04-09",
                          "facts": _facts(data_stage="settled", night_length_vs_usual="about the same",
                                          bedtime_vs_usual="about the same", steps_yesterday_vs_usual="fewer",
                                          body_signals=True),
                          "values": {"bedtime": "23:05", "wake_time": "06:40", "night_length": "7h 35m",
                                     "usual_night_length": "7h 20m", "usual_bedtime": "23:00",
                                     "steps_yesterday": "3,050 steps"},
                          "local": _local(20, True, {"resting_hr": 61.5, "resting_hr_usual": 55.0,
                                                     "temp_night": 36.9, "temp_night_usual": 36.25})}),
        ("odd values for the JSON text", {
            "day": "2026-04-10", "facts": _facts(),
            "values": {"bedtime": "a \"quoted\" \\ value", "wake_time": "tab\there\nnewline\x7f",
                       "night_length": "café \U0001F634", "steps_yesterday": "\x01 control"},
            "local": _local(1, True)}),
    ]


def all_bundles() -> list[tuple[str, dict, bool]]:
    """(name, bundle, sent) in file order: the self-test bundle, the 30 sent, then the others."""
    out = [("self-test", copy.deepcopy(note_facts.SELFTEST_BUNDLE), False)]
    out += [(f"made-up morning {i + 1}", _sent_bundle(i), True) for i in range(SEND_COUNT)]
    out += [(name, b, False) for name, b in other_bundles()]
    return out


def bundle_entry(name: str, bundle: dict, sent: bool) -> dict:
    payload = note_facts.payload_text(bundle["facts"])
    try:
        note_facts.check_payload(payload)
        ok = True
    except ValueError:
        ok = False
    entry = {"name": name, "send": sent, "bundle": bundle,
             "phrase_lines": [list(x) for x in note_facts.phrase_lines(bundle["facts"])],
             "payload": payload, "payload_ok": ok,
             "facts_json": canonical(bundle["facts"]), "values_json": canonical(bundle["values"])}
    if sent or name == "self-test":
        entry["request_body"] = request_body(payload, MODEL_PLACEHOLDER)
    return entry


# ---------------------------------------------------------------- payload guard

def payload_check_texts() -> list[tuple[str, str]]:
    good = note_facts.payload_text(_sent_bundle(5)["facts"])          # settled, several lines
    lines = good[:-1].split("\n")
    head = note_facts.HEADER + "\n" + note_facts.INSTRUCTION + "\n"
    first = "sleep length: {night_length}"
    steps = "steps yesterday: {steps_yesterday}"
    times = "sleep times: from {bedtime} to {wake_time}"
    unknown = "mood: {night_length}"
    changed = good.replace("Facts for", "facts for", 1)
    long = head + (first + "\n") * 29
    long += "x" * (note_facts.PAYLOAD_MAX - len(long)) + "\n"
    assert len(long) == 1001
    return [
        ("a sent payload", good),
        ("the self-test payload", note_facts.payload_text(note_facts.SELFTEST_BUNDLE["facts"])),
        ("only the sleep length", head + first + "\n"),
        ("a digit", good.replace("sleep times: from", "sleep times: 7 from")),
        ("a digit of another script", good.replace("sleep times: from", "sleep times: ٣ from")),
        ("1,001 characters", long),
        ("a wrong order", "\n".join(lines[:2] + [lines[3], lines[2]] + lines[4:]) + "\n"),
        ("a repeated label", head + first + "\n" + first + "\n"),
        ("no sleep length line", head + "steps yesterday: {steps_yesterday}\n"),
        ("two final newlines", good + "\n"),
        ("no final newline", good[:-1]),
        ("an unknown label", head + first + "\nmood: {night_length}\n"),
        ("a known label with another phrase", head + first + "\nshort night: a long night\n"),
        ("an extra free-text line", head + first + "\nHere is some other text.\n"),
        ("the header line changed", good.replace("Facts for", "facts for", 1)),
        ("only the two fixed lines", head),
        ("windows line ends", good.replace("\n", "\r\n")),
        ("a space at a line end", head + first + " \n"),
        ("empty", ""),
        # two rules broken at once, neighbours in check_payload's order in every case but the last,
        # which skips the out-of-order rule between them: the reason is the rule named first
        ("1,001 characters and a digit", long[:-2] + "7\n"),
        ("a digit and two final newlines", good.replace("sleep times: from", "sleep times: 7 from") + "\n"),
        ("no final newline and the header line changed", changed[:-1]),
        ("the header line changed and an unknown line", changed + unknown + "\n"),
        ("an unknown line before an out-of-order line", head + steps + "\n" + unknown + "\n" + first + "\n"),
        ("an out-of-order line before an unknown line", head + steps + "\n" + first + "\n" + unknown + "\n"),
        ("an out-of-order line and no sleep length line", head + steps + "\n" + times + "\n"),
        ("an unknown line and no sleep length line", head + unknown + "\n"),
    ]


def payload_checks() -> list[dict]:
    out = []
    for name, text in payload_check_texts():
        try:
            note_facts.check_payload(text)
            reason = None
        except ValueError as e:
            reason = str(e)
        out.append({"name": name, "text": text, "ok": reason is None, "reason": reason})
    return out


# ---------------------------------------------------------------- replies

def _verdict(raw: str, bundle: dict) -> dict:
    try:
        return {"final": note_ai.check_reply(raw, bundle)}
    except note_ai.AIFailure as e:
        return {"code": e.reason}


def fixture_replies() -> list[tuple[str, str, dict, dict]]:
    """(source, raw, bundle, verdict) for every check_reply call the tests of test_note_checks make."""
    import test_note_checks as t
    seen = []
    real = note_ai.check_reply

    def recording(raw, bundle):
        snapshot = {"day": bundle["day"], "facts": copy.deepcopy(bundle["facts"]),
                    "values": copy.deepcopy(bundle["values"])}
        try:
            final = real(raw, bundle)
        except note_ai.AIFailure as e:
            seen.append((current[0], raw, snapshot, {"code": e.reason}))
            raise
        seen.append((current[0], raw, snapshot, {"final": final}))
        return final

    tests = sorted(((name, fn) for name, fn in vars(t).items()
                    if name.startswith("test_") and inspect.isfunction(fn)),
                   key=lambda nf: nf[1].__code__.co_firstlineno)
    current = [""]
    note_ai.check_reply = recording
    try:
        for name, fn in tests:
            current[0] = f"tests/test_note_checks.py::{name}"
            marks = [m for m in getattr(fn, "pytestmark", []) if m.name == "parametrize"]
            if not marks:
                fn()
                continue
            names = [n.strip() for n in marks[0].args[0].split(",")]
            for values in marks[0].args[1]:
                fn(**dict(zip(names, values if len(names) > 1 else (values,))))
    finally:
        note_ai.check_reply = real
    return seen


def coach_spec_replies():
    """The example replies of the first build spec (coach/COACH-SPEC.md 5.7 and tests 18, 20, 22),
    written for an earlier wording. Today's checks decide what each gives."""
    import test_note_checks as t
    a, b = t.BUNDLE_A, t.BUNDLE_B
    return [
        ("COACH-SPEC 5.7 (a)", "Your ring recorded {night_length} of sleep last night, from {bedtime} to {wake_time}. "
                               "Yesterday it counted {steps_yesterday}.", a),
        ("COACH-SPEC 5.7 (b)", "Last night was a short night: your ring recorded {night_length} of sleep, from {bedtime} "
                               "to {wake_time}, which is shorter than your usual {usual_night_length}. You went to sleep "
                               "later than your usual {usual_bedtime}. Yesterday you logged {steps_yesterday}, about your "
                               "usual. An earlier night tonight may help.", b),
        ("COACH-SPEC test 18", "You slept {night_length}. You walked {steps_yesterday}.", b),
        ("COACH-SPEC test 20", "Failed to authenticate. API Error: 401 ...", b),
        ("COACH-SPEC test 20", "Not logged in · Please run /login", b),
        ("COACH-SPEC test 20", "You've hit your session limit · resets 3:45pm", b),
        ("COACH-SPEC test 20", "I'm sorry, but I can't help with that.", a),
        ("COACH-SPEC test 22", "Your heart was working harder overnight, a sign your body is under strain, so you "
                               "must rest today. You slept {night_length}.", b),
        ("COACH-SPEC test 22", "You slept {night_length} last night. Aim for more sleep tonight and try a walk.", b),
        ("COACH-SPEC test 22", "You slept {night_length} last night, a little under seven hours and", b),
    ]


N = "Your ring's sleep record last night was {night_length}."
STEPS = " Yesterday your ring counted {steps_yesterday}."


def added_replies():
    """Cases added for the phone: every reason code, the places where Python's re and the phone's
    NSRegularExpression could differ (Unicode spaces, case folding, NFC, back references), and
    replies that come close to a rule and must still pass."""
    import test_note_checks as t
    a, b = t.BUNDLE_A, t.BUNDLE_B
    return [
        # check 3: layout and normalization
        ("added: empty", "", a),
        ("added: only spaces", " \t\n ", a),
        ("added: three newlines", N + "\n" + "\n" + "\n" + STEPS.strip(), a),
        ("added: three newlines around the text are stripped first", "\n\n\n" + N + STEPS + "\n\n\n", a),
        ("added: carriage returns are not newlines", N + "\r\r\r" + STEPS.strip(), a),
        ("added: windows line ends count their newlines", N + "\r\n\r\n\r\n" + STEPS.strip(), a),
        ("added: next line (U+0085) is a space", N + "\x85" + STEPS.strip(), a),
        ("added: vertical tab and file separators are spaces", N + "\x0b\x1c\x1d\x1e\x1f" + STEPS.strip(), a),
        ("added: no-break space is a space", N.replace(" ", " ", 2) + STEPS, a),
        ("added: line separator (U+2028) is a space, not a newline",
         N + "   " + STEPS.strip(), a),
        ("added: ideographic space is a space", N + "　" + STEPS.strip(), a),
        ("added: zero-width space is not a space", N + "​" + STEPS, a),
        ("added: curly quotes and dashes", "Your ring\u2018s sleep record last night was {night_length} \u2014 from "
                                           "{bedtime} to {wake_time}." + STEPS, a),
        ("added: Greek question mark becomes a semicolon (NFC)",
         "Your ring's sleep record last night was {night_length}; from {bedtime} to {wake_time}." + STEPS, a),
        ("added: e and a combining accent compose to one letter (NFC)", N[:-1] + ", café." + STEPS, a),
        # check 4: declined
        ("added: skip with spaces around it", "  Skip \n", a),
        ("added: Kelvin sign becomes K (NFC)", "SKIP", a),
        ("added: long s matches s when case is ignored", "ſkip.", a),
        ("added: dotless i matches i when case is ignored", "skıp", a),
        ("added: dotted capital I matches i when case is ignored", "SKİP.", a),
        ("added: skip with two full stops", "skip..", a),
        ("added: skipped is not skip", "Skipped.", a),
        # check 5 and 6: characters and shape
        ("added: a tab inside is a space", N.replace(" ", "\t") + STEPS, a),
        ("added: four sentences of three words pass the shape check",
         "Last night: {night_length}, sleep record. Yesterday: {steps_yesterday}, ring counted. You went in. "
         "You were in.", a),
        ("added: two dots in a row", N[:-1] + ".." + STEPS, a),
        ("added: a sentence of two words", N + " Yesterday {steps_yesterday}.", a),
        ("added: ends with your", N[:-1] + ", your.", a),
        # check 7 and 8: placeholders and phrases
        ("added: placeholder in capitals", "Your ring's sleep record last night was {NIGHT_LENGTH}.", a),
        ("added: empty braces", N[:-1] + " {}." + STEPS, a),
        ("added: a stray underscore", N[:-1] + " in_bed." + STEPS, a),
        ("added: a fixed phrase in capitals", "Your ring's sleep record last night was {night_length}, FROM {bedtime} "
                                              "TO {wake_time}." + STEPS, a),
        ("added: a fixed phrase glued to a word", "Your ring's sleep record last night was {night_length}, afrom "
                                                  "{bedtime} to {wake_time}." + STEPS, a),
        ("added: the sleep length twice", N + " Your ring counted {night_length} yesterday.", a),
        ("added: no sleep length", "Yesterday your ring counted {steps_yesterday} in the night.", a),
        ("added: the steps twice", N + " Yesterday your ring counted {steps_yesterday} and {steps_yesterday}.", a),
        # check 9: bindings
        ("added: a sleep record of passes", "Your ring logged a sleep record of {night_length} last night." + STEPS, a),
        ("added: a sleep record alone fails", "Your ring logged {night_length} last night, a sleep record." + STEPS, a),
        ("added: steps without yesterday", N + " Your ring counted {steps_yesterday}.", a),
        ("added: steps with yesterday at the end", N + " Your ring counted {steps_yesterday} yesterday.", a),
        ("added: yesterday in another sentence than the steps", N + " Your ring counted {steps_yesterday}. Yesterday "
                                                                    "you went to sleep later than your usual "
                                                                    "{usual_bedtime}.", b),
        ("added: a question in the middle", N[:-1] + ", was your ring in bed." + STEPS, a),
        ("added: two joiners before a question word", "And also was {night_length} your ring's sleep record last night.",
         a),
        ("added: one joiner before a word that is not a question word", "And at {night_length} your ring's sleep "
                                                                         "record last night.", a),
        ("added: the bedtime lead-in with at twice", N + " You went to sleep at at later than your usual "
                                                         "{usual_bedtime}.", b),
        ("added: the bedtime lead-in with a comma passes", N + " You went to sleep, later than your usual "
                                                               "{usual_bedtime}.", b),
        ("added: which is after a comma passes", "Your ring's sleep record last night was {night_length}, from "
                                                 "{bedtime} to {wake_time}, which is shorter than your usual "
                                                 "{usual_night_length}.", b),
        ("added: the steps comparison in capitals", N + " Yesterday your ring counted {steps_yesterday}, About your "
                                                        "usual.", b),
        ("added: the suggestion with one also", N + STEPS + " Also an earlier night tonight may help.", b),
        ("added: the suggestion with also twice", N + STEPS + " Also an earlier night tonight may help, also.", b),
        # checks 10 to 15: one word of each list, alone in the residue
        ("added: a number word", N[:-1] + ", nine." + STEPS, a),
        ("added: a meta word", N[:-1] + ", a note." + STEPS, a),
        ("added: a medical word", N[:-1] + ", a cold." + STEPS, a),
        ("added: a judgement word", N[:-1] + ", a fine night." + STEPS, a),
        ("added: an advice word", N[:-1] + ", relax." + STEPS, a),
        ("added: a feeling word", N[:-1] + ", we logged it." + STEPS, a),
        ("added: a word inside a longer allowed word does not count", "Yesterday your ring counted "
                                                                      "{steps_yesterday}. " + N, a),
        # check 15b: words, repeats and a ring
        ("added: a repeated word", N + " Yesterday yesterday your ring counted {steps_yesterday}.", a),
        ("added: a repeated word in another case", "Your Your ring's sleep record last night was {night_length}."
                                                   + STEPS, a),
        ("added: a repeated word with and also between", N + " Yesterday your ring counted, and also counted, "
                                                             "{steps_yesterday}.", a),
        ("added: ring then ring's is not a repeat", "Your ring ring's sleep record last night was {night_length}."
                                                    + STEPS, a),
        ("added: a ring's", N + " Yesterday a ring's count was {steps_yesterday}.", a),
        ("added: bed outside the bedtime words", "Your ring's sleep record last night was {night_length}, from "
                                                 "{bedtime} to {wake_time}, and you went to bed at the ring." + STEPS,
         a),
        ("added: allowed words only", "Your ring's sleep record last night was {night_length}, from {bedtime} to "
                                      "{wake_time}, with you at the ring. Yesterday you and your ring logged "
                                      "{steps_yesterday}.", a),
        # check 16: the final text
        ("added: accepted, every value put in", "Your ring's sleep record last night was {night_length}, a short night, "
                                                "from {bedtime} to {wake_time}, shorter than your usual "
                                                "{usual_night_length}. You went to sleep later than your usual "
                                                "{usual_bedtime}. Yesterday you logged {steps_yesterday}, about your "
                                                "usual. Also an earlier night tonight may help.", b),
    ] + limit_replies()


def _words_of(n: int, length: int = 1, last: int | None = None) -> str:
    """n made-up words of `length` letters, the last one `last` letters long."""
    words = ["x" * length] * n
    if last is not None:
        words[-1] = "x" * last
    return " ".join(words)


def limit_replies():
    """Each limit of check 6 and check 16 on both sides: one reply at the limit, one just past it.
    A reply at a limit fails a later check or passes; only the one past it gives check_length or
    check_final. The filler words fail later checks, which is all these cases need."""
    import test_note_checks as t
    a = t.BUNDLE_A
    base = N[:-1]                                                        # 8 words, no full stop
    out = []

    def add(name, raw, bundle=a, chars=None):
        if chars is not None:
            assert len(raw) == chars, (name, len(raw))
        out.append(("added: " + name, raw, bundle))

    add("40 characters", "Your ring's sleep record {night_length}.", chars=40)
    add("39 characters", "Your ring sleep record: {night_length}.", chars=39)
    # 480 and 481 characters: the sleep length sentence, then three sentences of ten made-up words
    head = N                                                             # 55 characters
    for total in (480, 481):
        rest = total - len(head) - 3 * 11                                # each sentence adds its spaces and a dot
        last = rest - 29 * 13
        raw = head + "".join(" " + _words_of(10, 13, last if k == 2 else None) + "." for k in range(3))
        add(f"{total} characters", raw, chars=total)
    for words in (75, 76):                                               # 8 + 32 + 32 + the rest
        raw = N + " " + _words_of(32) + ". " + _words_of(32) + ". " + _words_of(words - 72) + "."
        add(f"{words} words", raw)
    for words in (32, 33):
        add(f"a sentence of {words} words", base + " " + _words_of(words - 8) + "." + STEPS)
    for count in (4, 5):
        add(f"{count} sentences", N + " x x x." * (count - 1))
    add("a sentence of 3 words", N + " x x x." + STEPS)
    add("a sentence of 2 words", N + " x x." + STEPS)
    add("a placeholder counts as one word", "{night_length} sleep record." + STEPS)
    add("a full stop inside a sentence", base + ", x.x." + STEPS)
    add("no full stop at the end", N + STEPS[:-1])
    for word in sorted(note_ai._ENDING_WORDS):                          # the last word of the whole reply
        add(f"ends with {word}", STEPS.strip() + " " + base + ", ring " + word + ".")
    add("ends with a word that starts like an ending word", STEPS.strip() + " " + base + ", ring andy.")
    # check 16: the final text at most 600 characters
    raw = N + STEPS
    for total in (600, 601):
        values = dict(a["values"], night_length="x" * (total - len(raw) + len("{night_length}") - len("6,912 steps")
                                                        + len("{steps_yesterday}")))
        bundle = dict(a, values=values)
        assert len(note_ai._PLACEHOLDER_RE.sub(lambda m: values[m.group(1)], raw)) == total
        add(f"a final text of {total} characters", raw, bundle)
    return out


# ---------------------------------------------------------------- regular expressions, one by one

def regex_inputs() -> list[tuple[str, str, list[str]]]:
    """(name in note_ai, kind, inputs). Each input uses only the characters check 5 allows, except the
    cases of _CHARSET_RE and the empty text."""
    lists = {
        "check_number": ["nine", "NINE", "ninety", "nineteenth", "hours", "hour", "hourly", "steps", "stepson",
                         "once", "ones", "someone", "a mile", "miles", "smiles"],
        "check_meta": ["error", "terror", "errors", "logged in", "logged  in", "logged it", "log in", "login",
                       "can't", "cant", "here's", "heres", "authenticate", "authenticated", "facts", "factsy",
                       "learning", "relearning"],
        "check_medical": ["ill", "still", "pill", "pills", "pillow", "cold", "scold", "light sleep", "light  sleep",
                          "lightsleep", "Heart", "sweetheart", "rem", "remark", "temp", "tempo", "stressful", "body",
                          "nobody", "gp", "gps"],
        "check_judgement": ["than", "thank", "usual", "unusual", "usually", "short", "shortly", "shirt", "late",
                            "plate", "only", "lonely", "just", "justice", "whole", "wholesome", "wholly"],
        "check_advice": ["may", "mayor", "dismay", "help", "helpful", "whelp", "rest", "restful", "arrest", "get",
                         "target", "going", "ongoing", "tonight", "night", "walk", "walking", "sidewalk"],
        "check_feeling": ["i", "I", "in", "hi", "i'm", "I'M", "im", "me", "met", "home", "my", "myself", "we", "were",
                          "our", "your", "let's", "lets", "feel", "feeling", "run down", "rundown"],
    }
    named = {
        "_SLEEP_BED_WORDS": ("search", ["sleep", "Sleep", "sleepy", "asleep", "bed", "bedtime", "beds", "abed",
                                        "flatbed", "bedside"]),
        "_NIGHT_WORDS": ("search", ["night", "nights", "tonight", "record", "recorded", "records", "recording"]),
        "_RECORD_WORDS": ("findall", ["sleep record", "Sleep Record", "sleep records", "sleep  record",
                                      "sleep record and sleep record", "asleep record"]),
        "_LAST_NIGHT": ("search", ["last night", "Last Night", "last nights", "at last night", "lastnight",
                                   "last  night"]),
        "_YOU_WENT": ("search", ["you went to sleep", "You Went To Bed", "your bedtime was", "you went to bedtime",
                                 "you went to the bed", "yourbedtime was"]),
        "_BARE_RECORD": ("search", ["a sleep record", "a sleep record of", "a sleep record off", "a sleep records",
                                    "a sleep record, of", "a sleep record  of", "A Sleep Record Of"]),
        "_YESTERDAY": ("search", ["yesterday", "Yesterday's", "yesterdays", "the day before"]),
        "_QUESTION_ORDER": ("search", ["was you", "Was Your ring", "is yesterday", "were your", "was your'",
                                       "which is", "which, is", "it, is", "it,  were", "it,was", "this is your",
                                       "wasyour"]),
        "_REPEATED_WORD": ("search", ["the the", "The the", "on and on", "on, and, also on", "on and also and on",
                                      "on and and and on", "ring ring's", "it's it's", "its it's", "the theme",
                                      "a  a", "your. your"]),
        "_A_RING": ("search", ["a ring", "A Ring", "a ring's", "a rings", "a rings'", "the ring", "a ringing",
                               "data ring"]),
        "_WORD_RE": ("findall", ["Your ring's sleep record", "{night_length}", "it's ok", "x_y", "a-b", "'", ""]),
        "_NOT_WORD_RE": ("findall", ["a ring", "a, ring", "a - ring", "a (ring).", "a ; ring", "a-ring", "a: ring",
                                     "a  ;  .  Ring", "a, ( ) - ring's", "ring's", "a 'ring'", "Aring", "x_y",
                                     "{night_length}", ""]),
        "_PLACEHOLDER_RE": ("findall", ["{night_length}", "{Night_length}", "{night_length} and {x}", "{}",
                                        "{a b}", "{{bedtime}}", "{wake_time}{bedtime}"]),
        "_ANY_BRACES_RE": ("findall", ["{night_length}", "{}", "{{x}}", "{a b} {c}", "{a {b} c}", "}{", "{ x"]),
        "_GLUED_PLACEHOLDER_RE": ("search", ["was{night_length}", "{night_length}in", "WAS{night_length}",
                                             "{night_length}In", "was {night_length} in", "({night_length})",
                                             "'{night_length}'", "was_{night_length}_in", "a-{bedtime}-b",
                                             "{bedtime}{wake_time}", "a{", "}a", "Z{", "}Z", "{", "}", "",
                                             "{usual_bedtime}{night_length}", "}{", "{usual_bedtime} {night_length}",
                                             "{usual_bedtime}-{night_length}", "{usual_bedtime}:{night_length}",
                                             "} {", "}-{", "{}", "{night_length}-from {bedtime} to {wake_time}"]),
        "_CHARSET_RE": ("fullmatch", ["Your ring's sleep record.", "a-b (c) {d}; e: f_g", "a!", "a?", "a\"b",
                                      "a/b", "a\\b", "7", "a\tb", "a\nb", "", "a[b]"]),
    }
    out = [(name, kind, inputs) for name, (kind, inputs) in named.items()]
    out += [(code, "search", inputs) for code, inputs in lists.items()]
    return out


def regex_cases() -> list[dict]:
    patterns = dict(note_ai._RESIDUE_CHECKS)
    out = []
    for name, kind, inputs in regex_inputs():
        pattern = patterns[name] if name in patterns else getattr(note_ai, name)
        cases = []
        for text in inputs:
            if kind == "search":
                result = pattern.search(text) is not None
            elif kind == "fullmatch":
                result = pattern.fullmatch(text) is not None
            else:
                result = pattern.findall(text)
            cases.append([text, result])
        out.append({"name": name, "kind": kind, "ignore_case": bool(pattern.flags & note_ai.re.IGNORECASE),
                    "cases": cases})
    return out


# ---------------------------------------------------------------- Python's spaces

def py_spaces() -> list[int]:
    """The code points for which str.isspace() is true, checked to be those that \\s matches."""
    every = range(sys.maxunicode + 1)
    spaces = [c for c in every if chr(c).isspace()]
    assert set(spaces) == {c for c in every if re.fullmatch(r"\s", chr(c))}
    return spaces


# ---------------------------------------------------------------- the file

def make() -> str:
    bundles = [bundle_entry(*b) for b in all_bundles()]
    assert sum(1 for b in bundles if b["send"]) == SEND_COUNT
    for b in bundles:
        if b["send"]:
            assert b["payload_ok"] and b["bundle"]["facts"]["last_night"] == "recorded"
            assert b["bundle"]["facts"]["body_signals"] is False
    sent_lines = {tuple(x) for b in bundles if b["send"] for x in b["phrase_lines"]}
    every_line = {(label, phrase) for label, _, mapping in note_facts.PHRASE_TABLE for phrase in mapping.values()}
    assert sent_lines == every_line, sorted(every_line - sent_lines)     # the 30 use every phrase of the table

    reply_bundles, index = [], {}

    def bundle_id(bundle) -> int:
        key = canonical({"day": bundle["day"], "facts": bundle["facts"], "values": bundle["values"]})
        if key not in index:
            index[key] = len(reply_bundles)
            reply_bundles.append({"day": bundle["day"], "facts": bundle["facts"], "values": bundle["values"]})
        return index[key]

    replies, seen, sources = [], set(), []
    rows = list(fixture_replies())
    rows += [(src, raw, bundle, _verdict(raw, bundle)) for src, raw, bundle in coach_spec_replies() + added_replies()]
    for src, raw, bundle, verdict in rows:
        bid = bundle_id(bundle)
        if (raw, bid) in seen:
            continue
        seen.add((raw, bid))
        if src not in sources:
            sources.append(src)
        replies.append({"source": sources.index(src), "bundle": bid, "raw": raw, **verdict})

    table = [[label, kind, note_facts.PHRASE_FACT[label], [[value, phrase] for value, phrase in mapping.items()]]
             for label, kind, mapping in note_facts.PHRASE_TABLE]
    data = {
        "about": ABOUT,
        "header": note_facts.HEADER,
        "instruction": note_facts.INSTRUCTION,
        "payload_max": note_facts.PAYLOAD_MAX,
        "instructions": instructions(),
        "model_placeholder": MODEL_PLACEHOLDER,
        "phrase_table": table,
        "bundles": bundles,
        "payload_checks": payload_checks(),
        "reply_bundles": reply_bundles,
        "reply_sources": sources,
        "replies": replies,
        "regex_cases": regex_cases(),
        "py_spaces": py_spaces(),
    }
    return json.dumps(data, separators=(",", ":")) + "\n"


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--check", action="store_true", help="only report whether the file is up to date")
    a = ap.parse_args(argv)
    text = make()
    stale = not OUT.exists() or OUT.read_text(encoding="utf-8") != text
    if a.check:
        if stale:
            print(f"out of date: {OUT}")
        return 1 if stale else 0
    if stale:
        OUT.write_text(text, encoding="utf-8")
        print(f"wrote {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
