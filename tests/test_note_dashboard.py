"""Morning note card on the dashboard (spec 8.1, tests 48 to 54). All data here is made up."""
import json
import re
import sys
from datetime import date, datetime, timedelta

import pytest

import build_dashboard as B
import note_facts
import store
import test_dashboard as TD          # tests/ is on sys.path under pytest (no __init__.py)
from test_note_facts import DAY_A, DAY_B, FIXED_A, PLAIN_A, PLAIN_B, add_prior, add_steps, db_a, db_b


def _data(html):
    return json.loads(re.search(r"const DATA = (.*?);\n", html).group(1))


def _note(db, today):
    return _data(B.build(db, today, link_csv=False))["note"]


PROMPT = "Join the fixed phrases into short sentences. Change no phrase."   # stand-in, not note_prompt.txt
SENT = ("Facts for this morning's note, worked out by a program on the person's own computer.\n"
        "Use these words exactly as written for each fact you mention:\n"
        "sleep length: {night_length}\n")
AI_TEXT = "Your ring's sleep record last night was 4h 50m, from 01:55 to 06:45."


def _ai_row(day, ai_text=AI_TEXT):
    return {"day": day.isoformat(), "created_at": f"{day.isoformat()}T07:58", "facts": {}, "note_values": {},
            "plain": PLAIN_B, "fixed": "", "source": "ai", "ai_text": ai_text, "reason": "ok",
            "sent": SENT, "sent_instructions": PROMPT, "sent_at": f"{day.isoformat()}T07:57"}


# 48
def test_plain_note_from_the_facts_when_no_row_is_stored(tmp_path):
    a = _note(db_a(tmp_path), DAY_A)
    assert a == {"day": "2026-11-15", "source": "plain", "text": PLAIN_A, "plain": PLAIN_A, "fixed": FIXED_A,
                 "reason": "none", "reason_text": "Nothing was sent to Claude for this note.", "sent": None, "sent_at": None,
                 "instructions": None, "newer": False, "fixed_day": False}
    b = _note(db_b(tmp_path), DAY_B)
    assert b["source"] == "plain" and b["reason"] == "none" and b["sent"] is None
    assert b["text"] == b["plain"] == PLAIN_B and b["fixed"] == ""


def test_a_stored_plain_note_follows_the_data_of_a_later_sync(tmp_path):
    """A stored plain note with nothing sent is worked out again when the facts change."""
    db = db_a(tmp_path)
    stale = {**_ai_row(DAY_A), "source": "plain", "ai_text": None, "reason": "logged_out", "sent": None,
             "sent_instructions": None, "sent_at": None, "plain": "The ring sent no sleep record for last night.",
             "fixed": ""}
    store.save_note(db, stale)
    n = _note(db, DAY_A)
    assert n["text"] == n["plain"] == PLAIN_A and n["fixed"] == FIXED_A
    assert n["reason"] == "logged_out" and n["newer"] is False


def _as_computed(db, row, day):
    """row with the facts and values the morning step would have stored from db as it is now."""
    b = note_facts.compute(db, day)
    return {**row, "facts": b["facts"], "note_values": {"values": b["values"], "local": b["local"]}}


def test_an_ai_note_keeps_its_words_and_says_when_newer_data_arrived(tmp_path):
    db = db_b(tmp_path)
    store.save_note(db, _as_computed(db, _ai_row(DAY_B), DAY_B))
    assert _note(db, DAY_B)["newer"] is False          # the facts and values are the same as now
    store.save_note(db, {**_as_computed(db, _ai_row(DAY_B), DAY_B), "plain": "Older wording of the same facts."})
    assert _note(db, DAY_B)["newer"] is False          # a change of wording alone is not newer data
    row = _as_computed(db, _ai_row(DAY_B), DAY_B)
    row["note_values"]["values"]["steps_yesterday"] = "7,000 steps"   # the morning saw fewer steps
    store.save_note(db, row)
    n = _note(db, DAY_B)
    assert n["text"] == AI_TEXT and n["newer"] is True


def test_a_reason_about_the_morning_data_is_replaced_when_the_night_arrives_later(tmp_path):
    db = db_a(tmp_path)
    for reason in ("nothing_to_send", "body_signals"):
        stale = {**_ai_row(DAY_A), "source": "plain", "ai_text": None, "reason": reason, "sent": None,
                 "sent_instructions": None, "sent_at": None, "plain": "The ring sent no sleep record for last night.",
                 "fixed": "", "facts": {"last_night": "missing"}}
        store.save_note(db, stale)
        n = _note(db, DAY_A)
        assert n["text"] == PLAIN_A and n["reason"] == "recomputed" and n["newer"] is False
        assert "worked out again" in n["reason_text"] and "Nothing was sent" in n["reason_text"]


def test_a_plain_note_whose_phrases_were_sent_keeps_its_words(tmp_path):
    """The fold shows what was sent, so the note above it must stay the one that goes with it."""
    db = db_a(tmp_path)
    row = {**_ai_row(DAY_A), "source": "plain", "ai_text": None, "reason": "check_words",
           "plain": "The morning's plain note.", "fixed": "", "facts": {"last_night": "missing"}}
    store.save_note(db, row)
    n = _note(db, DAY_A)
    assert n["text"] == "The morning's plain note." and n["reason"] == "check_words" and n["newer"] is True
    assert n["sent"] == SENT


def test_a_stored_note_is_shown_even_when_the_facts_cannot_be_worked_out(tmp_path, monkeypatch):
    db = db_b(tmp_path)
    store.save_note(db, _ai_row(DAY_B))
    def broken(*a, **k):
        raise RuntimeError("made-up failure")
    monkeypatch.setattr(note_facts, "compute", broken)
    n = _note(db, DAY_B)
    assert n["text"] == AI_TEXT and n["sent"] == SENT and n["newer"] is False
    assert _note(db_a(tmp_path), DAY_A) is None          # no stored row and no facts: no card


@pytest.mark.parametrize("part", ["compute", "plain_text", "fixed_sentence"])
def test_a_stored_plain_note_keeps_its_last_sentence_when_the_facts_cannot_be_worked_out(tmp_path, monkeypatch, part):
    """build_data works the last sentence under a stored note out again from the facts. When any part of
    the facts code fails there is nothing to work it out from, and the stored note stays as it is."""
    db = db_a(tmp_path)
    store.save_note(db, {**_as_computed(db, _ai_row(DAY_A), DAY_A), "source": "plain", "ai_text": None,
                         "reason": "engine_plain", "sent": None, "sent_instructions": None, "sent_at": None,
                         "plain": PLAIN_A, "fixed": "An older last sentence."})

    def broken(*a, **k):
        raise RuntimeError("made-up failure")
    monkeypatch.setattr(note_facts, part, broken)
    n = B.build_data(db, DAY_A, link_csv=False)["note"]
    assert n is not None
    assert n["text"] == PLAIN_A and n["fixed"] == "An older last sentence."
    assert n["reason"] == "engine_plain" and n["newer"] is False


# ---------- the last sentence under a stored note follows the nights; the note's own words stay ----------
MORNING = "The morning's plain note."
FIXED_3 = FIXED_A.replace("it has 1 night from", "it has 3 nights from")
MORE_STEPS = PLAIN_A.replace("6,912 steps", "7,000 steps")
NOT_SENT = {"sent": None, "sent_instructions": None, "sent_at": None}
STORED = {  # the rows the morning step can leave behind, and one it cannot (the page must cope with it too)
    "plain, nothing sent": {"source": "plain", "ai_text": None, "reason": "engine_plain", **NOT_SENT},
    "plain, phrases sent": {"source": "plain", "ai_text": None, "reason": "timeout"},
    "ai, phrases sent": {},
    "ai, nothing sent": NOT_SENT,
}
ROWS = [  # the stored note, what happened after it was written; then the text, last sentence and "data changed" shown
    ("plain, nothing sent", "nothing", MORNING, FIXED_A, False),
    ("plain, nothing sent", "older nights arrived", MORNING, FIXED_3, False),
    ("plain, nothing sent", "older nights arrived and a value changed", MORE_STEPS, FIXED_3, False),
    ("plain, nothing sent", "older nights arrived and the facts code fails", MORNING, FIXED_A, False),
    ("plain, nothing sent", "older nights arrived and the facts code cannot be loaded", MORNING, FIXED_A, False),
    ("plain, phrases sent", "nothing", MORNING, FIXED_A, False),
    ("plain, phrases sent", "older nights arrived", MORNING, FIXED_3, False),
    ("plain, phrases sent", "older nights arrived and a value changed", MORNING, FIXED_A, True),
    ("plain, phrases sent", "older nights arrived and the facts code fails", MORNING, FIXED_A, False),
    ("plain, phrases sent", "older nights arrived and the facts code cannot be loaded", MORNING, FIXED_A, False),
    ("ai, phrases sent", "nothing", AI_TEXT, FIXED_A, False),
    ("ai, phrases sent", "older nights arrived", AI_TEXT, FIXED_3, False),
    ("ai, phrases sent", "older nights arrived and a value changed", AI_TEXT, FIXED_A, True),
    ("ai, phrases sent", "older nights arrived and the facts code fails", AI_TEXT, FIXED_A, False),
    ("ai, phrases sent", "older nights arrived and the facts code cannot be loaded", AI_TEXT, FIXED_A, False),
    ("ai, nothing sent", "nothing", AI_TEXT, FIXED_A, False),
    ("ai, nothing sent", "older nights arrived", AI_TEXT, FIXED_3, False),
    ("ai, nothing sent", "older nights arrived and a value changed", AI_TEXT, FIXED_A, True),
    ("ai, nothing sent", "older nights arrived and the facts code fails", AI_TEXT, FIXED_A, False),
    ("ai, nothing sent", "older nights arrived and the facts code cannot be loaded", AI_TEXT, FIXED_A, False),
]


def _broken(*a, **k):
    raise RuntimeError("made-up failure")


@pytest.mark.parametrize("kind, later, text, fixed, newer", ROWS, ids=[f"{r[0]}; {r[1]}" for r in ROWS])
def test_the_last_sentence_under_a_stored_note_follows_the_nights(tmp_path, monkeypatch, kind, later, text, fixed,
                                                                 newer):
    """The last sentence counts nights, and older nights can arrive after the note was written. While the
    day's facts and values are the morning's, it is worked out again under every stored note, and the
    note's words, its reason and what was sent stay as stored. Once the facts or values changed, a note
    whose words are kept keeps the last sentence stored with them, and the page says the data changed.
    When the facts cannot be worked out at all, the stored note is shown as it is."""
    db = db_a(tmp_path)                      # one night: "it has 1 night from the last four weeks"
    store.save_note(db, {**_as_computed(db, _ai_row(DAY_A), DAY_A), "plain": MORNING, "fixed": FIXED_A,
                         **STORED[kind]})
    stored = store.note_for_day(db, DAY_A)
    if later != "nothing":
        add_prior(db, DAY_A, 2)              # two older nights: 3 nights now, the same facts and values
    if later.endswith("a value changed"):
        add_steps(db, DAY_A - timedelta(days=1), 7000)    # yesterday's steps, read again: 6,912 became 7,000
    if later.endswith("the facts code fails"):
        monkeypatch.setattr(note_facts, "compute", _broken)
    loaded = not later.endswith("cannot be loaded")
    if not loaded:
        monkeypatch.setitem(sys.modules, "note_facts", None)      # `import note_facts` now raises ImportError
    data = B.build_data(db, DAY_A, link_csv=False)
    n = data["note"]
    assert (n["text"], n["fixed"], n["newer"]) == (text, fixed, newer)
    assert n["source"] == stored["source"] and n["reason"] == stored["reason"]
    # the reason's sentence comes from the facts code too ('ok' has none): without that code the card goes without
    assert n["reason_text"] == (note_facts.REASON_TEXT.get(stored["reason"], "") if loaded else "")
    assert n["plain"] == (MORE_STEPS if text == MORE_STEPS else MORNING)
    assert (n["sent"], n["instructions"], n["sent_at"]) == (stored["sent"], stored["sent_instructions"],
                                                           stored["sent_at"])
    assert store.note_for_day(db, DAY_A) == stored        # building the page stores nothing
    # the phone's summary takes the note's text, never the last sentence
    assert B.today_payload(data)["note"] == {"day": "2026-11-15", "text": text, "newer_data": newer,
                                             "author": "claude" if stored["source"] == "ai" else "plain"}


def test_a_page_for_a_set_day_is_marked(tmp_path):
    db = db_a(tmp_path)
    assert _data(B.build(db, DAY_A, link_csv=False, now=datetime(2026, 11, 15, 12)))["note"]["fixed_day"] is True


def test_the_card_says_nothing_was_sent_unless_the_reason_already_says_so():
    js = _card_js()
    assert "/nothing (was|is) sent/i.test(n.reason_text||'')" in js
    said = [t for t in note_facts.REASON_TEXT.values() if re.search(r"(?i)nothing (was|is) sent", t)]
    assert len(said) >= 5      # those reasons already say it; every other reason gets the line
    assert not re.search(r"(?i)nothing (was|is) sent", note_facts.REASON_TEXT["logged_out"])
    assert "n.reason_text && !(n.sent && saysNothingSent)" in js   # never "nothing was sent" under what was sent


def test_building_the_page_stores_no_note(tmp_path):
    db = db_a(tmp_path)
    B.build(db, DAY_A, link_csv=False)
    assert store.note_for_day(db, DAY_A) is None


# 49
def test_stored_ai_row_is_shown_with_what_was_sent(tmp_path):
    db = db_b(tmp_path)
    store.save_note(db, _ai_row(DAY_B))
    n = _note(db, DAY_B)
    assert n["source"] == "ai" and n["text"] == AI_TEXT
    assert n["plain"] == PLAIN_B and n["sent"] == SENT and n["sent_at"] == "2026-12-04T07:57"
    assert n["instructions"] == PROMPT
    assert n["reason"] == "ok" and n["reason_text"] == ""


def test_stored_plain_row_shows_its_reason(tmp_path):
    db = db_b(tmp_path)
    store.save_note(db, {**_ai_row(DAY_B), "source": "plain", "ai_text": None, "reason": "logged_out",
                         "sent": None, "sent_instructions": None, "sent_at": None})
    n = _note(db, DAY_B)
    assert n["text"] == PLAIN_B and n["reason_text"] == note_facts.REASON_TEXT["logged_out"]
    assert n["sent"] is None and n["instructions"] is None


def test_only_the_row_for_the_built_day_is_used(tmp_path):
    db = db_b(tmp_path)
    store.save_note(db, _ai_row(DAY_B - timedelta(days=1)))
    n = _note(db, DAY_B)
    assert n["day"] == "2026-12-04" and n["source"] == "plain" and n["text"] == PLAIN_B


# 50
def test_empty_database_gives_the_missing_night_note():
    n = _note(store.connect(":memory:"), date(2026, 11, 13))
    assert n["text"].startswith("The ring sent no sleep record for last night.")
    assert n["source"] == "plain" and n["sent"] is None


# 51
def test_missing_note_module_does_not_stop_the_build(tmp_path, monkeypatch):
    monkeypatch.setitem(sys.modules, "note_facts", None)   # `import note_facts` now raises ImportError
    html = B.build(db_a(tmp_path), DAY_A, link_csv=False)
    data = _data(html)
    assert data["note"] is None
    assert data["days"][-1]["date"] == "2026-11-15"
    assert html.count(B.chart_js()) == 1 and html.rstrip().endswith("</html>")


def test_failing_note_code_does_not_stop_the_build(tmp_path, monkeypatch):
    def broken(db, today):
        raise RuntimeError("made-up failure")
    monkeypatch.setattr(note_facts, "compute", broken)
    html = B.build(db_a(tmp_path), DAY_A, link_csv=False)
    data = _data(html)
    assert data["note"] is None
    assert data["days"][-1]["date"] == "2026-11-15"
    assert html.count(B.chart_js()) == 1 and html.rstrip().endswith("</html>")


def test_unreadable_stored_row_does_not_stop_the_build(tmp_path):
    db = db_a(tmp_path)
    store.save_note(db, {**_ai_row(DAY_A), "facts": "{not json"})
    assert _note(db, DAY_A) is None


@pytest.mark.parametrize("values_column", ["[1]", '"words"', "7", "true"])
def test_a_stored_note_whose_values_are_not_a_table_stays_on_the_page(tmp_path, values_column):
    """The morning step stores the values as a table. A row whose column holds some other JSON was not
    written by it: its words are kept and marked as older than the data, or, for a plain note with
    nothing sent, worked out again. It used to take the whole card off the page."""
    db = db_a(tmp_path)
    store.save_note(db, {**_as_computed(db, _ai_row(DAY_A), DAY_A), "fixed": FIXED_A, "note_values": values_column})
    n = _note(db, DAY_A)
    assert n is not None
    assert (n["text"], n["fixed"], n["newer"], n["sent"]) == (AI_TEXT, FIXED_A, True, SENT)
    store.save_note(db, {**_as_computed(db, _ai_row(DAY_A), DAY_A), "source": "plain", "ai_text": None,
                         "reason": "engine_plain", **NOT_SENT, "plain": MORNING, "fixed": "",
                         "note_values": values_column})
    n = _note(db, DAY_A)
    assert (n["text"], n["fixed"], n["newer"]) == (PLAIN_A, FIXED_A, False)


# 52
def test_database_text_cannot_end_the_script(tmp_path):
    db = db_b(tmp_path)
    evil = "</script><img src=x onerror=alert(1)>"
    store.save_note(db, {**_ai_row(DAY_B, evil), "sent": evil, "sent_instructions": evil, "plain": evil})
    html = B.build(db, DAY_B, link_csv=False)
    assert html.count("</script>") == 2
    assert "<img" not in html
    n = _data(html)["note"]
    assert n["text"] == n["sent"] == n["instructions"] == evil


# 53
def _card_js():
    t = B.TEMPLATE
    assert t.count("/* note:start */") == 1 and t.count("/* note:end */") == 1
    return t.split("/* note:start */")[1].split("/* note:end */")[0]


def test_card_sets_text_with_textcontent_only():
    js = _card_js()
    assert "textContent" in js
    assert "innerHTML" not in js and "outerHTML" not in js and "insertAdjacentHTML" not in js
    assert "document.write" not in js and "eval(" not in js


def test_card_is_placed_and_called_once():
    t = B.TEMPLATE
    assert '<section class="card s12" id="note" hidden></section>' in t
    assert t.index('id="note"') < t.index('id="scores"')
    assert t.count("noteCard();") == 1
    assert t.index("noteCard();") < t.index("render(sel.value); trends(); batteryCard();")
    js = _card_js()
    assert "Wellness note, not medical advice." in js
    assert "Nothing was sent to Claude for this note." in js
    assert "catch (e) { box.hidden = true; }" in js


# 54: the existing page tests, run again here so it is plain that they hold with the card present
def test_demo_page_has_the_card(tmp_path):
    n = _data(TD._demo_html(tmp_path))["note"]
    assert n["day"] == "2026-03-14" and n["source"] == "plain" and n["sent"] is None
    assert n["text"].startswith("Your ring's sleep record last night was ")


def test_existing_page_tests_hold_with_the_card(tmp_path, monkeypatch):
    for name in "abc":
        (tmp_path / name).mkdir()
    TD.test_page_is_self_contained(tmp_path / "a")
    TD.test_chart_global_is_inlined_once(tmp_path / "b")
    TD.test_demo_with_fixed_today_is_reproducible(tmp_path / "c", monkeypatch)
