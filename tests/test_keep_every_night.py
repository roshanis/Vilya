"""Issue #127: a bad sync, a cut-off night or a re-parse never erases a stored reading or night.

Every value here is made up.
"""
from datetime import datetime

import pytest

import ingest
import store

T = datetime(2026, 11, 14, 3, 0)
NIGHT = {"start": datetime(2026, 11, 13, 23, 0), "end": datetime(2026, 11, 14, 7, 0),
         "stages": [(None, "light", 300), (None, "deep", 180)]}
CUT_OFF = {"start": datetime(2026, 11, 13, 23, 0), "end": datetime(2026, 11, 14, 4, 0),
           "stages": [(None, "light", 300)]}


@pytest.fixture
def db():
    return store.connect(":memory:")


def value(db, kind="hr", ts="2026-11-14T03:00"):
    return db.execute("SELECT value FROM samples WHERE kind=? AND ts=?", (kind, ts)).fetchone()[0]


def past(db):
    return db.execute("SELECT kind, ts, value, why FROM past_samples ORDER BY kind, ts, value").fetchall()


def nights(db):
    return db.execute("SELECT start, end FROM sleep_sessions ORDER BY start").fetchall()


@pytest.mark.parametrize("bad", [0, 0.0, None])
def test_a_zero_or_blank_never_replaces_a_real_reading(db, bad):
    store.upsert_series(db, "hr", [(T, 55)])
    with store.no_deletes(db):
        store.upsert_series(db, "hr", [(T, bad)])
    assert value(db) == 55
    assert past(db) == []


def test_a_real_reading_replaces_a_zero_and_the_zero_is_not_kept(db):
    store.upsert_series(db, "hr", [(T, 0)])
    store.upsert_series(db, "hr", [(T, 58)])
    assert value(db) == 58
    assert past(db) == []


def test_a_real_reading_replaced_by_another_is_kept_once(db):
    store.upsert_series(db, "hr", [(T, 55)])
    store.upsert_series(db, "hr", [(T, 57)])
    store.upsert_series(db, "hr", [(T, 57)])
    store.upsert_series(db, "hr", [(T, 55)])
    assert value(db) == 55
    assert past(db) == [("hr", "2026-11-14T03:00", 55.0, "replaced"), ("hr", "2026-11-14T03:00", 57.0, "replaced")]


def test_steps_sent_as_zero_keep_the_real_slot(db):
    store.upsert_steps(db, [(T, 500, 300, 400)])
    store.upsert_steps(db, [(T, 0, 0, 0)])
    assert [value(db, k) for k in ("steps", "calories", "distance")] == [500, 300, 400]


def test_a_cut_off_night_never_replaces_a_whole_one(db):
    store.upsert_sleep(db, [NIGHT])
    with store.no_deletes(db):
        store.upsert_sleep(db, [CUT_OFF])
    assert nights(db) == [("2026-11-13T23:00", "2026-11-14T07:00")]
    assert store.sleep_for_day(db, datetime(2026, 11, 14).date())["end"] == datetime(2026, 11, 14, 7, 0)
    assert db.execute("SELECT start, end, stages, why FROM past_sleep").fetchall() == [
        ("2026-11-13T23:00", "2026-11-14T04:00", "2026-11-13T23:00|light|300", "refused")]


def test_a_revised_night_within_the_limit_replaces_it_and_the_old_one_is_kept(db):
    store.upsert_sleep(db, [NIGHT])
    revised = {"start": datetime(2026, 11, 13, 23, 30), "end": datetime(2026, 11, 14, 7, 0),
               "stages": [(None, "light", 270), (None, "deep", 180)]}
    store.upsert_sleep(db, [revised])
    store.upsert_sleep(db, [revised])   # the same night again adds nothing
    assert nights(db) == [("2026-11-13T23:30", "2026-11-14T07:00")]
    assert db.execute("SELECT start, end, stages, why FROM past_sleep").fetchall() == [
        ("2026-11-13T23:00", "2026-11-14T07:00", "2026-11-13T23:00|light|300;2026-11-14T04:00|deep|180", "replaced")]


def test_a_night_that_grows_replaces_the_shorter_copy(db):
    store.upsert_sleep(db, [CUT_OFF])
    store.upsert_sleep(db, [NIGHT])
    assert nights(db) == [("2026-11-13T23:00", "2026-11-14T07:00")]
    assert db.execute("SELECT end, why FROM past_sleep").fetchall() == [("2026-11-14T04:00", "replaced")]


def test_a_rebuild_keeps_every_reading_and_night_it_drops(db):
    # Rows with no raw reply behind them (as after a decoder change): a re-parse rebuilds them away,
    # and they stay in the past tables.
    store.upsert_series(db, "hr", [(T, 55), (datetime(2026, 11, 14, 3, 5), 0)])
    store.upsert_sleep(db, [NIGHT])
    ingest.reparse(db)
    assert nights(db) == []
    assert past(db) == [("hr", "2026-11-14T03:00", 55.0, "rebuild")]
    assert db.execute("SELECT start, end, why FROM past_sleep").fetchall() == [
        ("2026-11-13T23:00", "2026-11-14T07:00", "rebuild")]
    ingest.reparse(db)   # a second re-parse adds nothing
    assert len(past(db)) == 1
    assert db.execute("SELECT COUNT(*) FROM past_sleep").fetchone()[0] == 1


def test_the_past_tables_are_only_ever_added_to(db):
    store.upsert_series(db, "hr", [(T, 55)])
    store.upsert_series(db, "hr", [(T, 57)])
    store.upsert_sleep(db, [NIGHT])
    store.upsert_sleep(db, [CUT_OFF])
    before = (past(db), db.execute("SELECT * FROM past_sleep").fetchall())
    for _ in range(3):
        store.upsert_series(db, "hr", [(T, 0)])
        store.upsert_sleep(db, [CUT_OFF])
    assert (past(db), db.execute("SELECT * FROM past_sleep").fetchall()) == before
