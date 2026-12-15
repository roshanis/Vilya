"""Chaos loop finding 2 (docs/CHAOS.md): readings no body can give are not saved.

A packet can pass its checksum and still carry nonsense from the ring's firmware (a heart rate of 1,
an SpO2 of 255 %, 65,535 steps in a quarter hour, a night whose stages run 17 times its length).
Before the fix these were saved and could move Readiness (a heart rate of 1 became the night's
resting heart rate) or set off the early-warning nudge. The raw reply is still kept. Synthetic data only."""
from datetime import datetime, timedelta

import ingest
import store

from test_decoder_spec import steps_data, steps_header, uart

AT = datetime(2026, 3, 10, 8, 0)
DAY = datetime(2026, 3, 10)


def _db():
    return store.connect(":memory:")


def _values(db, kind):
    return [v for (v,) in db.execute("SELECT value FROM samples WHERE kind=? ORDER BY ts", (kind,))]


def test_the_ranges_are_written_as_numbers():
    assert ingest.PLAUSIBLE == {"hr": (25, 230), "hrv": (1, 300), "stress": (0, 100), "spo2": (50, 100),
                                "temp": (20.0, 42.0), "steps": (0, 6000), "distance": (0, 10000)}
    assert ingest.MAX_NIGHT_MINUTES == 1440


def test_impossible_heart_rates_are_left_out_and_the_edges_kept():
    db = _db()
    values = [255, 1, 24, 25, 60, 230, 231, 0, 0]
    pk = [uart(0x15, 0, 3, 5), uart(0x15, 1, 0, 0, 0, 0, *values)]
    ingest.ingest(db, "hr:2026-03-10", pk, AT)
    assert _values(db, "hr") == [25.0, 60.0, 230.0]


def test_a_slot_with_impossible_steps_or_distance_goes_whole():
    db = _db()
    pk = [steps_header(0), steps_data(DAY, 28, 0, 3, 10, 6001, 5), steps_data(DAY, 29, 1, 3, 10, 50, 10001),
          steps_data(DAY, 30, 2, 3, 10, 6000, 10000)]
    ingest.ingest(db, "steps:0", pk, AT)
    assert _values(db, "steps") == [6000.0]
    assert _values(db, "distance") == [10000.0]
    assert _values(db, "calories") == [10.0]


def test_plausible_helpers():
    t = DAY
    assert ingest.plausible("spo2", [(t, 49), (t, 50), (t, 100), (t, 101)]) == [(t, 50), (t, 100)]
    assert ingest.plausible("temp", [(t, 19.9), (t, 20.0), (t, 42.0), (t, 42.1)]) == [(t, 20.0), (t, 42.0)]
    night = {"start": t, "end": t + timedelta(minutes=61), "stages": [(t, "light", 255)] * 4}
    ok = {"start": t, "end": t + timedelta(hours=8), "stages": [(t, "light", 480), (t, "deep", 60)]}
    assert ingest.plausible_nights([night, ok]) == [ok]
    day_long = {"start": t, "end": t + timedelta(hours=30), "stages": [(t, "light", 1441)]}
    assert ingest.plausible_nights([day_long]) == []
