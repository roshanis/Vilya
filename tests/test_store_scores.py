from datetime import date, datetime, timedelta

import pytest

import scores as S
import store


@pytest.fixture
def db():
    return store.connect(":memory:")


def test_upsert_series_dedupes_on_kind_and_ts(db):
    t = datetime(2026, 11, 13, 1, 0)
    store.upsert_series(db, "hr", [(t, 60)])
    store.upsert_series(db, "hr", [(t, 62), (t + timedelta(minutes=10), 64)])
    assert store.series(db, "hr", t, t + timedelta(hours=1)) == [(t, 62.0), (t + timedelta(minutes=10), 64.0)]


def test_steps_rows_split_into_kinds(db):
    t = datetime(2026, 11, 13, 10, 15)
    store.upsert_steps(db, [(t, 1000, 160, 800)])
    assert store.series(db, "steps", t, t + timedelta(minutes=1)) == [(t, 1000.0)]
    assert store.series(db, "distance", t, t + timedelta(minutes=1)) == [(t, 800.0)]


def test_sleep_session_assigned_to_wake_day(db):
    s = {"start": datetime(2026, 11, 12, 23), "end": datetime(2026, 11, 13, 7),
         "stages": [(datetime(2026, 11, 12, 23), "light", 240), (datetime(2026, 11, 13, 3), "deep", 240)]}
    store.upsert_sleep(db, [s])
    store.upsert_sleep(db, [s])  # idempotent
    got = store.sleep_for_day(db, date(2026, 11, 13))
    assert got["start"] == s["start"] and got["end"] == s["end"]
    assert [x[1] for x in got["stages"]] == ["light", "deep"]


def test_day_metrics(db):
    d = date(2026, 11, 13)
    store.upsert_steps(db, [(datetime(2026, 11, 13, 9), 4000, 0, 0), (datetime(2026, 11, 13, 17), 5000, 0, 0)])
    store.upsert_series(db, "hr", [(datetime(2026, 11, 13, 3), 52), (datetime(2026, 11, 13, 3, 10), 50),
                                   (datetime(2026, 11, 13, 12), 80)])
    store.upsert_series(db, "hrv", [(datetime(2026, 11, 13, 2), 40), (datetime(2026, 11, 13, 4), 50)])
    store.upsert_series(db, "temp", [(datetime(2026, 11, 13, 2), 35.0), (datetime(2026, 11, 13, 4), 35.4)])
    m = store.day_metrics(db, d)
    assert m["steps"] == 9000
    assert m["active_hours"] == 2
    assert m["resting_hr"] == 51.0
    assert m["hrv_night"] == 45
    assert m["temp_night"] == pytest.approx(35.2)


# ---------- scores ----------
GOOD_SLEEP = {"start": datetime(2026, 11, 12, 23), "end": datetime(2026, 11, 13, 7),
              "stages": [(None, "light", 230), (None, "deep", 90), (None, "rem", 110), (None, "awake", 10)]}


def test_sleep_score_good_night_high():
    assert S.sleep_score(GOOD_SLEEP)["score"] >= 85


def test_sleep_score_short_night_lower():
    short = {**GOOD_SLEEP, "end": datetime(2026, 11, 13, 3),
             "stages": [(None, "light", 180), (None, "deep", 30), (None, "rem", 20), (None, "awake", 10)]}
    assert S.sleep_score(short)["score"] < S.sleep_score(GOOD_SLEEP)["score"] - 20


def test_sleep_score_none_without_data():
    assert S.sleep_score(None)["score"] is None


def test_activity_score():
    assert S.activity_score({"steps": 10000, "active_hours": 10})["score"] == 100
    assert S.activity_score({"steps": 2000, "active_hours": 2})["score"] < 40


def test_readiness_penalises_high_rhr_and_low_hrv():
    base = {"resting_hr": 55, "hrv_night": 50, "temp_night": 35.0, "steps": 8000}
    good = S.readiness_score({"resting_hr": 54, "hrv_night": 52, "temp_night": 35.1}, base, 85, 8000)
    bad = S.readiness_score({"resting_hr": 63, "hrv_night": 35, "temp_night": 35.9}, base, 60, 8000)
    assert good["score"] >= 80
    assert bad["score"] < good["score"] - 25


def test_readiness_reweights_when_inputs_missing():
    r = S.readiness_score({"resting_hr": None, "hrv_night": None, "temp_night": None}, {}, 80, None)
    assert r["score"] == 80  # only sleep available


def test_readiness_none_when_nothing():
    assert S.readiness_score({}, {}, None, None)["score"] is None


def test_daily_end_to_end(db):
    d = date(2026, 11, 13)
    for i in range(1, 6):
        store.upsert_series(db, "hr", [(datetime.combine(d - timedelta(days=i), datetime.min.time()) + timedelta(hours=3), 55)])
        store.upsert_steps(db, [(datetime.combine(d - timedelta(days=i), datetime.min.time()) + timedelta(hours=12), 8000, 0, 0)])
    store.upsert_series(db, "hr", [(datetime(2026, 11, 13, 3), 52)])
    store.upsert_sleep(db, [GOOD_SLEEP | {"stages": [(datetime(2026, 11, 12, 23), "light", 230), (None, "deep", 90),
                                                      (None, "rem", 110), (None, "awake", 10)]}])
    out = S.daily(lambda x: store.day_metrics(db, x), d)
    assert out["sleep"]["score"] >= 85
    assert out["readiness"]["parts"]["resting_hr"] == 100
    assert out["hypnogram"][0][1] == "light"
    assert out["metrics"]["resting_hr"] == 52
