import json
import re
import sys
from datetime import date, datetime, time, timedelta
from html.parser import HTMLParser

import pytest

import build_dashboard as B
import store


def test_build_embeds_scores_and_escapes_script():
    db = store.connect(":memory:")
    store.upsert_steps(db, [(datetime(2026, 11, 13, 10), 9000, 0, 0)])
    store.upsert_sleep(db, [{"start": datetime(2026, 11, 12, 23), "end": datetime(2026, 11, 13, 7),
                             "stages": [(datetime(2026, 11, 12, 23), "light", 300), (None, "deep", 100),
                                        (None, "rem", 80)]}])
    db.execute("INSERT INTO sync_runs (synced_at, battery, notes) VALUES ('2026-11-13T08:00', 80, '</script>')")
    html = B.build(db, date(2026, 11, 13))
    data = json.loads(re.search(r"const DATA = (.*?);\n", html).group(1))
    today = data["days"][-1]
    assert today["date"] == "2026-11-13"
    assert today["metrics"]["steps"] == 9000
    assert today["sleep"]["score"] is not None and today["activity"]["score"] > 50
    assert data["last_battery"] == 80 and data["last_sync"] == "2026-11-13 08:00"
    assert html.count("</script>") == 2  # library tag + our tag, nothing injected


def test_build_empty_db_still_renders_today():
    html = B.build(store.connect(":memory:"), date(2026, 11, 13))
    assert '"date": "2026-11-13"' in html


def test_intraday_and_insights_present():
    db = store.connect(":memory:")
    store.upsert_series(db, "hr", [(datetime(2026, 11, 12, 23, 30), 61), (datetime(2026, 11, 13, 3), 52)])
    store.upsert_steps(db, [(datetime(2026, 11, 13, 9, 15), 500, 27390, 300)])
    store.upsert_series(db, "battery", [(datetime(2026, 11, 13, 8), 64)])
    data = json.loads(re.search(r"const DATA = (.*?);\n", B.build(db, date(2026, 11, 13))).group(1))
    d = data["days"][-1]
    assert [p[1] for p in d["intraday"]["hr"]] == [61, 52]       # includes the night before
    assert d["intraday"]["steps_hourly"][9] == 500
    assert d["intraday"]["kcal"] == 27.4
    assert set(d["insights"]) == {"sleep", "readiness", "activity"}
    assert data["battery"] == [["2026-11-13T08:00", 64.0]]


class _Refs(HTMLParser):
    """Collects tags and the attributes a browser would fetch from."""
    FETCH = {"src", "href", "srcset", "poster", "data", "action", "background", "formaction"}

    def __init__(self):
        super().__init__()
        self.scripts, self.fetched = [], []

    def handle_starttag(self, tag, attrs):
        if tag == "script":
            self.scripts.append(dict(attrs))
        self.fetched += [(tag, k, v) for k, v in attrs if k in self.FETCH and v]


def _demo_html(tmp_path, today="2026-03-14"):
    import demo_data
    db = demo_data.build(tmp_path / "demo.db", today=date.fromisoformat(today))
    return B.build(db, date.fromisoformat(today), link_csv=False)


def test_page_is_self_contained(tmp_path):
    html = _demo_html(tmp_path)
    p = _Refs()
    p.feed(html)
    assert len(p.scripts) == 2 and all("src" not in s for s in p.scripts)
    assert "<script src" not in html.lower() and "<link" not in html.lower()
    assert p.fetched == []          # nothing that a browser would load
    outside = html.replace(B.chart_js(), "")  # the library's comment mentions its homepage
    assert not re.search(r"https?://|//cdn|@import|url\(|<img|fetch\(|XMLHttpRequest", outside)


def test_chart_global_is_inlined_once(tmp_path):
    html = _demo_html(tmp_path)
    assert html.count("Chart.js v4.4.1") == 1
    assert html.count(B.chart_js()) == 1
    assert "__CHARTJS__" not in html and "__DATA__" not in html


def test_vendored_chart_js_is_safe_to_inline():
    js = B.CHART_JS.read_text(encoding="utf-8")
    assert B.check_inline_js(js) == js
    for bad in ("x='</script>'", "x='</SCRIPT '", "x='<!--'"):
        with pytest.raises(SystemExit):
            B.check_inline_js(bad)


def test_missing_chart_js_names_the_file(tmp_path, monkeypatch):
    monkeypatch.setattr(B, "CHART_JS", tmp_path / "vendor" / "chart.umd.js")
    B.chart_js.cache_clear()
    try:
        with pytest.raises(SystemExit, match="chart.umd.js"):
            B.chart_js()
    finally:
        B.chart_js.cache_clear()


def test_placeholders_cannot_affect_each_other():
    tpl = "<script>__CHARTJS__</script><script>const DATA = __DATA__;\n</script>"
    assert B.fill(tpl, "lib('__DATA__')", '"__CHARTJS__"') == \
        "<script>lib('__DATA__')</script><script>const DATA = \"__CHARTJS__\";\n</script>"
    # end to end: placeholder text in the data stays data
    db = store.connect(":memory:")
    store.upsert_sleep(db, [{"start": datetime(2026, 11, 12, 23), "end": datetime(2026, 11, 13, 7),
                             "stages": [(datetime(2026, 11, 12, 23), "__CHARTJS__ __DATA__", 300)]}])
    html = B.build(db, date(2026, 11, 13), link_csv=False)
    assert html.count(B.chart_js()) == 1
    data = json.loads(re.search(r"const DATA = (.*?);\n", html).group(1))
    assert data["days"][-1]["stage_totals"] == {"__CHARTJS__ __DATA__": 300}


def test_demo_with_fixed_today_is_reproducible(tmp_path, monkeypatch):
    def run(name):
        monkeypatch.setattr(B, "HERE", tmp_path)  # demo.db goes to the temp folder
        out = tmp_path / name
        monkeypatch.setattr(sys, "argv", ["build_dashboard.py", "--demo", "--today", "2026-03-14",
                                          "--out", str(out)])
        B.main()
        return out.read_bytes()
    a, b = run("a.html"), run("b.html")
    assert a == b
    assert b'"date": "2026-03-14"' in a


# ---------- baseline: 14 calendar days, computed in Python ----------
def _days(html):
    return {d["date"]: d for d in json.loads(re.search(r"const DATA = (.*?);\n", html).group(1))["days"]}


def _night_hr(db, day, bpm):
    store.upsert_series(db, "hr", [(datetime.combine(day, datetime.min.time()) + timedelta(hours=3), bpm)])


def test_baseline_is_mean_sd_and_count_of_the_14_days_before():
    db = store.connect(":memory:")
    today = date(2026, 10, 25)
    for back, bpm in ((1, 50), (5, 52), (14, 54), (15, 90)):  # day 15 is outside the window
        _night_hr(db, today - timedelta(days=back), bpm)
    _night_hr(db, today, 60)
    b = _days(B.build(db, today, link_csv=False))["2026-10-25"]["baseline"]
    assert b["resting_hr"]["n"] == 3
    assert b["resting_hr"]["m"] == pytest.approx(52.0)
    assert b["resting_hr"]["sd"] == pytest.approx(((4 + 0 + 4) / 3) ** 0.5)  # population SD
    assert b["hrv_night"] is None  # no HRV recorded


def test_gap_in_data_gives_no_baseline_from_older_days():
    db = store.connect(":memory:")
    today = date(2026, 10, 25)
    for day in (1, 2, 3):  # readings 22-24 days earlier, then nothing until today
        _night_hr(db, date(2026, 10, day), 52)
    _night_hr(db, today, 60)
    html = B.build(db, today, link_csv=False)
    days = _days(html)
    assert days["2026-10-25"]["baseline"]["resting_hr"] is None
    assert days["2026-10-25"]["readiness"]["calibrating"] is True  # the same answer as Readiness


def test_baseline_needs_three_days_with_a_value():
    db = store.connect(":memory:")
    today = date(2026, 10, 25)
    for back in (1, 2):
        _night_hr(db, today - timedelta(days=back), 52)
    assert _days(B.build(db, today, link_csv=False))["2026-10-25"]["baseline"]["resting_hr"] is None
    _night_hr(db, today - timedelta(days=3), 52)
    assert _days(B.build(db, today, link_csv=False))["2026-10-25"]["baseline"]["resting_hr"]["n"] == 3


def test_baseline_uses_days_before_the_built_range():
    db = store.connect(":memory:")
    today = date(2026, 10, 25)
    first = today - timedelta(days=6)  # first day of a 7-day build
    for back in (1, 2, 3):
        _night_hr(db, first - timedelta(days=back), 52)
    _night_hr(db, first, 55)
    days = _days(B.build(db, today, days=7, link_csv=False))
    assert days[first.isoformat()]["baseline"]["resting_hr"]["n"] == 3


def test_template_reads_the_python_baseline():
    assert "days.slice(Math.max(0,idx-14), idx)" not in B.TEMPLATE
    assert "days[idx]?.baseline?.[key]" in B.TEMPLATE


# ---------- strings from the database are escaped before innerHTML ----------
def test_template_escapes_database_strings():
    t = B.TEMPLATE
    assert "const esc = s =>" in t
    for sink in ("${esc(st)}", "${esc(DATA.battery_label||'–')}", "${esc(DATA.last_sync||'never')}",
                 "${esc(d.insights?.[key]||'')}", "${esc(v)}<small>", "esc(DATA.battery[DATA.battery.length-1][1])",
                 "${esc(PART[k]||k)}"):
        assert sink in t, sink
    for raw in ("<title>${st} ", "<b>${DATA.battery_label", "<b>${DATA.last_sync", "${d.insights?.[key]"):
        assert raw not in t, raw


def test_hostile_stage_name_is_inert_in_the_json():
    # checks the JSON encoding only; test_template_escapes_database_strings guards the page itself
    db = store.connect(":memory:")
    bad = '<img src=x onerror="window.__pwned=1">'
    store.upsert_sleep(db, [{"start": datetime(2026, 11, 12, 23), "end": datetime(2026, 11, 13, 7),
                             "stages": [(datetime(2026, 11, 12, 23), bad, 300)]}])
    html = B.build(db, date(2026, 11, 13), link_csv=False)
    assert "<img src=x" not in html
    assert _days(html)["2026-11-13"]["stage_totals"] == {bad: 300}


# ---------- battery projection: looks back from the build's "now" ----------
def _proj(html):
    return json.loads(re.search(r"const DATA = (.*?);\n", html).group(1))["battery_proj"]


def test_battery_projection_looks_back_from_the_given_now():
    db = store.connect(":memory:")
    day = date(2026, 3, 14)
    t0 = datetime(2026, 3, 13, 8)
    for hours, pct in ((0, 90), (12, 84), (24, 78)):  # 0.5 % per hour, off the charger
        store.add_battery(db, t0 + timedelta(hours=hours), pct, False, "sync")
    near = _proj(B.build(db, day, link_csv=False, now=datetime(2026, 3, 14, 12)))
    assert near["rate_pct_per_h"] == 0.5 and near["hours_left"] == 156.0
    # the same database built months later: nothing in the last 48 hours, so no rate
    late = _proj(B.build(db, day, link_csv=False, now=datetime(2026, 11, 15, 12)))
    assert late["rate_pct_per_h"] is None and late["hours_left"] is None


def test_battery_section_leaves_out_readings_after_now():
    db = store.connect(":memory:")
    t0 = datetime(2026, 3, 13, 8)
    for hours, pct in ((0, 90), (12, 84), (24, 78)):  # 0.5 % per hour in March
        store.add_battery(db, t0 + timedelta(hours=hours), pct, False, "sync")
    for hours, pct in ((0, 60), (2, 20)):  # months later: must not reach a page built for March
        store.add_battery(db, datetime(2026, 11, 14, 8) + timedelta(hours=hours), pct, False, "sync")
    store.record_run(db, datetime(2026, 3, 14, 8), "ok", 78, {})
    store.record_run(db, datetime(2026, 3, 14, 18), "ok", 75, {})  # the same day, after the page's clock
    store.record_run(db, datetime(2026, 11, 14, 8), "ok", 60, {})
    db.executemany("INSERT INTO link_log VALUES (?,?,?)", [
        ("2026-03-14T09:00", 1, 1), ("2026-03-14T13:00", 1, 1), ("2026-11-14T09:00", 1, 1)])
    html = B.build(db, date(2026, 3, 14), link_csv=False, now=datetime(2026, 3, 14, 12))
    data = json.loads(re.search(r"const DATA = (.*?);\n", html).group(1))
    assert data["battery_proj"]["rate_pct_per_h"] == 0.5 and data["battery_proj"]["hours_left"] == 156.0
    assert data["last_battery"] == 78 and data["battery_label"] == "78%"
    assert [t[:7] for t, _ in data["battery"]] == ["2026-03"] * 3
    assert all(t.startswith("2026-03") for t, _ in data["battery_rates"])
    assert data["last_sync"] == "2026-03-14 08:00"  # not 18:00 that day, not November
    assert data["link_hours"] == [["2026-03-14", round(5 / 60, 2)]]  # the 09:00 sample only


def test_page_clock_also_holds_for_a_database_without_battery_log_rows():
    db = store.connect(":memory:")  # older databases kept battery levels in the samples table
    store.upsert_series(db, "battery", [(datetime(2026, 3, 14, 8), 50), (datetime(2026, 3, 14, 18), 40),
                                        (datetime(2026, 11, 14, 8), 78)])
    store.record_run(db, datetime(2026, 11, 14, 8), "ok", 78, {})

    def build(now):
        html = B.build(db, date(2026, 3, 14), link_csv=False, now=now)
        return json.loads(re.search(r"const DATA = (.*?);\n", html).group(1))

    data = build(datetime(2026, 3, 14, 12))
    assert data["battery"] == [["2026-03-14T08:00", 50.0]]
    assert data["last_sync"] is None and data["last_battery"] is None  # the only sync came months later
    store.record_run(db, datetime(2026, 3, 14, 8), "ok", 50, {})
    data = build(datetime(2026, 3, 14, 12))
    assert data["last_sync"] == "2026-03-14 08:00" and data["last_battery"] == 50
    late = build(datetime(2026, 3, 14, 23))  # a later clock on the same day sees the 18:00 reading too
    assert late["battery"] == [["2026-03-14T08:00", 50.0], ["2026-03-14T18:00", 40.0]]


def test_a_sync_in_the_same_minute_as_the_build_is_shown():
    db = store.connect(":memory:")  # the morning order: sync, then build a few seconds later
    store.record_run(db, datetime(2026, 3, 14, 8, 0, 5), "ok", 64, {})
    store.add_battery(db, datetime(2026, 3, 14, 8, 0, 5), 64, False, "sync")
    html = B.build(db, date(2026, 3, 14), link_csv=False, now=datetime(2026, 3, 14, 8, 0, 40))
    data = json.loads(re.search(r"const DATA = (.*?);\n", html).group(1))
    assert data["last_sync"] == "2026-03-14 08:00" and data["last_battery"] == 64
    assert data["battery"] == [["2026-03-14T08:00", 64.0]]


def _spy_on_build(monkeypatch):
    seen, real = {}, B.build_data

    def spy(db, today, **kw):
        seen.update(kw, today=today)
        return real(db, today, **kw)

    monkeypatch.setattr(B, "build_data", spy)
    return seen


def test_today_flag_gives_the_battery_section_a_fixed_clock(tmp_path, monkeypatch):
    seen = _spy_on_build(monkeypatch)
    monkeypatch.setattr(B, "HERE", tmp_path)
    monkeypatch.setattr(sys, "argv", ["build_dashboard.py", "--demo", "--today", "2026-03-14"])
    B.main()
    assert seen["now"] == datetime(2026, 3, 14, 12)
    first = (tmp_path / "demo-dashboard.html").read_text()
    assert _proj(first) == {"rate_pct_per_h": 1.0, "hours_left": 96.0, "days_left": 4.0, "warn": False}
    B.main()
    assert (tmp_path / "demo-dashboard.html").read_text() == first  # a second build gives the same page


def test_demo_without_today_uses_noon_of_today_so_the_drain_tiles_are_filled_at_any_hour(tmp_path, monkeypatch):
    seen = _spy_on_build(monkeypatch)
    monkeypatch.setattr(B, "HERE", tmp_path)
    monkeypatch.setattr(sys, "argv", ["build_dashboard.py", "--demo"])
    B.main()
    assert seen["now"] == datetime.combine(seen["today"], time(12))
    assert _proj((tmp_path / "demo-dashboard.html").read_text())["rate_pct_per_h"] == 1.0


def test_normal_build_uses_the_real_clock(tmp_path, monkeypatch):
    seen = _spy_on_build(monkeypatch)
    db_path = tmp_path / "ring-copy.db"
    store.connect(str(db_path)).close()
    monkeypatch.setattr(sys, "argv", ["build_dashboard.py", "--db", str(db_path), "--out", str(tmp_path / "d.html")])
    B.main()
    assert seen["now"] is None  # build() then takes datetime.now()


# ---------- link logger CSV: read for the real dashboard, never for --demo ----------
def _link_csv(tmp_path, monkeypatch, today):
    csv_path = tmp_path / "link_log.csv"
    csv_path.write_text(f"{today.isoformat()}T09:00,1\n{today.isoformat()}T09:05,0\n")
    monkeypatch.setattr(store, "LINK_CSV", csv_path)


def test_normal_build_imports_link_csv(tmp_path, monkeypatch):
    today = date.today()
    _link_csv(tmp_path, monkeypatch, today)
    db_path = tmp_path / "ring-copy.db"
    store.connect(str(db_path)).close()
    monkeypatch.setattr(sys, "argv", ["build_dashboard.py", "--db", str(db_path), "--out", str(tmp_path / "d.html")])
    B.main()
    since = datetime.combine(today - timedelta(days=1), datetime.min.time())
    assert len(store.link_samples(store.connect(str(db_path)), since)) == 2


def test_demo_build_skips_link_csv(tmp_path, monkeypatch):
    _link_csv(tmp_path, monkeypatch, date(2026, 3, 14))
    monkeypatch.setattr(B, "HERE", tmp_path)
    monkeypatch.setattr(sys, "argv", ["build_dashboard.py", "--demo", "--today", "2026-03-14",
                                      "--out", str(tmp_path / "demo.html")])
    B.main()
    db = store.connect(str(tmp_path / "demo.db"))
    assert db.execute("SELECT COUNT(*) FROM link_log").fetchone()[0] == 0


# ---------- vendored Chart.js ----------
def test_unreadable_chart_js_names_the_file(tmp_path, monkeypatch):
    bad = tmp_path / "chart.umd.js"
    bad.write_bytes(b"\xff\xfe not utf-8")
    for path in (bad, tmp_path):  # undecodable, and a folder (OSError)
        monkeypatch.setattr(B, "CHART_JS", path)
        B.chart_js.cache_clear()
        try:
            with pytest.raises(SystemExit, match="cannot read .*vendor/README.md"):
                B.chart_js()
        finally:
            B.chart_js.cache_clear()


def test_source_map_comment_not_shipped(tmp_path):
    import hashlib
    raw = B.CHART_JS.read_bytes()
    assert b"sourceMappingURL" in raw  # the vendored file stays as published
    readme = (B.HERE / "vendor" / "README.md").read_text()
    assert hashlib.sha256(raw).hexdigest() in readme
    assert "sourceMappingURL" not in B.chart_js()
    assert "sourceMappingURL" not in _demo_html(tmp_path)


# ---------- today's Activity is "In progress" by the time the ring was read, not the clock ----------
def test_in_progress_is_judged_by_the_last_read_not_the_browser_clock():
    t = B.TEMPLATE
    assert "now.getHours()<21" not in t
    assert "activityInProgress(d.date,localDay,DATA.last_sync)" in t
    # build_dashboard hands the page the read time it judges by
    db = store.connect(":memory:")
    store.upsert_steps(db, [(datetime(2026, 11, 13, 10), 9000, 0, 0)])
    db.execute("INSERT INTO sync_runs (synced_at, battery, notes) VALUES ('2026-11-13T19:35', 80, '')")
    assert B.build_data(db, date(2026, 11, 13), link_csv=False)["last_sync"] == "2026-11-13 19:35"


def test_in_progress_rule_matches_the_phone():
    import shutil
    import subprocess
    node = shutil.which("node")
    if node is None:
        pytest.skip("node is not installed")
    fn = re.search(r"function activityInProgress\(.*?\n}\n", B.TEMPLATE, re.S).group(0)
    cases = [  # day, browser's day, last_sync, in progress (DashboardTests.testTodayIsFinalOnlyOnceItsStepsWereReadAfter21)
        ("2026-11-16", "2026-11-16", "2026-11-16 19:35", True),   # a 19:35 snapshot seen at 22:30
        ("2026-11-16", "2026-11-16", "2026-11-16 20:59", True),
        ("2026-11-16", "2026-11-16", "2026-11-16 21:00", False),
        ("2026-11-16", "2026-11-16", "2026-11-16 23:40", False),
        ("2026-11-16", "2026-11-16", None, True),                  # never read
        ("2026-11-16", "2026-11-16", "2026-11-15 22:10", True),   # read yesterday
        ("2026-11-16", "2026-11-16", "2026-11-16", True),         # not a time
        ("2026-11-15", "2026-11-16", None, False),                 # a past day is never in progress
        ("2026-11-15", "2026-11-16", "2026-11-16 07:42", False),
    ]
    script = fn + "const cases=" + json.dumps(cases) + ";\n" \
        "process.stdout.write(JSON.stringify(cases.map(c=>activityInProgress(c[0],c[1],c[2]))));"
    out = subprocess.run([node, "-e", script], capture_output=True, text=True, check=True).stdout
    assert json.loads(out) == [c[3] for c in cases]


STAGE_CASES = [  # stage, minutes, asleep, the page's line, tick (DashboardTests.testStages; made-up nights)
    ("deep", 78, 341, "23% · target 16%+", True),
    ("rem", 60, 400, "15% · target 20%+", False),
    ("light", 248, 400, "62% · target 3h+", True),
    ("awake", 7, 400, "2% · target < 30m", True),
    ("deep", 58, 360, "16% · target 16%+", True),     # a 6h night
    ("deep", 60, 540, "11% · target 16%+", False),    # a 9h night
    ("rem", 78, 390, "20% · target 20%+", True),
    ("rem", 90, 540, "17% · target 20%+", False),
    # judged on the whole percent the line shows
    ("deep", 64, 400, "16% · target 16%+", True), ("deep", 63, 400, "16% · target 16%+", True),
    ("deep", 62, 400, "16% · target 16%+", True), ("deep", 61, 400, "15% · target 16%+", False),
    ("deep", 65, 420, "15% · target 16%+", False), ("deep", 66, 420, "16% · target 16%+", True),
    ("deep", 67, 420, "16% · target 16%+", True),
    ("rem", 79, 400, "20% · target 20%+", True), ("rem", 78, 400, "20% · target 20%+", True),
    ("rem", 77, 400, "19% · target 20%+", False), ("rem", 81, 420, "19% · target 20%+", False),
    ("rem", 82, 420, "20% · target 20%+", True), ("rem", 84, 420, "20% · target 20%+", True),
    # an exact half rounds away from zero on both sides (16.5% shows as 17%), never to even
    ("deep", 66, 400, "17% · target 16%+", True), ("rem", 82, 400, "21% · target 20%+", True),
    # Light: at least 3h, no upper end
    ("light", 179, 400, "45% · target 3h+", False), ("light", 180, 400, "45% · target 3h+", True),
    ("light", 301, 450, "67% · target 3h+", True), ("light", 320, 480, "67% · target 3h+", True),
    # Awake: under 30m, as its text says, so exactly 30 minutes has no tick
    ("awake", 29, 400, "7% · target < 30m", True), ("awake", 30, 400, "8% · target < 30m", False),
    ("awake", 31, 400, "8% · target < 30m", False),
    # no time asleep: no share, and no tick for Deep or REM
    ("light", 0, 0, "target 3h+", False), ("deep", 0, 0, "target 16%+", False), ("rem", 0, 0, "target 20%+", False),
]


def test_stage_lines_match_the_phone():
    import shutil
    import subprocess
    node = shutil.which("node")
    if node is None:
        pytest.skip("node is not installed")
    rule = re.search(r"const TARGET = \{.*?\};\nfunction stageLine\(.*?\n}\n", B.TEMPLATE, re.S).group(0)
    assert "stageLine(k,v,asleep)" in B.TEMPLATE  # the hypnogram draws every stage line with it
    script = rule + "const cases=" + json.dumps(STAGE_CASES, ensure_ascii=False) + ";\n" \
        "process.stdout.write(JSON.stringify(cases.map(c=>{const l=stageLine(c[0],c[1],c[2]); return [l.text,l.ok];})));"
    out = subprocess.run([node, "-e", script], capture_output=True, text=True, check=True).stdout
    assert json.loads(out) == [[c[3], c[4]] for c in STAGE_CASES]


def test_the_hypnogram_draws_the_stage_lines_from_the_time_asleep():
    # Runs the page's own hypnogram() in node on a made-up night: the time asleep is Light + Deep + REM
    # (never Awake or an unknown stage), each line has its guide's colour, and exactly 30 minutes awake
    # does not meet "under 30m".
    import shutil
    import subprocess
    node = shutil.which("node")
    if node is None:
        pytest.skip("node is not installed")
    t = B.TEMPLATE
    helpers = "\n".join(re.search(r"^const %s = .*$" % name, t, re.M).group(0) for name in ("esc", "hm", "tm"))
    rows = re.search(r"^const STAGE_ROW = .*$", t, re.M).group(0)
    rule = re.search(r"const TARGET = \{.*?\};\nfunction stageLine\(.*?\n}\n", t, re.S).group(0)
    draw = re.search(r"function hypnogram\(d\)\{.*?\n}\n", t, re.S).group(0)
    day = {"sleep_window": ["2026-11-14T23:00", "2026-11-15T06:39"],
           "hypnogram": [["2026-11-14T23:00", "light", 264], ["2026-11-15T03:24", "deep", 66],
                         ["2026-11-15T04:30", "rem", 90], ["2026-11-15T06:00", "awake", 30],
                         ["2026-11-15T06:30", "0x07", 9]],
           "stage_totals": {"light": 264, "deep": 66, "rem": 90, "awake": 30, "0x07": 9}}
    script = ("const $ = () => ({textContent: ''});\n" + helpers + "\n" + rows + "\n" + rule + draw
              + "process.stdout.write(hypnogram(" + json.dumps(day) + "));")
    html = subprocess.run([node, "-e", script], capture_output=True, text=True, check=True).stdout
    assert "Asleep <b>7h 00m</b>" in html
    lines = re.findall(r'<div class="n">([^<]*)</div><div class="g" style="color:var\(--(good|warn)\)">(.*?)</div>', html)
    assert lines == [("1h 06m", "good", "16% · target 16%+"), ("1h 30m", "good", "21% · target 20%+"),
                     ("4h 24m", "good", "63% · target 3h+"), ("0h 30m", "warn", "7% · target < 30m")]


def test_stage_share_guides_are_where_the_sleep_score_gives_full_marks():
    import scores
    from pathlib import Path

    def parts(deep, rem, light):
        start = datetime(2026, 11, 14, 23, 0)
        night = {"start": start, "end": start + timedelta(minutes=deep + rem + light),
                 "stages": [(start, "deep", deep), (None, "rem", rem), (None, "light", light)]}
        return scores.sleep_score(night)["parts"]

    full = parts(80, 100, 320)   # 16% Deep and 20% REM of 500 minutes asleep
    assert full["deep"] == 100 and full["rem"] == 100
    short = parts(75, 95, 330)   # 15% and 19%
    assert short["deep"] < 100 and short["rem"] < 100
    assert ("deep:[16,null,null,'16%+'], rem:[20,null,null,'20%+'], light:[null,180,null,'3h+'], "
            "awake:[null,null,30,'< 30m']") in B.TEMPLATE
    assert "(hi==null || v<hi)" in B.TEMPLATE
    root = Path(B.__file__).resolve().parent
    swift = (root / "ios/RingDiaryCore/Sources/RingDiaryCore/Dashboard.swift").read_text(encoding="utf-8")
    assert 'case "deep": return StageTarget(minPercent: 16, text: "16%+")' in swift
    assert 'case "rem": return StageTarget(minPercent: 20, text: "20%+")' in swift
    assert 'case "light": return StageTarget(minMinutes: 180, text: shortDuration(180) + "+")' in swift
    assert 'case "awake": return StageTarget(underMinutes: 30, text: "under " + shortDuration(30))' in swift
    assert "if let m = t.underMinutes { ok = ok && minutes < m }" in swift
    ring_scores = (root / "ios/RingKit/Sources/RingScores/Scores.swift").read_text(encoding="utf-8")
    assert 'Double(mins["deep"] ?? 0) / denominator, 0.05, 0.16)' in ring_scores
    assert 'Double(mins["rem"] ?? 0) / denominator, 0.08, 0.20)' in ring_scores
    explainer = (root / "ios/RingDiary/RingDiary/MetricExplainers.swift").read_text(encoding="utf-8")
    assert "Deep 16% or more of your time asleep and REM 20% or more" in explainer
    # The explainer words its two lengths with the stage lines' own formatter, so the two cannot differ.
    assert ("Light \\(DashboardWording.shortDuration(180)) or more, "
            "Awake under \\(DashboardWording.shortDuration(30)).") in explainer


def test_null_battery_log_percent_does_not_crash_and_battery_label_matches_fallback():
    db = store.connect(":memory:")
    store.add_battery(db, datetime(2026, 11, 13, 8, 0), 75, False, "sync")
    store.add_battery(db, datetime(2026, 11, 13, 9, 0), None, False, "link")
    data = B.build_data(db, date(2026, 11, 13), link_csv=False, now=datetime(2026, 11, 13, 12))
    assert data["battery"] == [["2026-11-13T08:00", 75.0]]
    assert data["last_battery"] == 75
    assert data["battery_label"] == "75%"

    db2 = store.connect(":memory:")
    store.record_run(db2, datetime(2026, 11, 13, 8, 0), "ok", 62, {})
    data2 = B.build_data(db2, date(2026, 11, 13), link_csv=False, now=datetime(2026, 11, 13, 12))
    assert data2["last_battery"] == 62
    assert data2["battery_label"] == "62%"


def test_plain_note_fixed_footer_refreshes_when_older_nights_are_backfilled():
    import note_facts
    db = store.connect(":memory:")
    today = date(2026, 11, 15)
    store.upsert_sleep(db, [{"start": datetime(2026, 11, 14, 23, 0), "end": datetime(2026, 11, 15, 6, 30),
                             "stages": [(datetime(2026, 11, 14, 23, 0), "light", 450)]}])
    first = note_facts.compute(db, today)
    store.save_note(db, {
        "day": today,
        "facts": first["facts"],
        "note_values": {"values": first["values"], "local": first["local"]},
        "plain": note_facts.plain_text(first),
        "fixed": note_facts.fixed_sentence(first),
        "source": "plain",
        "reason": "engine_plain",
    })
    # Backfill two older nights: facts/values for today stay in "learning", but the fixed count grows from 1 to 3.
    for back in (1, 2):
        d = today - timedelta(days=back)
        store.upsert_sleep(db, [{"start": datetime.combine(d - timedelta(days=1), time(23, 0)),
                                 "end": datetime.combine(d, time(6, 30)),
                                 "stages": [(datetime.combine(d - timedelta(days=1), time(23, 0)), "light", 450)]}])
    data = B.build_data(db, today, link_csv=False, now=datetime(2026, 11, 15, 12))
    assert "3 nights from the last four weeks" in data["note"]["fixed"]
    # Only the last sentence moved: the words, the reason and what the phone gets are the stored ones.
    n, words = data["note"], note_facts.plain_text(first)
    assert n["text"] == n["plain"] == words and n["source"] == "plain"
    assert n["reason"] == "engine_plain" and n["newer"] is False
    # (a page for a set day hands the phone no note, so the summary is asked for as a morning build would)
    assert B.today_payload({**data, "note": {**n, "fixed_day": False}})["note"]["text"] == words


def test_oversleep_insight_says_long_night_without_earlier_bedtime_tip():
    import scores
    db = store.connect(":memory:")
    today = date(2026, 11, 15)
    start = datetime(2026, 11, 14, 20, 30)
    stages = [(start, "light", 360), (None, "deep", 130), (None, "rem", 140), (None, "awake", 10)]
    store.upsert_sleep(db, [{"start": start, "end": start + timedelta(minutes=640), "stages": stages}])
    r = scores.daily(lambda x: store.day_metrics(db, x), today)
    ins = scores.insights({**r, "sleep_raw": store.sleep_for_day(db, today)})
    assert "long night (10h 30m vs 7\u20139h target)" in ins["sleep"]
    assert "short night" not in ins["sleep"]
    assert "earlier bedtime" not in ins["sleep"]


def test_no_earlier_bedtime_after_a_night_over_nine_hours():
    # The same nights and lines as RingScoresModuleTests.testNoEarlierBedtimeAfterANightOverNineHours.
    import scores
    today = date(2026, 11, 15)

    def line(start, light, deep, rem):
        db = store.connect(":memory:")
        stages = [(start, "light", light), (None, "deep", deep), (None, "rem", rem), (None, "awake", 10)]
        in_bed = light + deep + rem + 10
        store.upsert_sleep(db, [{"start": start, "end": start + timedelta(minutes=in_bed), "stages": stages}])
        r = scores.daily(lambda x: store.day_metrics(db, x), today)
        return scores.insights({**r, "sleep_raw": store.sleep_for_day(db, today)})["sleep"]

    # Too long, and its REM share is low as well (95 minutes of 10 h 05 m): no last sentence.
    assert line(datetime(2026, 11, 14, 21, 0), 380, 130, 95) == (
        "10h 05m asleep. Held back by long night (10h 05m vs 7\u20139h target) and low REM (95 min).")
    # One minute over 9 hours with low REM only: the line names the REM and stops there.
    assert line(datetime(2026, 11, 14, 22, 0), 371, 120, 50) == "9h 01m asleep. Held back by low REM (50 min)."
    # Exactly 9 hours: the last sentence is there, as on any shorter night.
    assert line(datetime(2026, 11, 14, 22, 0), 370, 120, 50) == (
        "9h 00m asleep. Held back by low REM (50 min). Aim for an earlier bedtime tonight.")


def test_dashboard_template_hygiene_fixes():
    # What these lines do is tested by running the page (tests/test_dashboard_page.py). Those tests need
    # node and are skipped without it; these pins hold the same lines on every machine.
    t = B.TEMPLATE
    assert "delete charts[id]; if(cfg && window.Chart && $(id))" in t
    assert "Object.prototype.hasOwnProperty.call(STAGE_ROW,st)" in t
    assert "new Date(d.hypnogram[0][0]+'Z').getTime()" in t
    assert ".toISOString().slice(11,16)" in t
    assert "const basePlugins=" in t
    assert "const todayLink = LH.find(x => x[0] === DATA.today);" in t
    assert "P.rate_pct_per_h!=null?'%/h':''" in t
    assert "no samples today" in t
    assert t.count("k==='rem'?'REM':k[0].toUpperCase()+k.slice(1)") == 2    # the chart's key and the stage tiles


def test_the_drain_hint_names_the_48_hours_in_the_phones_words():
    # Without a rate the Drain tile says what is missing. The rate looks at the last 48 hours only, so older
    # readings (and the bars they give the chart below) do not count, and the line has to say so. The phone
    # says the same of the same state: BatteryWording.projection without a rate. The page tests show the
    # line on a drawn page, for a log with no reading at all and for one with older readings only.
    import battery_stats
    from pathlib import Path
    hint = re.search(r"i===1&&P\.rate_pct_per_h==null\?'<span class=\"flat\">([^<]*)</span>'", B.TEMPLATE).group(1)
    assert battery_stats.WINDOW == timedelta(hours=48) and hint.endswith(" in the last 48 hours")
    swift = (Path(B.__file__).resolve().parent / "ios/RingDiaryCore/Sources/RingDiaryCore/Dashboard.swift").read_text(
        encoding="utf-8")
    phone = re.search(r'guard let rate else \{\s*return "No estimate yet: it ([^"]*)\."', swift).group(1)
    assert hint == phone


def test_demo_data_refuses_ring_db_case_insensitively_and_skips_zero_minute_stages(tmp_path):
    import demo_data
    with pytest.raises(SystemExit):
        demo_data.build(tmp_path / "Ring.db", today=date(2026, 11, 15))
    db = demo_data.build(tmp_path / "demo.db", today=date(2026, 11, 15))
    assert db.execute("SELECT COUNT(*) FROM sleep_stages WHERE minutes <= 0").fetchone()[0] == 0
    assert db.execute("SELECT battery FROM sync_runs").fetchone()[0] == 96
