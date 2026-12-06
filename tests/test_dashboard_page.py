"""The Mac's page, run. Each test builds a real page with build_dashboard from made-up data, runs the page's
own script under node against a small stand-in for the browser, and looks at what the page drew.
tests/test_dashboard.py pins the template's text; these tests pin what that text does.

node is no dependency of this project. Without node on PATH every test here is skipped, and the pins of
the template's text in tests/test_dashboard.py still run. All data here is made up."""
import copy
import json
import os
import re
import shutil
import subprocess
from datetime import date, datetime, time, timedelta

import pytest

import build_dashboard as B
import store
import test_note_dashboard as TN        # tests/ is on sys.path under pytest (no __init__.py)
from test_note_facts import DAY_A, add_prior, db_a

NODE = shutil.which("node")
DAY = date(2026, 11, 15)

# ---------- the harness: a stand-in browser, then the page's own script, then a report ----------
# The stand-in holds only what the page's script touches. Elements are plain objects that keep what the
# page writes into them, Chart records what the page asks Chart.js to draw, and the clock is the test's.
# IDS (the ids in the page's markup), CLOCK and CANNOT_MAKE are set by page() in a line before this text.
STAND_IN = r"""
const made = [], destroyed = [], errors = [], listeners = [];
const RealDate = Date;
Date = class extends RealDate { constructor(...given){ super(...(given.length ? given : [CLOCK])); } };
const element = (id, tag) => ({id, tag, innerHTML: '', textContent: '', style: {}, children: [], kids: [], options: [],
  append(...kids){ this.kids.push(...kids); },                                     // the note card is built this way
  // the menu of days: like a browser's, it shows its first option until another is chosen
  add(option){ this.options.push(option); if(this.options.length === 1) this.value = option.value; }});
const els = Object.fromEntries(IDS.map(id => [id, element(id)]));                        // the page's own ids
const written = () => Object.values(els).map(e => e.innerHTML).join('');
const document = {
  documentElement: {},
  // a canvas inside markup the page wrote (the trend charts) is found, as a browser would find it
  getElementById: id => els[id] ?? (written().includes(`id="${id}"`) ? element(id) : null),
  createElement: tag => element('', tag),
};
const getComputedStyle = () => ({getPropertyValue: name => name.replace('--', '#')});    // --ink reads "#ink"
const matchMedia = () => ({addEventListener: (_, heard) => listeners.push(heard)});
function Option(text, value){ this.text = text; this.value = value; }
class Chart {     // as in Chart.js, a chart holds its canvas until it is destroyed, also one that could not be finished
  static getChart(canvas){ return canvas?.chart; }
  constructor(canvas, config){
    if(canvas.chart) throw new Error('Canvas is already in use.');
    Object.assign(this, {id: canvas.id, canvas, config}); canvas.chart = this;
    if(CANNOT_MAKE(canvas)) throw new Error('made-up failure');
    made.push(canvas.id);
  }
  destroy(){ if(this.canvas.chart === this) delete this.canvas.chart; destroyed.push(this.id); }
}
const window = {Chart};
console.error = (...said) => errors.push(said.map(String).join(' '));
"""
REPORT = r"""
;(() => {
  const each = read => Object.fromEntries(Object.entries(els).map(([id, e]) => [id, read(e)]));
  const tree = e => [e.tag, e.textContent, e.kids.map(tree)];
  process.stdout.write(JSON.stringify({
    html: each(e => e.innerHTML), text: each(e => e.textContent), display: each(e => e.style.display ?? ''),
    note: els.note.hidden === false ? els.note.kids.map(tree) : null,          // null: the card stayed hidden
    charts: Object.fromEntries(Object.entries(charts).map(([id, chart]) => [id, chart.config])),   // the page's list
    made, destroyed, errors, listeners: listeners.length,
    day: sel.value, days: sel.options.map(o => o.value), prev: !els.prev.disabled, next: !els.next.disabled,
  }));
})();
"""


COULD_NOT = '<div class="empty">This part of the page could not be drawn.</div>'


def page(data, then="", tz="UTC", clock=None, sound=True, cannot_make="false"):
    """Builds the page for `data`, runs its script, then `then` (JavaScript: what a person does next), and
    returns what the page drew. `tz` is the browser's time zone and `clock` its time (default: the minute
    the page was built). The page draws each part on its own and reports a part it could not draw; such a
    report fails the test here, unless the test is about such a part and passes sound=False. `cannot_make`
    (JavaScript about `canvas`) says which chart the stand-in for Chart.js begins and cannot finish."""
    if NODE is None:
        pytest.skip("node is not installed")
    markup, script = B.render(data).rsplit("<script>", 1)           # the page's own script is its last one
    ids = re.findall(r'id="([^"]+)"', markup.rsplit("<body>", 1)[1])
    given = (f"const IDS = {json.dumps(ids)}, CLOCK = {json.dumps(clock or data['generated_at'])}, "
             f"CANNOT_MAKE = canvas => {cannot_make};")
    done = subprocess.run([NODE, "-"], input=given + STAND_IN + script.rsplit("</script>", 1)[0] + then + REPORT,
                          capture_output=True, text=True, env={**os.environ, "TZ": tz})
    assert done.returncode == 0, done.stderr[-3000:]                # the script, or `then`, threw
    got = json.loads(done.stdout)
    if sound:
        assert got["errors"] == [] and COULD_NOT not in "".join(got["html"].values()), got["errors"]
    return got


def build(db, day=DAY, now=None, **more):
    return B.build_data(db, day, link_csv=False, now=now or datetime.combine(day, time(12)), **more)


def night(db, *stages, start=datetime(2026, 11, 14, 23, 0), end=None):
    """Stores one night. `stages` are (name, minutes), one after the other from `start`. A stage of no
    minutes still takes a minute of the clock, because the rows of a night are stored by their start."""
    t, rows = start, []
    for name, minutes in stages:
        rows.append((t, name, minutes))
        t += timedelta(minutes=max(minutes, 1))
    store.upsert_sleep(db, [{"start": start, "end": end or t, "stages": rows}])


def bars(got):
    """The sleep chart's bars, left to right: (x, y, width, colour, hover text)."""
    found = re.findall(r'<rect x="([^"]*)" y="([^"]*)" width="([^"]*)"[^>]*fill="var\(--([^)]*)\)">'
                       r"<title>([^<]*)</title>", got["html"]["hyp"])
    return [(float(x), float(y), float(w), colour, title) for x, y, w, colour, title in found]


def hour_marks(got):
    return re.findall(r'text-anchor="middle">([^<]*)</text>', got["html"]["hyp"])


def battery_tiles(got):
    """The four tiles of the battery card: {label: (value, unit, the small line under it)}."""
    found = re.findall(r'<div class="l">([^<]*)</div><div class="v"[^>]*>([^<]*)<small> ([^<]*)</small></div>\s*'
                       r'<div class="d">(?:<span class="flat">([^<]*)</span>)?', got["html"]["batTiles"])
    return {label: (value, unit, line) for label, value, unit, line in found}


@pytest.fixture(scope="module")
def demo(tmp_path_factory):
    """The data of the demo page for 2026-03-14 (21 days). Tests that change it take a copy."""
    import demo_data
    day = date(2026, 3, 14)
    return build(demo_data.build(tmp_path_factory.mktemp("demo") / "demo.db", today=day), day)


# ---------- the whole page ----------
ALL_CHARTS = ["cNight", "cSteps", "cDay"] + [f"t{i}" for i in range(9)] + ["tBat", "cDrain", "cLink"]


def test_the_demo_page_draws_every_part_on_every_day(demo):
    got = page(demo)
    assert got["errors"] == []
    assert got["made"] == ALL_CHARTS and got["destroyed"] == [] and sorted(got["charts"]) == sorted(ALL_CHARTS)
    assert got["day"] == "2026-03-14" and got["days"][0] == "2026-03-14" and len(got["days"]) == 21
    assert (got["prev"], got["next"]) == (True, False)
    html = got["html"]
    assert html["scores"].count('<section class="card s4">') == 3 and "R09 · <b>21</b> days" in html["meta"]
    assert len(bars(got)) == len(demo["days"][-1]["hypnogram"]) > 10 and got["text"]["sleepWin"] == "22:59 → 05:35"
    assert html["tiles"].count('class="tile"') == 5 and set(battery_tiles(got)) == {"Level", "Drain", "Time left",
                                                                                   "Linked today"}
    assert "5,816</span>" in html["act"] and html["trends"].count("<canvas") == 10
    assert got["text"]["lowHr"] == "lowest 51 bpm at 02:29"
    assert [kid[0] for kid in got["note"]][:2] == ["h2", "p"] and got["note"][1][1] == demo["note"]["text"]
    assert got["listeners"] == 1                    # the page listens for a change of light or dark
    # someone steps back through every day, forward once, then switches the system to dark
    walked = page(demo, then="for(let i=1; i<days.length; i++) $('prev').onclick();"
                             "$('next').onclick(); listeners[0]();")
    assert walked["errors"] == [] and walked["day"] == walked["days"][-2]
    assert (walked["prev"], walked["next"]) == (True, True)
    assert sorted(walked["charts"]) == sorted(ALL_CHARTS)       # still one chart for each canvas


def test_a_page_without_a_note_keeps_the_card_hidden_and_draws_the_rest(demo):
    data = {**demo, "note": None}
    got = page(data)
    assert got["note"] is None and got["errors"] == [] and got["made"] == ALL_CHARTS


# ---------- the sleep chart ----------
def test_a_stage_without_minutes_is_left_out_of_the_sleep_chart():
    db = store.connect(":memory:")
    night(db, ("light", 60), ("awake", 0), ("deep", 120), ("awake", -5))
    got = page(build(db))
    assert [(title, round(x + width)) for x, _, width, _, title in bars(got)] == [("light 60 min", 333),
                                                                                 ("deep 120 min", 1000)]
    assert "NaN" not in got["html"]["hyp"] and "Infinity" not in got["html"]["hyp"]


def test_a_night_with_no_minute_in_any_stage_says_no_sleep_recorded():
    db = store.connect(":memory:")
    night(db, ("light", 420), start=datetime(2026, 11, 13, 23, 0))             # the day before: a night
    night(db, ("light", 0), ("awake", -3), end=datetime(2026, 11, 15, 6, 0))    # the page's day: no minute of sleep
    got = page(build(db), then="$('prev').onclick(); $('next').onclick();")
    assert got["day"] == "2026-11-15" and got["errors"] == []
    assert "No sleep recorded for this night." in got["html"]["hyp"] and bars(got) == []
    assert got["text"]["sleepWin"] == ""           # not the times of the night that was shown before


def test_a_stage_named_like_an_object_property_is_drawn_as_light_sleep():
    db = store.connect(":memory:")
    night(db, ("constructor", 60), ("toString", 60), ("__proto__", 60), ("deep", 60))
    got = page(build(db))
    assert [(y, colour) for _, y, _, colour, _ in bars(got)] == [(72, "light")] * 3 + [(102, "deep")]
    assert "NaN" not in got["html"]["hyp"] and got["errors"] == []


@pytest.mark.parametrize("zone", ["UTC", "America/Chicago", "Australia/Lord_Howe"])
def test_the_hour_marks_are_the_stored_times_in_any_browser_zone(zone):
    """The ring's clock does not jump when a country changes its clocks, and neither do the stored times."""
    db = store.connect(":memory:")
    night(db, ("light", 452), start=datetime(2026, 10, 31, 23, 22))     # the night the US clocks went back
    got = page(build(db, date(2026, 11, 1)), tz=zone)
    assert hour_marks(got) == ["00:22", "01:22", "02:22", "03:22", "04:22", "05:22", "06:22"]
    assert got["text"]["sleepWin"] == "23:22 → 06:54"
    db = store.connect(":memory:")
    night(db, ("light", 420), start=datetime(2026, 3, 7, 22, 33))       # and the night they went forward
    assert hour_marks(page(build(db, date(2026, 3, 8)), tz=zone)) == ["23:33", "00:33", "01:33", "02:33", "03:33",
                                                                    "04:33"]


def test_a_first_stage_time_the_page_cannot_read_costs_the_sleep_chart_its_hour_marks_and_nothing_else():
    """The tools store a stage's time without an offset, and the page reads it as such. A time with an offset
    comes through build_data as it is stored, and the page cannot read it: the bars need the lengths of the
    stages only and are drawn, the hour marks are left out, and every other part is as on any other page."""
    def two_nights(offset=""):
        db = store.connect(":memory:")
        night(db, ("light", 200), ("deep", 100), ("rem", 120), start=datetime(2026, 11, 13, 23, 10))
        night(db, ("light", 180), ("deep", 90), ("light", 150))
        for evening in (datetime(2026, 11, 13, 23, 30), datetime(2026, 11, 14, 23, 30)):   # something for each part
            store.upsert_series(db, "hr", [(evening + timedelta(minutes=30 * i), 55 + i) for i in range(10)])
            store.upsert_series(db, "stress", [(evening + timedelta(hours=10 + i), 30 + i) for i in range(3)])
            store.upsert_steps(db, [(evening + timedelta(hours=11), 4000, 3000, 150)])
        firsts = db.execute("UPDATE sleep_stages SET ts = ts || ? WHERE ts IN ('2026-11-13T23:10', '2026-11-14T23:00')",
                            (offset,))
        assert firsts.rowcount == 2
        return build(db)

    plain, odd = two_nights(), two_nights("+00:00")
    assert [d["hypnogram"][0][0] for d in odd["days"]] == ["2026-11-13T23:10+00:00", "2026-11-14T23:00+00:00"]
    marks = [["00:00", "01:00", "02:00", "03:00", "04:00", "05:00"], ["00:10", "01:10", "02:10", "03:10", "04:10",
                                                                       "05:10"]]
    # the page as it opens, then a step to the day before, then back
    for then, hours in zip(("", "$('prev').onclick();", "$('prev').onclick(); $('next').onclick();"),
                           (marks[0], marks[1], marks[0])):
        want, got = page(plain, then), page(odd, then)          # page() fails if a part was not drawn
        assert hour_marks(want) == hours and hour_marks(got) == []
        assert bars(got) == bars(want) and len(bars(got)) == 3
        want["html"]["hyp"] = re.sub(r"<line [^>]*/><text [^>]*>[^<]*</text>", "", want["html"]["hyp"])
        assert got == want                                      # the same page, but for the hour marks
    for stamp in ("soon", None):                                # no times at all (build_data would stop at these)
        other = copy.deepcopy(plain)
        other["days"][-1]["hypnogram"][0] = [stamp, "light", 180]
        got = page(other)
        assert hour_marks(got) == [] and bars(got) == bars(page(plain))


def test_the_key_of_the_sleep_chart_and_the_stage_tiles_say_rem_in_capitals():
    db = store.connect(":memory:")
    night(db, ("light", 240), ("deep", 70), ("rem", 90), ("awake", 20))
    hyp = page(build(db))["html"]["hyp"]
    assert re.findall(r"</span>(\w+)</span>", hyp) == ["Awake", "REM", "Light", "Deep"]     # the key under the chart
    assert re.findall(r"</span>(\w+)</div>", hyp) == ["Deep", "REM", "Light", "Awake"]      # the four tiles


# ---------- charts ----------
def test_every_chart_has_the_pages_tooltip_colours_and_only_through_the_day_shows_a_legend(demo):
    charts = page(demo)["charts"]
    assert len(charts) == 15
    for name, chart in charts.items():
        plugins = chart["options"]["plugins"]
        assert plugins["tooltip"] == {"backgroundColor": "#card", "titleColor": "#ink", "bodyColor": "#ink",
                                      "borderColor": "#line", "borderWidth": 1}, name
        assert plugins["legend"]["display"] is (name == "cDay"), name
    assert charts["cDay"]["options"]["plugins"]["legend"]["labels"]["color"] == "#mute"
    # a chart's own scales still arrive
    assert charts["cDay"]["options"]["scales"]["y1"]["position"] == "right"
    battery_scale = charts["tBat"]["options"]["scales"]["y"]
    assert (battery_scale["min"], battery_scale["max"]) == (0, 100)


def test_a_chart_with_nothing_to_show_is_taken_away_and_none_is_made_in_its_place():
    db = store.connect(":memory:")       # yesterday has readings for the three charts of a day, today has none
    yesterday = datetime(2026, 11, 14)
    night(db, ("light", 420), start=datetime(2026, 11, 13, 23, 0))
    store.upsert_series(db, "hr", [(yesterday + timedelta(hours=2), 52), (yesterday + timedelta(hours=3), 55)])
    store.upsert_steps(db, [(yesterday + timedelta(hours=10), 900, 40000, 700)])
    store.upsert_series(db, "stress", [(yesterday + timedelta(hours=11), 30)])
    data, of_a_day = build(db), ["cNight", "cSteps", "cDay"]
    got = page(data)
    assert got["day"] == "2026-11-15" and got["errors"] == []
    assert [c for c in got["made"] if c in of_a_day] == []          # nothing to show: no chart is made
    assert [got["display"][c] for c in of_a_day] == ["none"] * 3
    got = page(data, then="$('prev').onclick(); $('next').onclick();")
    assert [c for c in got["made"] if c in of_a_day] == of_a_day and got["destroyed"] == of_a_day
    assert not set(of_a_day) & set(got["charts"])                   # the page no longer lists them
    got = page(data, then="$('prev').onclick(); $('next').onclick(); $('prev').onclick();")
    assert [c for c in got["made"] if c in of_a_day] == of_a_day * 2
    assert got["destroyed"] == of_a_day                             # each taken away once, not twice
    assert [got["display"][c] for c in of_a_day] == [""] * 3 and set(of_a_day) <= set(got["charts"])


# ---------- the activity card ----------
HOURS = [datetime(2026, 11, 15, 9 + h) for h in range(7)]            # seven hours with 800 steps each


@pytest.mark.parametrize("kinds, line", [
    ({"steps": 800, "distance": 747, "calories": 44600}, "5.23 km · 312 kcal · 7 active h"),
    ({"steps": 800, "calories": 44600}, "312 kcal · 7 active h"),
    ({"steps": 800, "distance": 747}, "5.23 km · 7 active h"),
    ({"steps": 800}, "7 active h"),
    ({"steps": 100, "distance": 0, "calories": 0}, "0.00 km · 0 kcal · 0 active h"),
], ids=["everything", "no distance", "no calories", "steps only", "zeros"])
def test_the_activity_line_names_only_what_the_day_has(kinds, line):
    db = store.connect(":memory:")
    for kind, value in kinds.items():
        store.upsert_series(db, kind, [(t, value) for t in HOURS])
    got = page(build(db))
    assert re.search(r'font-size:13px">([^<]*)</div>', got["html"]["act"]).group(1) == line
    assert f"{kinds['steps'] * 7:,}</span>" in got["html"]["act"]


# ---------- the battery card ----------
def test_linked_today_counts_todays_samples_only():
    def tile(samples):
        db = store.connect(":memory:")
        db.executemany("INSERT INTO link_log VALUES (?,?,?)", samples)
        return battery_tiles(page(build(db)))["Linked today"]

    def every_five_minutes(day, count):            # from 09:00, linked each time
        return [(f"{day}T{9 + i // 12:02d}:{i % 12 * 5:02d}", 1, 1) for i in range(count)]

    earlier, today = every_five_minutes("2026-11-14", 87), every_five_minutes("2026-11-15", 37)
    assert tile(earlier + today) == ("3.1", "h", "")
    assert tile(earlier) == ("–", "", "no samples today")         # not the 7.3 h of the day before
    assert tile([]) == ("–", "", "logger not running yet")


DRAIN_HINT = "needs two battery readings off the charger in the last 48 hours"


def test_the_drain_tile_gives_a_rate_with_its_unit_or_says_what_it_needs():
    def tile(readings, **more):                    # the Drain tile, and the number of bars in the chart below it
        db = store.connect(":memory:")
        for when, level in readings:
            store.add_battery(db, when, level, False, "sync")
        got = page(build(db, **more))
        return battery_tiles(got)["Drain"], len(got["charts"]["cDrain"]["data"]["labels"])

    recent = [(datetime(2026, 11, 14, 8), 90), (datetime(2026, 11, 14, 20), 84), (datetime(2026, 11, 15, 8), 78)]
    assert tile(recent) == (("0.5", "%/h", ""), 2)
    older = [(when - timedelta(days=5), level) for when, level in recent]
    assert tile(older) == (("–", "", DRAIN_HINT), 2)           # bars below, but no reading in the last 48 hours
    assert tile([]) == (("–", "", DRAIN_HINT), 0)
    # a rate from 44 hours ago on a page whose chart starts later (one day): a rate, no bars, and no hint
    two_days_ago = [(datetime(2026, 11, 13, 10), 90), (datetime(2026, 11, 13, 22), 84)]
    assert tile(two_days_ago, days=1) == (("0.5", "%/h", ""), 0)


# ---------- the score cards and the note ----------
def test_todays_activity_is_in_progress_until_the_ring_was_read_at_21_or_later():
    def label(last_sync, day=DAY):
        db = store.connect(":memory:")
        store.upsert_steps(db, [(datetime(2026, 11, 15, 10), 9000, 0, 0), (datetime(2026, 11, 14, 10), 9000, 0, 0)])
        db.execute("INSERT INTO sync_runs (synced_at, battery, notes) VALUES (?, 80, '')", (last_sync,))
        got = page(build(db, now=datetime(2026, 11, 15, 22, 30)), then=f"sel.value='{day}'; sel.onchange();")
        return re.search(r'<h2>Activity</h2>.*?<div class="lbl"[^>]*>([^<]*)</div>', got["html"]["scores"],
                         re.S).group(1)

    assert label("2026-11-15T19:35") == "In progress"           # an evening snapshot, looked at at 22:30
    assert label("2026-11-15T21:10") != "In progress"
    assert label("2026-11-15T19:35", day="2026-11-14") != "In progress"      # a day that is over


def test_the_note_card_shows_the_last_sentence_as_build_data_worked_it_out(tmp_path):
    db = db_a(tmp_path)                            # a stored note with the reply's words, written after one night
    store.save_note(db, {**TN._as_computed(db, TN._ai_row(DAY_A), DAY_A), "fixed": TN.FIXED_A})
    add_prior(db, DAY_A, 2)                        # two older nights arrive later
    got = page(build(db, DAY_A))
    paragraphs = [text for tag, text, _ in got["note"] if tag == "p"]
    assert paragraphs[:2] == [TN.AI_TEXT, TN.FIXED_3]
    assert paragraphs[-1] == "Wellness note, not medical advice."
    assert not any("changed after this note was written" in p for p in paragraphs)
    assert [tag for tag, _, _ in got["note"]] == ["h2", "p", "p", "p", "p", "details", "details"]


# ---------- text from the database ----------
def test_text_from_the_database_is_drawn_as_text(demo):
    data, bad = copy.deepcopy(demo), '<img src=x onerror="alert(1)">'
    today = data["days"][-1]
    today["hypnogram"][0] = [today["hypnogram"][0][0], bad, today["hypnogram"][0][2]]
    today["insights"] = {k: bad for k in today["insights"]}
    today["range_text"] = {k: bad for k in today["range_text"]}
    data.update(battery_label=bad, last_sync=bad)
    data["battery"][-1][1] = bad
    got = page(data)
    assert got["errors"] == []
    assert not any("<img" in drawn for drawn in got["html"].values())
    shown = "&lt;img src=x onerror=&quot;alert(1)&quot;&gt;"
    assert got["html"]["meta"].count(shown) == 2 and got["html"]["scores"].count(shown) >= 3
    assert shown in got["html"]["hyp"] and shown in got["html"]["trends"] and shown in got["html"]["batTiles"]


# ---------- a part that cannot be drawn ----------
PARTS = {    # part of the page: (the place where it says so, its charts, the day's texts in its heading)
    "scores": ("scores", [], []), "sleep": ("hyp", [], ["sleepWin"]), "night": ("nightEmpty", ["cNight"], ["lowHr"]),
    "vitals": ("tiles", [], []), "activity": ("act", ["cSteps"], []), "day": ("dayEmpty", ["cDay"], []),
    "trends": ("trends", [f"t{i}" for i in range(9)] + ["tBat"], []), "battery": ("batTiles", ["cDrain", "cLink"], []),
}
# What a person does to reach the fault, and what next. The page opens on the newest day with trends of 7 days.
OLDEST, NEWEST = "sel.value=days[0].date; sel.onchange();", "sel.value=days[days.length-1].date; sel.onchange();"
DAYS_30, DAYS_7 = ("$('range').onclick({target: {dataset: {n: '%d'}}});" % n for n in (30, 7))
STEPS = {part: (OLDEST, NEWEST) for part in PARTS} | {"trends": (DAYS_30, DAYS_7), "battery": ("", "listeners[0]();")}


def spoiled(data, part):
    """A copy of `data` in which the oldest day (the battery card: the whole page) holds something that one
    part of the page cannot draw, and that no other part reads on the way there. build_data writes none of
    these."""
    data = copy.deepcopy(data)
    day = data["days"][0]
    if part == "scores":
        day["readiness"] = None                                 # a day without one of its three scores
    elif part == "sleep":
        day["hypnogram"][2] = None                              # a stage that is not a row
    elif part == "night":
        for reading in day["intraday"]["hr"]:
            reading[1] = None                                   # heart rate readings without a value
    elif part == "vitals":
        day["baseline"] = {"resting_hr": {"m": None, "sd": 1.0, "n": 3}}        # an average that is not a number
    elif part == "activity":
        day["metrics"]["steps"] = {"toLocaleString": None}      # a step count that is not a number
    elif part == "day":
        day["intraday"]["stress"][0][0] = None                  # a reading without a time
    elif part == "trends":
        day["metrics"] = None                                   # a day without measurements, in the 30 days only
    elif part == "battery":
        data["link_hours"] = [[None, 3.0]]                      # a day of link samples without a date
    return data


def apart_from(got, part):
    """What the page drew, without one part: its place, its charts and the day's texts in its heading."""
    place, charts, texts = PARTS[part]
    return {"html": {k: v for k, v in got["html"].items() if k != place},
            "text": {k: v for k, v in got["text"].items() if k not in texts},
            "charts": {k: v for k, v in got["charts"].items() if k not in charts},
            **{k: got[k] for k in ("display", "note", "listeners", "day", "days", "prev", "next")}}


@pytest.mark.parametrize("part", list(PARTS))
def test_a_part_that_cannot_be_drawn_says_so_and_every_other_part_is_drawn(demo, part):
    (place, charts, texts), (there, onward) = PARTS[part], STEPS[part]
    bad = spoiled(demo, part)
    want, got = page(demo, there), page(bad, there, sound=False)
    assert len(got["errors"]) == 1 and "TypeError" in got["errors"][0]          # the reason, for the console
    assert got["html"][place] == (f'<section class="card s12">{COULD_NOT}</section>' if part == "scores" else COULD_NOT)
    # nothing of what the part showed before is left: no chart, and no text of the other day in its heading
    assert not set(charts) & set(got["charts"]) and [got["text"][t] for t in texts] == [""] * len(texts)
    its_made = [c for c in got["made"] if c in charts]
    assert sorted(its_made) == sorted(c for c in got["destroyed"] if c in charts)       # each one made is taken away
    assert len(its_made) == (1 if part == "battery" else len(charts))          # the battery card fails at its second
    assert set(charts) <= set(want["charts"]) and all(want["text"][t] for t in texts)   # the page without a fault
    assert apart_from(got, part) == apart_from(want, part)      # every other part is as on the page without a fault
    want, got = page(demo, there + onward), page(bad, there + onward, sound=False)
    if part == "battery":       # it reads no day, so drawn once more it says the same, and still has no chart
        assert len(got["errors"]) == 2 and got["html"][place] == COULD_NOT and not set(charts) & set(got["charts"])
        assert apart_from(got, part) == apart_from(want, part)
    else:                       # the newest day, or 7 days of trends: the part is drawn again
        assert len(got["errors"]) == 1
        assert all(got[k] == want[k] for k in ("html", "text", "display", "charts", "day", "prev", "next"))


def test_a_chart_that_could_not_be_made_does_not_keep_its_part_from_being_drawn_on_another_day(demo):
    """Chart.js keeps a canvas for a chart it began to make, and makes no other chart there until that one
    is destroyed. The page destroys it with the part, so the fault of one day does not stay for the next."""
    oldest_steps = "canvas.id === 'cSteps' && sel.value === days[0].date"     # the steps chart of the oldest day
    got = page(demo, OLDEST, sound=False, cannot_make=oldest_steps)
    assert got["html"]["act"] == COULD_NOT and len(got["errors"]) == 1 and "made-up failure" in got["errors"][0]
    assert "cSteps" not in got["charts"] and apart_from(got, "activity") == apart_from(page(demo, OLDEST), "activity")
    want, got = page(demo, OLDEST + NEWEST), page(demo, OLDEST + NEWEST, sound=False, cannot_make=oldest_steps)
    assert len(got["errors"]) == 1                              # and no second one: "Canvas is already in use"
    assert all(got[k] == want[k] for k in ("html", "text", "display", "charts", "day", "prev", "next"))
