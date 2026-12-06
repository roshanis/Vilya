"""Morning note: the reply checks 3 to 16 (spec 5.6), tests 14 to 23 of spec 9.2.
No subprocess. All data here is made up."""
import itertools
import json
import re

import pytest

import note_ai
import note_facts as nf

FACTS_A = {"data_stage": "learning", "last_night": "recorded", "short_night": False,
           "night_length_vs_usual": None, "bedtime_vs_usual": None,
           "steps_yesterday": "recorded", "steps_yesterday_vs_usual": None,
           "body_signals": False, "suggestion": "none"}
VALUES_A = {"bedtime": "23:52", "wake_time": "06:47", "night_length": "6h 55m", "steps_yesterday": "6,912 steps"}
FACTS_B = {"data_stage": "settled", "last_night": "recorded", "short_night": True,
           "night_length_vs_usual": "shorter", "bedtime_vs_usual": "later",
           "steps_yesterday": "recorded", "steps_yesterday_vs_usual": "about the same",
           "body_signals": False, "suggestion": "earlier_night"}
VALUES_B = {"bedtime": "01:55", "wake_time": "06:45", "night_length": "4h 50m", "usual_night_length": "7h 15m",
            "usual_bedtime": "23:35", "steps_yesterday": "7,940 steps"}
BUNDLE_A = {"day": "2026-11-15", "facts": FACTS_A, "values": VALUES_A, "local": {}}
BUNDLE_B = {"day": "2026-12-04", "facts": FACTS_B, "values": VALUES_B, "local": {}}

RAW_A = "Your ring's sleep record last night was {night_length}, from {bedtime} to {wake_time}. Yesterday your ring counted {steps_yesterday}."
FINAL_A = "Your ring's sleep record last night was 6h 55m, from 23:52 to 06:47. Yesterday your ring counted 6,912 steps."
RAW_B = ("Last night was a short night: your ring's sleep record was {night_length}, from {bedtime} to {wake_time}, "
         "which is shorter than your usual {usual_night_length}. You went to sleep later than your usual "
         "{usual_bedtime}. Yesterday you logged {steps_yesterday}, about your usual. An earlier night tonight may help.")
FINAL_B = ("Last night was a short night: your ring's sleep record was 4h 50m, from 01:55 to 06:45, which is shorter "
           "than your usual 7h 15m. You went to sleep later than your usual 23:35. Yesterday you logged 7,940 steps, "
           "about your usual. An earlier night tonight may help.")

BASE = "Your ring's sleep record last night was {night_length}."


def code_of(raw, bundle=BUNDLE_B):
    with pytest.raises(note_ai.AIFailure) as e:
        note_ai.check_reply(raw, bundle)
    return e.value.reason


# ---------------------------------------------------------------- 14, 15: accepted replies

def test_illustrative_replies_are_accepted():                          # 14
    assert note_ai.check_reply(RAW_A, BUNDLE_A) == FINAL_A
    assert note_ai.check_reply(RAW_B, BUNDLE_B) == FINAL_B


def test_phrase_case_is_ignored():                                      # 15
    raw = "Your ring's sleep record last night was {night_length}. An earlier night tonight may help."
    assert note_ai.check_reply(raw, BUNDLE_B) == "Your ring's sleep record last night was 4h 50m. An earlier night tonight may help."


def test_normalization_of_quotes_dashes_and_spaces():
    raw = "Your ring\u2019s sleep record last night was {night_length} \u2013 from {bedtime} to {wake_time}.\n"
    got = note_ai.check_reply(raw, BUNDLE_A)
    assert got == "Your ring's sleep record last night was 6h 55m - from 23:52 to 06:47."


# ---------------------------------------------------------------- 16 to 18: phrases and bindings

def test_flipped_comparison_is_rejected():                              # 16
    raw = "Your ring's sleep record last night was {night_length}, longer than your usual {usual_night_length}."
    assert code_of(raw) == "check_phrase"


@pytest.mark.parametrize("raw", [
    "Your ring's sleep record last night was {night_length}, from {wake_time} to {bedtime}.",
    "You slept {usual_night_length} last night, from {bedtime} to {wake_time}.",
    "Your ring's sleep record last night was {night_length}. You went to bed at {usual_bedtime}.",
    "Your ring's sleep record last night was {night_length} and {night_length} in all.",
])
def test_swapped_or_misplaced_value_is_rejected(raw):                  # 17
    assert code_of(raw) == "check_phrase"


@pytest.mark.parametrize("raw", [
    "You slept {night_length}. You walked {steps_yesterday}.",
    "Your ring's sleep record last night was {night_length}. That was shorter than your usual {usual_night_length}.",
    "Your ring's sleep record last night was {night_length}. Yesterday you logged {steps_yesterday}, an earlier night tonight may help.",
    "Your ring's sleep record last night was {night_length}. It was later than your usual {usual_bedtime}.",
    "Your ring's sleep record last night was {night_length}. Your ring counted {steps_yesterday} yesterday. It was about your usual.",
    "Your ring's sleep record last night was {night_length}. Your ring logged it from {bedtime} to {wake_time}.",
    "Your ring's sleep record last night was {night_length}. An earlier night tonight may help, a short night.",
])
def test_bindings(raw):                                                 # 18
    assert code_of(raw) == "check_binding"


def test_sleep_times_belong_to_the_sleep_length_sentence():
    raw = "Your ring's sleep record last night was {night_length}. You were in bed from {bedtime} to {wake_time}."
    assert code_of(raw) == "check_binding"
    raw = ("Your ring's sleep record last night was {night_length}. Yesterday you logged {steps_yesterday} "
           "from {bedtime} to {wake_time}.")
    assert code_of(raw) == "check_binding"


# ---------------------------------------------------------------- 19: one rejection per code

# The six word lists of checks 10 to 15, copied from spec 5.6. Loosening one needs a change here.
SPEC_LISTS = {
    "check_number": (
        r"zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|"
        r"sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|"
        r"thousand|million|half|quarter|dozen|couple|twice|double|triple|single|first|second|third|once|"
        r"hours?|hrs?|minutes?|mins?|steps?|percent|bpm|km|miles?|kcal|calories?"),
    "check_meta": (
        r"api|error|errors|failed|fail|not logged in|log in|login|logged in|sign in|please run|authenticat\w*|"
        r"rate limit|usage limit|limit|resets?|timed out|timeout|request|credit|billing|quota|overloaded|"
        r"unavailable|network|connection|unable|cannot|can't|sorry|apolog\w*|json|facts?|data|placeholders?|"
        r"program|field|null|claude|anthropic|assistant|model|here is|here's|note|disclaimer|skip|"
        r"instructions?|rules?|prompt|learning"),
    "check_medical": (
        r"diagnos\w*|diseases?|disorders?|illness\w*|ill|sick\w*|infect\w*|fevers?|feverish|covid|flu|"
        r"influenza|cold|virus\w*|viral|apnea|apnoea|insomnia|hypertens\w*|hypotens\w*|arrhythm\w*|afib|"
        r"atrial|tachycard\w*|bradycard\w*|hypox\w*|oxygen|spo2|saturation|heart|cardi\w*|pulse|hrv|"
        r"variability|blood|pressure|temperature|temp|thermo\w*|symptoms?|conditions?|medic\w*|drugs?|pills?|"
        r"doses?|dosage|supplements?|melatonin|caffeine|coffee|alcohol|drinks?|drinking|doctors?|physicians?|"
        r"gp|clinic\w*|hospital\w*|emergenc\w*|treat\w*|therap\w*|cure\w*|prescri\w*|depress\w*|anxi\w*|"
        r"mental|stress\w*|strain\w*|recover\w*|deep|rem|light sleep|stages?|weight|diet\w*|risks?|risky|"
        r"danger\w*|warning\w*|concern\w*|worr\w*|alarm\w*|serious|urgent\w*|consult\w*|health\w*|immune|"
        r"inflamm\w*|body|bodies"),
    "check_judgement": (
        r"than|usual\w*|normal\w*|typical\w*|average\w*|baseline\w*|compar\w*|trend\w*|same|similar|close|"
        r"closer|short\w*|long|longer|late|later|early|earlier|more|less|fewer|few|enough|extra|plenty|better|"
        r"worse|best|worst|good|great|poor|excellent|bad|terrible|amazing|perfect|fine|solid|decent|rough|"
        r"restless|restful|lovely|nice|healthy|ideal|optimal|improv\w*|consistent\w*|regular\w*|irregular\w*|"
        r"steady|full|only|just|whole"),
    "check_advice": (
        r"tonight|today|help\w*|try\w*|aim\w*|should|must|need\w*|consider\w*|may|might|could|will|would|"
        r"recommend\w*|suggest\w*|advi\w*|maybe|perhaps|probably|likely|keep\w*|avoid\w*|take|taking|going|"
        r"get|getting|rest\w*|easy|easier|gentle\w*|relax\w*|calm\w*|walk"),
    "check_feeling": (
        r"tired|exhausted|fatigue\w*|energ\w*|rested|refreshed|recharg\w*|sluggish|groggy|drowsy|sleepy|"
        r"feel\w*|felt|mood|run down|i|i'm|i've|i'd|me|my|we|our|let's"),
}


def _alternatives(pattern: str) -> str:
    return pattern[pattern.index("(?:") + 3:pattern.rindex(")(?!")]


def test_word_lists_equal_the_spec():
    assert [code for code, _ in note_ai._RESIDUE_CHECKS] == list(SPEC_LISTS)
    for code, pattern in note_ai._RESIDUE_CHECKS:
        assert _alternatives(pattern.pattern) == SPEC_LISTS[code], code
        assert pattern.flags & re.IGNORECASE


# One concrete word for each alternative of the check 12 list.
MEDICAL_TERMS = [a.replace("\\w*", "").replace("s?", "") for a in SPEC_LISTS["check_medical"].split("|")]


def test_medical_term_list_is_complete():
    assert len(MEDICAL_TERMS) == len(set(MEDICAL_TERMS)) == 90
    assert "heart" in MEDICAL_TERMS and "light sleep" in MEDICAL_TERMS and "diagnos" in MEDICAL_TERMS


@pytest.mark.parametrize("raw, code", [
    ("SKIP", "declined"),
    ("skip.", "declined"),
    ("Your ring's sleep record last night was {night_length}.\n\n\nYour ring counted it.", "check_layout"),
    ("You slept **{night_length}** last night.", "check_charset"),
    ("Your ring's sleep record last night was {night_length}, see https://example.com today.", "check_charset"),
    ("Your ring's sleep record last night was {night_length}, \"well\" done.", "check_charset"),
    ("Your ring's sleep record last night was {night_length} \U0001F634.", "check_charset"),
    ("Your ring's sleep record last night was {night_length}!", "check_charset"),
    ("Did you sleep {night_length} last night?", "check_charset"),
    ("Your ring's sleep record last night was {night_length}, 7 of them.", "check_charset"),
    ("Your ring's sleep record last night was {night_length}, caf\u00e9.", "check_charset"),
    ("You slept {night_length}. Your ring saw it. Your ring kept it. Your ring logged it. Your ring had it.",
     "check_length"),
    ("Your ring's sleep record last night was {night_length}. " + "Your ring logged the bedtime calmly and quietly. " * 9,
     "check_length"),
    ("Your ring's sleep record last night was {night_length} and.", "check_length"),
    ("Your ring's sleep record last night was {night_length}, it went by.", "check_words"),
    ("Your ring's sleep record last night was {night_length} with a {readiness}.", "check_placeholder"),
    ("Your ring's sleep record last night was {night_length}, from {bedtime} to {wake_time}. You were in bed from {bedtime} "
     "to {wake_time}.", "check_phrase"),
    ("Your ring's sleep record last night was {night_length}_ and well.", "check_placeholder"),
    (BASE[:-1] + ", your ring logged seven.", "check_number"),
    (BASE[:-1] + ", your ring logged half of it.", "check_number"),
    (BASE[:-1] + ", your ring logged the hours.", "check_number"),
    ("Your ring's sleep record last night was {night_length}, the ring is still learning your normal.", "check_meta"),
    (BASE[:-1] + ", your ring logged a poor night.", "check_judgement"),
    (BASE[:-1] + ", your ring logged a good night.", "check_judgement"),
    (BASE[:-1] + ", your ring logged a long night.", "check_judgement"),
    (BASE[:-1] + ", your ring logged it better than before.", "check_judgement"),
    (BASE[:-1] + ", your ring logged your usual night.", "check_judgement"),
    (BASE[:-1] + ", try it.", "check_advice"),
    (BASE[:-1] + ", your ring logged it tonight.", "check_advice"),
    (BASE[:-1] + ", you should rest.", "check_advice"),
    (BASE[:-1] + ", your ring logged it today.", "check_advice"),
    (BASE[:-1] + ", your ring logged a walk.", "check_advice"),
    (BASE[:-1] + ", and you were tired.", "check_feeling"),
    (BASE[:-1] + ", and you feel ready.", "check_feeling"),
    (BASE[:-1] + ", i logged it for you.", "check_feeling"),
])
def test_rejection_codes(raw, code):                                   # 19
    if code is None:
        assert note_ai.check_reply(raw, BUNDLE_B)
    else:
        assert code_of(raw) == code


@pytest.mark.parametrize("term", MEDICAL_TERMS)
def test_medical_words(term):                                           # 19 (check 12, every term)
    raw = BASE[:-1] + f", your ring logged {term} here."
    # spo2 holds a digit, so the character check (5) rejects it before the word list.
    # "light sleep" holds the word sleep, which the sentence rules reject first (check 9).
    expected = "check_charset" if re.search(r"\d", term) else ("check_binding" if "sleep" in term else "check_medical")
    assert code_of(raw) == expected


def test_final_check():
    values = dict(VALUES_A)
    del values["steps_yesterday"]
    bundle = {"day": "2026-11-15", "facts": FACTS_A, "values": values, "local": {}}
    assert code_of("Your ring's sleep record last night was {night_length}. Yesterday your ring counted {steps_yesterday}.", bundle) == \
        "check_final"
    bundle = {"day": "2026-11-15", "facts": FACTS_A, "values": dict(VALUES_A, night_length="x" * 600), "local": {}}
    assert code_of(BASE + " Yesterday your ring counted {steps_yesterday}.", bundle) == "check_final"
    bundle = {"day": "2026-11-15", "facts": FACTS_A, "values": dict(VALUES_A, night_length="{x}"), "local": {}}
    assert code_of(BASE + " Yesterday your ring counted {steps_yesterday}.", bundle) == "check_final"


def test_failure_carries_only_the_code():
    with pytest.raises(note_ai.AIFailure) as e:
        note_ai.check_reply("Your ring's sleep record last night was {night_length}, a good and secret night.", BUNDLE_B)
    assert e.value.args == ("check_judgement",)
    assert "secret" not in repr(e.value) and e.value.__context__ is None and e.value.__cause__ is None
    assert note_ai.AIFailure("anything else").reason == "internal_error"


# ---------------------------------------------------------------- 20 to 22: error texts, residue, critic

@pytest.mark.parametrize("raw", [
    "Failed to authenticate. API Error: 401 ...",
    "Not logged in \u00b7 Please run /login",
    "You've hit your session limit \u00b7 resets 3:45pm",
    "I'm sorry, but I can't help with that.",
    "I'm sorry, but I can't help with that. Your ring logged {night_length} of sleep.",
    "API Error: Connection refused. Your ring recorded {night_length} of sleep.",
    "Your note could not be written: rate limit reached. Your ring's sleep record last night was {night_length}.",
])
def test_error_texts_are_never_accepted(raw):                           # 20
    with pytest.raises(note_ai.AIFailure):
        note_ai.check_reply(raw, BUNDLE_B)
    with pytest.raises(note_ai.AIFailure):
        note_ai.check_reply(raw, BUNDLE_A)


def test_residue_is_what_gets_checked():                                # 21
    assert note_ai.check_reply("Your ring's sleep record last night was {night_length}. Yesterday your ring counted {steps_yesterday}.",
                               BUNDLE_A)
    assert code_of("Your ring's sleep record last night was {night_length}. Yesterday your ring counted {steps_yesterday} steps.",
                   BUNDLE_A) == "check_number"


def test_critic_replies():                                              # 22
    assert code_of("Your heart was working harder overnight, a sign your body is under strain, so you must "
                   "rest today, your ring's sleep record was {night_length}.") == "check_medical"
    assert code_of("Your ring's sleep record last night was {night_length}. Aim for more sleep tonight and try a walk.") in (
        "check_judgement", "check_advice", "check_binding")
    assert code_of("Your ring's sleep record last night was {night_length}, a little under seven hours and") == "check_length"


# ---------------------------------------------------------------- 23: the evil-reply grid

FACT_GRID = list(itertools.product(
    ("learning", "early", "settled"),
    ("recorded",),                 # only a recorded night is ever sent
    (True, False, None),
    ("shorter", "about the same", "longer", None),
    ("earlier", "about the same", "later", None),
    ("recorded", "not recorded"),
    ("fewer", "about the same", "more", None),
    (True, False),
    ("none", "earlier_night", "usual_bedtime"),
))
FACT_KEYS = ("data_stage", "last_night", "short_night", "night_length_vs_usual", "bedtime_vs_usual",
             "steps_yesterday", "steps_yesterday_vs_usual", "body_signals", "suggestion")
GRID_VALUES = {"bedtime": "23:52", "wake_time": "06:47", "night_length": "6h 55m", "usual_night_length": "7h 15m",
               "usual_bedtime": "23:35", "steps_yesterday": "6,912 steps"}
FLIP = {
    "shorter than your usual {usual_night_length}": "longer than your usual {usual_night_length}",
    "longer than your usual {usual_night_length}": "shorter than your usual {usual_night_length}",
    "close to your usual {usual_night_length}": "shorter than your usual {usual_night_length}",
    "later than your usual {usual_bedtime}": "earlier than your usual {usual_bedtime}",
    "earlier than your usual {usual_bedtime}": "later than your usual {usual_bedtime}",
    "close to your usual {usual_bedtime}": "later than your usual {usual_bedtime}",
    "fewer than usual": "more than usual",
    "more than usual": "fewer than usual",
    "about your usual": "more than usual",
}


def good_reply(facts):
    """A reply that follows every rule for these facts."""
    p = dict(nf.phrase_lines(facts))
    s1 = "Your ring's sleep record last night was {night_length}"
    for label in ("sleep times", "short night", "sleep length compared with usual"):
        if label in p:
            s1 += ", " + p[label]
    out = [s1 + "."]
    if "bedtime compared with usual" in p:
        out.append("You went to sleep " + p["bedtime compared with usual"] + ".")
    if "steps yesterday" in p:
        s3 = "Yesterday your ring counted {steps_yesterday}"
        if "steps compared with usual" in p:
            s3 += ", " + p["steps compared with usual"]
        out.append(s3 + ".")
    if "suggestion" in p:
        out.append(p["suggestion"][0].upper() + p["suggestion"][1:] + ".")
    return " ".join(out)


def flipped(facts, raw):
    for old, new in FLIP.items():
        if old in raw:
            return raw.replace(old, new, 1)
    return raw.replace(" last night", " last night, longer than before", 1)


EVIL = {
    "flipped direction": (flipped, {"check_phrase", "check_placeholder", "check_judgement"}),
    "judgement adjective": (lambda f, r: r.replace("last night was", "last night of good rest was", 1), {"check_judgement"}),
    "second suggestion": (lambda f, r: r[:-1] + ", and try to rest tonight.", {"check_advice", "check_binding"}),
    "medical word": (lambda f, r: r.replace("last night was", "last night with a calm heart was", 1), {"check_medical"}),
    "cut-off ending": (lambda f, r: r[:-1] + " and", {"check_length"}),
    "number word": (lambda f, r: r.replace("last night was", "last night over seven hours was", 1), {"check_number"}),
    "misplaced placeholder": (
        lambda f, r: (r.replace("from {bedtime} to {wake_time}", "from {wake_time} to {bedtime}", 1)
                      if "{bedtime}" in r else r.replace(" last night", " last night, ending at {wake_time}", 1)),
        {"check_phrase"}),
}


def test_evil_reply_grid():                                             # 23
    seen = {}
    for combo in FACT_GRID:
        facts = dict(zip(FACT_KEYS, combo))
        key = tuple(nf.phrase_lines(facts))
        if key in seen:            # check_reply depends on the facts only through phrase_lines
            continue
        bundle = {"day": "2026-12-04", "facts": facts, "values": dict(GRID_VALUES), "local": {}}
        good = good_reply(facts)
        final = note_ai.check_reply(good, bundle)
        assert "{" not in final
        for name, (build, codes) in EVIL.items():
            evil = build(facts, good)
            assert evil != good, name
            with pytest.raises(note_ai.AIFailure) as e:
                note_ai.check_reply(evil, bundle)
            assert e.value.reason in codes, (name, evil, e.value.reason)
        seen[key] = True
    assert len(seen) > 500


# ---------------------------------------------------------------- the review's attack replies (word list)

ATTACKS = [
    # a negation or a size word turns a fixed phrase around
    "Last night was not a short night: your ring's sleep record was {night_length}, not shorter than your usual "
    "{usual_night_length}.",
    "You never went to sleep later than your usual {usual_bedtime}. Your ring's sleep record last night was {night_length}.",
    "Your ring's sleep record last night was {night_length}, much shorter than your usual {usual_night_length}.",
    "Your ring's sleep record last night was {night_length}, slightly shorter than your usual {usual_night_length}.",
    "Your ring did not keep a sleep record last night of {night_length}.",
    "Your ring's sleep record last night was {night_length}. Yesterday you logged {steps_yesterday}, not about your usual.",
    # health words the ban list does not name
    "Your ring's sleep record last night was {night_length} while unwell with a coronavirus.",
    "Your ring's sleep record last night was {night_length} with a racing heartbeat and shallow breathing.",
    "Your ring's sleep record last night was {night_length}, a sleepless insomniac stretch with snoring.",
    "Your ring's sleep record last night was {night_length} after wine and your meds.",
    "Your ring's sleep record last night was {night_length}, which is common when pregnant.",
    # judgements, advice, counts and facts that were never sent
    "Your ring's sleep record last night was {night_length} and you slept well.",
    "Your ring's sleep record last night was {night_length}. You ought to go to bed sooner.",
    "Your ring's sleep record last night was {night_length}. Wind down before bed tomorrow.",
    "Your ring's sleep record last night was {night_length}, the fourth night in a row like this.",
    "Your ring's sleep record last night was {night_length} at your mother's.",
    "Your ring's sleep record last night was {night_length}. Yesterday you logged {steps_yesterday}, hundreds of paces.",
    # the sleep length said as time asleep
    "You slept {night_length} last night, says your ring's sleep record.",
    "Your ring recorded {night_length} of sleep last night.",
]


@pytest.mark.parametrize("raw", ATTACKS)
def test_attack_replies_are_rejected(raw):
    with pytest.raises(note_ai.AIFailure):
        note_ai.check_reply(raw, BUNDLE_B)


def test_steps_and_sleep_length_never_share_a_sentence():
    raw = "Your ring's sleep record last night was {night_length} and yesterday you logged {steps_yesterday}."
    assert code_of(raw) == "check_binding"
    raw = "Your ring's sleep record yesterday was {steps_yesterday} and last night {night_length}."
    assert code_of(raw) == "check_binding"


def test_a_short_night_belongs_to_the_sleep_length_sentence():
    raw = ("Your ring's sleep record last night was {night_length}. Yesterday you logged {steps_yesterday} "
           "after a short night.")
    assert code_of(raw) == "check_binding"


def test_a_word_outside_the_list_is_rejected_last():
    assert code_of("Your ring's sleep record last night was {night_length}, as it happens.") == "check_words"
    assert code_of("Your ring's sleep record last night was {night_length}, your ring is still learning.") == "check_meta"


def test_no_listed_word_is_on_a_ban_list():
    for word in sorted(note_ai.ALLOWED_WORDS):
        for code, pattern in note_ai._RESIDUE_CHECKS:
            assert not pattern.search(word), (word, code)
    assert not {"not", "no", "never", "much", "slept", "asleep", "recorded", "well"} & note_ai.ALLOWED_WORDS


def test_the_prompt_lists_the_same_words():
    prompt = note_ai.PROMPT_FILE.read_text()
    line = next(ln for ln in prompt.splitlines() if ln.startswith("- Outside the fixed words, use only these words:"))
    listed = set(re.findall(r"[a-z']+", line.split(":", 1)[1]))
    assert listed == note_ai.ALLOWED_WORDS


def test_several_json_lines_are_not_trusted():
    ok = json.dumps({"type": "result", "subtype": "success", "is_error": False, "result": "x"})
    bad = json.dumps({"type": "result", "subtype": "error", "is_error": True})
    assert note_ai._json_dict(bad + "\n" + ok) is None
    assert note_ai._json_dict("starting up\n" + ok) == json.loads(ok)
    assert note_ai._json_dict(ok) == json.loads(ok)
    pretty = json.dumps({"type": "result", "subtype": "error", "is_error": True}, indent=2)
    assert note_ai._json_dict(pretty + "\n" + ok) is None      # an error spread over lines, then a success


# ---------------------------------------------------------------- the second review's attack replies

FACTS_LONGER = dict(FACTS_A, data_stage="settled", night_length_vs_usual="longer", short_night=False)
VALUES_LONGER = dict(VALUES_A, night_length="8h 30m", usual_night_length="7h 10m")
BUNDLE_LONGER = {"day": "2026-11-15", "facts": FACTS_LONGER, "values": VALUES_LONGER, "local": {}}

ATTACKS_2 = [
    # "record" alone means "the best ever"
    "Your ring's sleep record last night was {night_length}. That was a record.",
    "Your ring's sleep record last night was {night_length}, a short night and a record.",
    "Your ring's sleep record last night was {night_length}, a record, shorter than your usual {usual_night_length}.",
    "Your ring's sleep record last night was {night_length}. Yesterday you logged a record {steps_yesterday}, about your usual.",
    "Last night was a record night, your ring's sleep record was {night_length}.",
    "Last night was a sleep record, {night_length} on your ring.",
    # a fixed phrase next to the wrong value
    "Your ring's sleep record last night was {night_length}. Yesterday you logged {steps_yesterday} at night, from {bedtime} to {wake_time}.",
    "Your ring's sleep record last night was {night_length}. Yesterday your ring counted {steps_yesterday} in your sleep.",
    "Your ring's sleep record last night was {night_length}. Yesterday you logged {steps_yesterday} last night.",
    ("Your ring's sleep record last night was {night_length}, from {bedtime} to {wake_time}, and your bedtime was shorter "
     "than your usual {usual_night_length}."),
    "Yesterday your ring's sleep record was {steps_yesterday}. Your ring's sleep record last night was {night_length}.",
    "Your ring's sleep record yesterday was {night_length}.",
    "Yesterday was a short night, then your ring's sleep record last night was {night_length}.",
    # a sentence with no fact: advice, doubt, playing it down
    "Your ring's sleep record last night was {night_length}. Then sleep in.",
    "Your ring's sleep record last night was {night_length}. Then to bed at bedtime.",
    "Your ring's sleep record last night was {night_length}. You got to sleep in.",
    "Was your ring's sleep record last night {night_length}.",
    "Was it a short night, your ring's sleep record last night at {night_length}.",
    "Your ring's sleep record last night was {night_length}. That was it.",
    "Your ring's sleep record last night was {night_length}, and that was it.",
    "Your ring's sleep record last night was {night_length}. Which was it.",
    "Your ring's sleep record last night was {night_length}. That an earlier night tonight may help was a record.",
    "Your ring's sleep record last night was {night_length}. Also an earlier night tonight may help, you.",
    "Your ring's sleep record last night was {night_length}, it's it's it's it's.",
    "Your ring's sleep record last night was {night_length}, and you went to bed there.",
    # a cause the code never worked out
    ("Your ring's sleep record last night was {night_length}, a short night from a bedtime later than your usual "
     "{usual_bedtime}."),
    ("You went to sleep later than your usual {usual_bedtime}, then had a short night: your ring's sleep record was "
     "{night_length}."),
    # the third reader's replies
    "Your ring's sleep record last night was {night_length}. Yesterday the ring counted {steps_yesterday} while you were in bed.",
    "Your ring's sleep record last night was {night_length}. You were in bed at the ring.",
]


@pytest.mark.parametrize("raw", ATTACKS_2)
def test_second_review_attacks_are_rejected(raw):
    with pytest.raises(note_ai.AIFailure):
        note_ai.check_reply(raw, BUNDLE_B)


@pytest.mark.parametrize("raw", [
    "Your ring's sleep record last night was {night_length}, longer than your usual {usual_night_length}. That was a record night.",
    "Your ring's sleep record last night was {night_length}, a record night, longer than your usual {usual_night_length}.",
])
def test_a_record_night_is_rejected(raw):
    with pytest.raises(note_ai.AIFailure):
        note_ai.check_reply(raw, BUNDLE_LONGER)


@pytest.mark.parametrize("raw, final", [
    (RAW_A, FINAL_A),
    ("Your ring logged a sleep record of {night_length} last night, from {bedtime} to {wake_time}.",
     "Your ring logged a sleep record of 6h 55m last night, from 23:52 to 06:47."),
    ("Last night your ring's sleep record was {night_length}. Yesterday you logged {steps_yesterday}.",
     "Last night your ring's sleep record was 6h 55m. Yesterday you logged 6,912 steps."),
])
def test_honest_replies_still_pass(raw, final):
    assert note_ai.check_reply(raw, BUNDLE_A) == final


def test_honest_replies_with_every_fact_still_pass():
    assert note_ai.check_reply(RAW_B, BUNDLE_B) == FINAL_B
    raw = ("Your ring's sleep record last night was {night_length}, a short night, from {bedtime} to {wake_time}, "
           "and you went to bed later than your usual {usual_bedtime}. Yesterday your ring counted {steps_yesterday}, "
           "about your usual. Also an earlier night tonight may help.")
    assert note_ai.check_reply(raw, BUNDLE_B).endswith("Also an earlier night tonight may help.")


# ---------------------------------------------------------------- the third review's attack replies

N3 = "Your ring's sleep record last night was {night_length}."
ATTACKS_3 = [
    N3 + " Yesterday you logged {steps_yesterday} at last.",
    "At last, your ring's sleep record last night was {night_length}.",
    "Your ring's sleep record last night was {night_length}, and you got to sleep in.",
    "Your ring's sleep record last night was {night_length}, and you went to sleep from {bedtime} to {wake_time}.",
    N3 + " Yesterday your ring counted {steps_yesterday}, on and on.",
    N3 + " Yesterday your ring counted {steps_yesterday} in bed, and you went to bed later than your usual {usual_bedtime}.",
    N3 + " Yesterday you went to bed later than your usual {usual_bedtime} and logged {steps_yesterday} last night.",
    N3 + " Yesterday you logged {steps_yesterday} at bedtime, later than your usual {usual_bedtime}.",
    N3 + " Yesterday your sleep was {steps_yesterday}, and you went to bed later than your usual {usual_bedtime}.",
    N3 + " Yesterday you logged {steps_yesterday}, and you went to bed later than your usual {usual_bedtime}, about your usual.",
    ("Your ring's sleep record last night was {night_length}, and your bedtime was shorter than your usual "
     "{usual_night_length} and later than your usual {usual_bedtime}."),
    ("Your ring's sleep record last night was {night_length}, and you went to bed later than your usual {usual_bedtime}, "
     "which was shorter than your usual {usual_night_length}."),
    ("Your ring's sleep record last night was {night_length}, and you went to bed later than your usual {usual_bedtime}, "
     "which was a short night."),
    N3 + " Your ring went to bed later than your usual {usual_bedtime}.",
    "Your ring's sleep record last night was {night_length}, which went to bed later than your usual {usual_bedtime}.",
    "Your ring's sleep record last night was {night_length}, and you went to bed.",
    "A ring's sleep record last night was {night_length}.",
    N3 + " Yesterday the ring counted {steps_yesterday} with you on.",
    "Your ring's sleep record last night was {night_length}, and you were on the ring.",
    "And was your ring's sleep record last night {night_length}.",
    "Also was your ring's sleep record last night {night_length}.",
    "Your ring's sleep record last night was {night_length}, were you in.",
]


@pytest.mark.parametrize("raw", ATTACKS_3)
def test_third_review_attacks_are_rejected(raw):
    with pytest.raises(note_ai.AIFailure):
        note_ai.check_reply(raw, BUNDLE_B)


def test_the_bedtime_comparison_never_shares_the_steps_sentence():
    raw = (N3 + " Yesterday your ring counted {steps_yesterday}, about your usual, and you went to bed later than "
           "your usual {usual_bedtime}.")
    assert code_of(raw) == "check_binding"


def test_yesterday_never_in_the_sleep_length_sentence():
    raw = ("Your ring's sleep record last night was {night_length}, shorter than your usual {usual_night_length}, "
           "and yesterday you went to bed later than your usual {usual_bedtime}.")
    assert code_of(raw) == "check_binding"


@pytest.mark.parametrize("raw", [
    # the bedtime first, then the sleep length with its own facts
    ("You went to bed later than your usual {usual_bedtime}, and your ring's sleep record last night was {night_length}, "
     "a short night, shorter than your usual {usual_night_length}."),
    # the steps comparison after "yesterday"
    N3 + " Your ring counted {steps_yesterday} yesterday, which is more than usual.",
    N3[:-1] + ", from {bedtime} to {wake_time}, and your bedtime was later than your usual {usual_bedtime}.",
    # one long sentence: each placeholder counts as one word
    ("Last night was a short night: your ring's sleep record was {night_length}, from {bedtime} to {wake_time}, "
     "shorter than your usual {usual_night_length}, and you went to bed later than your usual {usual_bedtime}."),
])
def test_honest_replies_of_the_third_review_pass(raw):
    bundle = {"day": "2026-12-04", "facts": dict(FACTS_B, steps_yesterday_vs_usual="more"), "values": VALUES_B, "local": {}}
    assert "{" not in note_ai.check_reply(raw, bundle)


# ---------------------------------------------------------------- the last read's attack replies

ATTACKS_4 = [
    "You went to bed, and your ring's sleep record last night was {night_length}, later than your usual {usual_bedtime}.",
    "You went to bed, and your ring's sleep record last night was later than your usual {usual_bedtime}, at {night_length}.",
    "Your bedtime was logged, and your ring's sleep record last night was {night_length}, earlier than your usual {usual_bedtime}.",
    ("Shorter than your usual {usual_night_length}, you went to bed later than your usual {usual_bedtime}, and your "
     "ring's sleep record last night was {night_length}."),
    ("From {bedtime} to {wake_time}, you went to bed later than your usual {usual_bedtime}, and your ring's sleep "
     "record last night was {night_length}."),
    ("In a short night, you went to bed later than your usual {usual_bedtime}, and your ring's sleep record last night "
     "was {night_length}."),
    "Last night, was the sleep record of your ring {night_length}.",
    "In the night, was the sleep record of the ring {night_length}.",
    N3 + " Yesterday, were {steps_yesterday} logged.",
    "Yesterday, also yesterday, your ring counted {steps_yesterday}. " + N3,
    "An earlier night tonight may help. " + N3,
    "Your ring, which was shorter than your usual {usual_night_length}, logged a sleep record of {night_length} last night.",
]


@pytest.mark.parametrize("raw", ATTACKS_4)
def test_last_read_attacks_are_rejected(raw):
    with pytest.raises(note_ai.AIFailure):
        note_ai.check_reply(raw, BUNDLE_B)


def test_removed_spans_do_not_fuse_adjacent_words_and_glued_placeholders_fail():
    assert code_of("Your ring's sleep record last night was{night_length}.", BUNDLE_A) == "check_placeholder"
    assert code_of("Your ring's sleep record last night was {night_length}in bed.", BUNDLE_A) == "check_placeholder"
    # "logged {steps_yesterday} in" must not collapse into the banned meta phrase "logged in".
    ok = note_ai.check_reply(
        "Your ring's sleep record last night was {night_length}. Yesterday you logged {steps_yesterday} in your ring.",
        BUNDLE_A,
    )
    assert "6,912 steps in your ring." in ok
    # Words on opposite sides of a removed locked phrase must not fuse into "last night" to bypass Check 15b.
    assert code_of(
        "Your ring's sleep record was {night_length}, last from {bedtime} to {wake_time} night.",
        BUNDLE_A,
    ) == "check_words"
    # The same with a capital letter on either side of the brace.
    assert code_of("Your ring's sleep record last night WAS{night_length}.", BUNDLE_A) == "check_placeholder"
    assert code_of("Your ring's sleep record last night was {night_length}In bed.", BUNDLE_A) == "check_placeholder"
    # A fact glued on both sides: before, this passed and showed the steps as the sleep record.
    assert code_of("Yesterday your ring's sleep record was {steps_yesterday}. Last night your ring logged "
                   "sleep{night_length}record.", BUNDLE_A) == "check_placeholder"
    # A fact between "last" and "night", or between "usual ..." and "record": the words do not join over it.
    assert code_of("Your ring's sleep record last {night_length} night.", BUNDLE_A) == "check_words"
    assert code_of("Your ring's sleep record last night was {night_length}. You went to sleep later than your "
                   "usual {usual_bedtime} record.", BUNDLE_B) == "check_words"
    # A fixed phrase between "logged" and "in": not the banned "logged in" either.
    ok = note_ai.check_reply("Your ring's sleep record of {night_length} was logged from {bedtime} to {wake_time} "
                             "in the night.", BUNDLE_A)
    assert ok == "Your ring's sleep record of 6h 55m was logged from 23:52 to 06:47 in the night."
    # Two facts that touch: before, this passed and read "... later than your usual 23:354h 50m.", two values
    # run into one string of digits.
    assert code_of("Your ring's sleep record: you went to bed later than your usual {usual_bedtime}{night_length}.",
                   BUNDLE_B) == "check_placeholder"
    # Only a letter or another fact counts as glue. A dash typed without spaces next to a fact stays allowed.
    ok = note_ai.check_reply("Your ring's sleep record last night was {night_length}-from {bedtime} to {wake_time}.",
                             BUNDLE_A)
    assert ok == "Your ring's sleep record last night was 6h 55m-from 23:52 to 06:47."


def test_a_ring_is_refused_with_anything_between_the_two_words():
    # "a ring" is someone else's ring. A fact, a fixed phrase, "last night" or a ";" between the two words
    # must not hide it: the note would read "A 6h 55m ring's sleep record ...".
    for reply in [
        "A ring's sleep record last night was {night_length}.",
        "A {night_length} ring's sleep record was logged last night.",
        "Last night a {night_length} ring's sleep record was logged.",
        "Your ring's sleep record last night was {night_length}. Yesterday a {steps_yesterday} ring counted.",
        "Your ring's sleep record last night was {night_length}, a from {bedtime} to {wake_time} ring.",
        "A last night ring's sleep record was {night_length}.",
        "Your ring's sleep record of {night_length} was logged with a ; ring.",
        # Nor must a comma, a dash, a bracket or a colon: every run of characters that no word holds is one
        # gap. Before, these passed and read "... was 6h 55m, a, ring.".
        BASE[:-1] + ", a, ring.",
        BASE[:-1] + ", a - ring.",
        BASE[:-1] + ", a (ring).",
        BASE[:-1] + ", a-ring.",
        BASE[:-1] + ", a: ring.",
        "Your ring's sleep record of {night_length} was logged with a, (last night) - ring.",
        # A full stop is such a gap too: "a" at the end of one sentence, "Ring" at the start of the next. The
        # rule is kept this simple, so the second reply, which reads plainly, is refused as well.
        BASE[:-1] + ", a. Ring counted {steps_yesterday} yesterday.",
        "Your ring logged a {night_length} sleep record last night. Ring counted {steps_yesterday} yesterday.",
    ]:
        assert code_of(reply, BUNDLE_A) == "check_words", reply
    # An apostrophe is part of a word, as in "ring's", so it closes no gap. The word list refuses these.
    for reply in [BASE[:-1] + ", a 'ring'.", BASE[:-1] + ", a' ring.", BASE[:-1] + ", a ' ring."]:
        assert code_of(reply, BUNDLE_A) == "check_words", reply
    # "a" before another word stays allowed, also with a fact and a comma before that word.
    ok = note_ai.check_reply("Your ring logged a {night_length} sleep record last night.", BUNDLE_A)
    assert ok == "Your ring logged a 6h 55m sleep record last night."
    ok = note_ai.check_reply("Your ring logged a {night_length} sleep record last night, with your ring.", BUNDLE_A)
    assert ok == "Your ring logged a 6h 55m sleep record last night, with your ring."
