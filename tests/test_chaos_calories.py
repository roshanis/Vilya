"""Chaos loop finding 1 (docs/CHAOS.md): an activity reply whose header was lost must not save calories.

The calorie scale flag is only in the header (docs/PROTOCOL.md 6.1). Before the fix, data packets that
arrived without it were read at x1, so a sync that lost the header saved calories ten times too small,
and they stayed until the next whole sync of that day. Synthetic data only."""
from datetime import datetime

import parsers as P
import store

from test_decoder_spec import steps_data, steps_header

DAY = datetime(2026, 3, 10)


def _db():
    return store.connect(":memory:")


def _calories(db):
    return db.execute("SELECT ts, value FROM samples WHERE kind='calories' ORDER BY ts").fetchall()


def test_a_headerless_reply_keeps_steps_and_distance_but_not_calories():
    rows = P.parse_steps([steps_data(DAY, 28, 0, 1, 150, 400, 300)])
    assert rows == [(datetime(2026, 3, 10, 7, 0), 400, None, 300)]
    db = _db()
    store.upsert_steps(db, rows)
    kinds = dict(db.execute("SELECT kind, COUNT(*) FROM samples GROUP BY kind").fetchall())
    assert kinds == {"steps": 1, "distance": 1}


def test_a_headerless_reply_never_overwrites_good_calories():
    db = _db()
    store.upsert_steps(db, P.parse_steps([steps_header(1), steps_data(DAY, 28, 0, 1, 150, 400, 300)]))
    assert _calories(db) == [("2026-03-10T07:00", 1500.0)]
    store.upsert_steps(db, P.parse_steps([steps_data(DAY, 28, 0, 1, 150, 410, 310)]))
    assert _calories(db) == [("2026-03-10T07:00", 1500.0)]
    assert db.execute("SELECT value FROM samples WHERE kind='steps'").fetchone() == (410.0,)
