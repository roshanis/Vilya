import json
from datetime import date, datetime, time, timedelta

import pytest

import build_dashboard as B
import store


def _build(*args, **kw):
    """build_data as JSON gives it back (dates as text), the shape the phone's golden files use."""
    return json.loads(json.dumps(B.build_data(*args, **kw), default=str))


def test_build_embeds_scores_and_escapes_script():
    db = store.connect(":memory:")
    store.upsert_steps(db, [(datetime(2026, 11, 13, 10), 9000, 0, 0)])
    store.upsert_sleep(db, [{"start": datetime(2026, 11, 12, 23), "end": datetime(2026, 11, 13, 7),
                             "stages": [(datetime(2026, 11, 12, 23), "light", 300), (None, "deep", 100),
                                        (None, "rem", 80)]}])
    db.execute("INSERT INTO sync_runs (synced_at, battery, notes) VALUES ('2026-11-13T08:00', 80, '</script>')")
    data = _build(db, date(2026, 11, 13))
    today = data["days"][-1]
    assert today["date"] == "2026-11-13"
    assert today["metrics"]["steps"] == 9000
    assert today["sleep"]["score"] is not None and today["activity"]["score"] > 50
    assert data["last_battery"] == 80 and data["last_sync"] == "2026-11-13 08:00"


def test_build_empty_db_still_renders_today():
    data = _build(store.connect(":memory:"), date(2026, 11, 13))
    assert data["days"][-1]["date"] == "2026-11-13"


def test_intraday_and_insights_present():
    db = store.connect(":memory:")
    store.upsert_series(db, "hr", [(datetime(2026, 11, 12, 23, 30), 61), (datetime(2026, 11, 13, 3), 52)])
    store.upsert_steps(db, [(datetime(2026, 11, 13, 9, 15), 500, 27390, 300)])
    store.upsert_series(db, "battery", [(datetime(2026, 11, 13, 8), 64)])
    data = _build(db, date(2026, 11, 13))
    d = data["days"][-1]
    assert [p[1] for p in d["intraday"]["hr"]] == [61, 52]       # includes the night before
    assert d["intraday"]["steps_hourly"][9] == 500
    assert d["intraday"]["kcal"] == 27.4
    assert set(d["insights"]) == {"sleep", "readiness", "activity"}
    assert data["battery"] == [["2026-11-13T08:00", 64.0]]


# ---------- baseline: 14 calendar days, computed in Python ----------
def _days(data):
    return {d["date"]: d for d in data["days"]}


def _night_hr(db, day, bpm):
    store.upsert_series(db, "hr", [(datetime.combine(day, datetime.min.time()) + timedelta(hours=3), bpm)])


def test_baseline_is_mean_sd_and_count_of_the_14_days_before():
    db = store.connect(":memory:")
    today = date(2026, 10, 25)
    for back, bpm in ((1, 50), (5, 52), (14, 54), (15, 90)):  # day 15 is outside the window
        _night_hr(db, today - timedelta(days=back), bpm)
    _night_hr(db, today, 60)
    b = _days(_build(db, today, link_csv=False))["2026-10-25"]["baseline"]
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
    data = _build(db, today, link_csv=False)
    days = _days(data)
    assert days["2026-10-25"]["baseline"]["resting_hr"] is None
    assert days["2026-10-25"]["readiness"]["calibrating"] is True  # the same answer as Readiness


def test_baseline_needs_three_days_with_a_value():
    db = store.connect(":memory:")
    today = date(2026, 10, 25)
    for back in (1, 2):
        _night_hr(db, today - timedelta(days=back), 52)
    assert _days(_build(db, today, link_csv=False))["2026-10-25"]["baseline"]["resting_hr"] is None
    _night_hr(db, today - timedelta(days=3), 52)
    assert _days(_build(db, today, link_csv=False))["2026-10-25"]["baseline"]["resting_hr"]["n"] == 3


def test_baseline_uses_days_before_the_built_range():
    db = store.connect(":memory:")
    today = date(2026, 10, 25)
    first = today - timedelta(days=6)  # first day of a 7-day build
    for back in (1, 2, 3):
        _night_hr(db, first - timedelta(days=back), 52)
    _night_hr(db, first, 55)
    days = _days(_build(db, today, days=7, link_csv=False))
    assert days[first.isoformat()]["baseline"]["resting_hr"]["n"] == 3


# ---------- strings from the database are escaped before innerHTML ----------
def test_hostile_stage_name_is_inert_in_the_json():
    # checks the JSON encoding only; test_template_escapes_database_strings guards the page itself
    db = store.connect(":memory:")
    bad = '<img src=x onerror="window.__pwned=1">'
    store.upsert_sleep(db, [{"start": datetime(2026, 11, 12, 23), "end": datetime(2026, 11, 13, 7),
                             "stages": [(datetime(2026, 11, 12, 23), bad, 300)]}])
    data = _build(db, date(2026, 11, 13), link_csv=False)
    assert _days(data)["2026-11-13"]["stage_totals"] == {bad: 300}


# ---------- battery projection: looks back from the build's "now" ----------
def _proj(data):
    return data["battery_proj"]


def test_battery_projection_looks_back_from_the_given_now():
    db = store.connect(":memory:")
    day = date(2026, 3, 14)
    t0 = datetime(2026, 3, 13, 8)
    for hours, pct in ((0, 90), (12, 84), (24, 78)):  # 0.5 % per hour, off the charger
        store.add_battery(db, t0 + timedelta(hours=hours), pct, False, "sync")
    near = _proj(_build(db, day, link_csv=False, now=datetime(2026, 3, 14, 12)))
    assert near["rate_pct_per_h"] == 0.5 and near["hours_left"] == 156.0
    # the same database built months later: nothing in the last 48 hours, so no rate
    late = _proj(_build(db, day, link_csv=False, now=datetime(2026, 11, 15, 12)))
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
    data = _build(db, date(2026, 3, 14), link_csv=False, now=datetime(2026, 3, 14, 12))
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
        return _build(db, date(2026, 3, 14), link_csv=False, now=now)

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
    data = _build(db, date(2026, 3, 14), link_csv=False, now=datetime(2026, 3, 14, 8, 0, 40))
    assert data["last_sync"] == "2026-03-14 08:00" and data["last_battery"] == 64
    assert data["battery"] == [["2026-03-14T08:00", 64.0]]


# ---------- battery and notes ----------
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


def test_demo_data_refuses_ring_db_case_insensitively_and_skips_zero_minute_stages(tmp_path):
    import demo_data
    with pytest.raises(SystemExit):
        demo_data.build(tmp_path / "Ring.db", today=date(2026, 11, 15))
    db = demo_data.build(tmp_path / "demo.db", today=date(2026, 11, 15))
    assert db.execute("SELECT COUNT(*) FROM sleep_stages WHERE minutes <= 0").fetchone()[0] == 0
    assert db.execute("SELECT battery FROM sync_runs").fetchone()[0] == 96
