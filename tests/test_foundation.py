"""Foundation batch: battery log, failed-run records, ingest/reparse, midnight-safe
dating, baseline guard, safe real-time stop, GATT service filter."""
import asyncio
from datetime import date, datetime, timedelta

import pytest

import ingest
import scores as S
import store


def pkt(*b):
    p = bytearray(16)
    p[: len(b)] = bytes(b)
    p[15] = sum(p[:15]) & 0xFF
    return bytes(p)


def big(typ, payload: bytes):
    n = len(payload)
    return bytes([0xBC, typ, n & 0xFF, n >> 8, 0, 0]) + payload


@pytest.fixture
def db():
    return store.connect(":memory:")


# ---------- battery log ----------
def test_battery_log_keeps_charging_flag_and_source(db):
    t = datetime(2026, 11, 14, 10, 37)
    store.add_battery(db, t, 18, True, "sync-start")
    store.add_battery(db, t, 18, True, "sync-start")  # idempotent
    store.add_battery(db, t + timedelta(minutes=1), 18, None, "sync-end")
    assert store.battery_history(db) == [
        (t, 18, True, "sync-start"), (t + timedelta(minutes=1), 18, None, "sync-end")]


@pytest.mark.parametrize("first, second", [(0, 0), (60, 0), (0, 60)])
def test_a_night_stored_again_with_the_same_start_keeps_only_its_own_stages(db, first, second):
    # Also when either copy has no length (first and second are each copy's minutes from start to end):
    # an overlap alone never finds a stored night with the same start then.
    t = datetime(2026, 11, 14, 7, 0)
    store.upsert_sleep(db, [{"start": t, "end": t + timedelta(minutes=first),
                             "stages": [(t, "light", 30), (None, "deep", 20)]}])
    store.upsert_sleep(db, [{"start": t, "end": t + timedelta(minutes=second), "stages": [(t, "rem", 15)]}])
    sl = store.sleep_for_day(db, date(2026, 11, 14))
    if first - second > store.NIGHT_DROP_LIMIT_MINUTES:
        # #127: a copy that much shorter is refused, so the first night stays whole.
        assert sl["stages"] == [(t, "light", 30), (t + timedelta(minutes=30), "deep", 20)]
    else:
        assert sl["stages"] == [(t, "rem", 15)]


DERIVED_TABLES = ["SELECT * FROM samples ORDER BY kind, ts", "SELECT * FROM sleep_sessions ORDER BY start",
                  "SELECT * FROM sleep_stages ORDER BY session, ts"]


@pytest.mark.parametrize("bad_hex", ["'NOT_HEX'", "CAST(X'3337FF20' AS TEXT)"])   # not hex; not even UTF-8
def test_reparse_skips_a_damaged_batch_between_good_ones(db, bad_hex):
    at = datetime(2026, 11, 14, 9, 0)
    for label, pk in [("steps:0", STEPS), ("hr:2026-11-14", HR)]:
        store.add_raw(db, at, label, pk)
        ingest.ingest(db, label, pk, at)
    db.execute(f"INSERT INTO raw_packets (synced_at, label, hex, batch) VALUES (?,?,{bad_hex},?)",
               ("2026-11-14T09:00", "hrv:2026-11-14", 3))
    db.commit()
    for label, pk in [("hrv:2026-11-14", HRV), ("stress:2026-11-14", STRESS), ("big:sleep", [SLEEP])]:
        store.add_raw(db, at, label, pk)
        ingest.ingest(db, label, pk, at)
    before = [db.execute(q).fetchall() for q in DERIVED_TABLES]
    counts = ingest.reparse(db)
    assert [db.execute(q).fetchall() for q in DERIVED_TABLES] == before
    assert counts["hr"] == 2 and counts["sleep_sessions"] == 1
    assert [e.split(":")[0:2] for e in counts["errors"]] == [["hrv", "2026-11-14@2026-11-14T09"]]


def test_an_interrupted_reparse_leaves_the_stored_rows_as_they_were(tmp_path, monkeypatch):
    # The delete and the whole replay are one transaction: a stop part way (here Ctrl-C on the third
    # batch) leaves every decoded row as it was, read back through a second connection.
    import sqlite3
    path = tmp_path / "ring.db"
    db = store.connect(path)
    _ingest_all(db, datetime(2026, 11, 14, 9, 0))
    before = [db.execute(q).fetchall() for q in DERIVED_TABLES]
    assert all(before)
    real, calls = ingest.ingest, []

    def stop_on_the_third(*a, **k):
        calls.append(a[1])
        if len(calls) == 3:
            raise KeyboardInterrupt
        return real(*a, **k)

    monkeypatch.setattr(ingest, "ingest", stop_on_the_third)
    with pytest.raises(KeyboardInterrupt):
        ingest.reparse(db)
    other = sqlite3.connect(path)
    assert [other.execute(q).fetchall() for q in DERIVED_TABLES] == before
    other.close()
    assert not db.in_transaction and not store._IN_REPARSE
    monkeypatch.setattr(ingest, "ingest", real)
    assert ingest.reparse(db)["sleep_sessions"] == 1   # the connection works normally afterwards
    assert [db.execute(q).fetchall() for q in DERIVED_TABLES] == before


def test_a_reparse_that_sqlite_rolls_back_stops_and_keeps_the_rows(tmp_path, monkeypatch):
    # When SQLite itself rolls the rebuild back (disk full, I/O error), the replay stops with that error
    # instead of writing the later batches outside the transaction, and the old rows stay.
    import sqlite3
    path = tmp_path / "ring.db"
    db = store.connect(path)
    _ingest_all(db, datetime(2026, 11, 14, 9, 0))
    before = [db.execute(q).fetchall() for q in DERIVED_TABLES]
    real, calls = ingest.ingest, []

    def disk_full_on_the_third(*a, **k):
        calls.append(a[1])
        if len(calls) == 3:
            a[0].execute("ROLLBACK")   # what SQLite does on SQLITE_FULL or SQLITE_IOERR
            raise sqlite3.OperationalError("database or disk is full")
        return real(*a, **k)

    monkeypatch.setattr(ingest, "ingest", disk_full_on_the_third)
    with pytest.raises(sqlite3.OperationalError, match="disk is full"):
        ingest.reparse(db)
    assert len(calls) == 3   # no later batch was replayed
    other = sqlite3.connect(path)
    assert [other.execute(q).fetchall() for q in DERIVED_TABLES] == before
    other.close()
    assert not db.in_transaction and not store._IN_REPARSE


def test_a_write_that_fails_part_way_in_a_rebuild_leaves_nothing_behind(db, monkeypatch):
    # As in a live sync (each write is its own transaction) and on the phone (a savepoint per write): a
    # revised night, steps or heart rate reply that goes wrong part way through its writes leaves the
    # stored rows as they were, and the rebuild gives exactly what the live sync stored.
    at1, at2 = datetime(2026, 11, 14, 7, 10), datetime(2026, 11, 14, 7, 40)
    night = datetime(2026, 11, 13, 23, 0)
    good = [{"start": night, "end": night + timedelta(hours=8), "stages": [(night, "light", 200), (None, "deep", 220)]}]
    bad = [{"start": night, "end": night + timedelta(hours=8, minutes=30),
            "stages": [(night, "light", 200), (None, "deep", None)]}]   # fails after it replaced the night
    steps_good = [(datetime(2026, 11, 14, 6, 0), 100, 5, 70)]
    steps_bad = [(datetime(2026, 11, 14, 6, 0), 150, object(), 80)]   # fails after the steps were written
    t1, t2 = datetime(2026, 11, 14, 1, 0), datetime(2026, 11, 14, 1, 5)
    hr_good, hr_bad = [(t1, 70), (t2, 72)], [(t1, 75), (t2, object())]   # fails after its first reading
    sleep_bad = SLEEP[:-1] + bytes([SLEEP[-1] ^ 1])
    monkeypatch.setattr(ingest.P, "parse_sleep", lambda f, at: good if f == SLEEP else bad)
    monkeypatch.setattr(ingest.P, "parse_steps", lambda pk: steps_good if pk[0][1] == 0x01 else steps_bad)
    monkeypatch.setattr(ingest.P, "parse_hr_log", lambda pk, day: hr_good if pk[0][1] == 0x01 else hr_bad)
    for at, label, pk in [(at1, "big:sleep", [SLEEP]), (at1, "steps:0", [pkt(0x43, 0x01)]),
                          (at1, "hr:2026-11-14", [pkt(0x15, 0x01)]),
                          (at2, "big:sleep", [sleep_bad]), (at2, "steps:0", [pkt(0x43, 0x02)]),
                          (at2, "hr:2026-11-14", [pkt(0x15, 0x02)])]:
        store.add_raw(db, at, label, pk)
        try:
            ingest.ingest(db, label, pk, at)
        except Exception:  # noqa: BLE001 - the live sync lists it and goes on (ring_sync._keep)
            pass
    store.add_battery(db, at2, 80, False, "sync-end")   # the sync's next commit keeps nothing of the bad reply
    before = [db.execute(q).fetchall() for q in DERIVED_TABLES]
    assert before[1] == [("2026-11-13T23:00", "2026-11-14T07:00", "2026-11-14")]
    assert ("steps", "2026-11-14T06:00", 100) in before[0] and ("hr", "2026-11-14T01:00", 70) in before[0]
    counts = ingest.reparse(db)
    assert [db.execute(q).fetchall() for q in DERIVED_TABLES] == before
    assert [e.split(":")[0] for e in counts["errors"]] == ["big", "steps", "hr"]


@pytest.mark.parametrize("probe", [pytest.param("SELECT synced_at, label", id="as-the-read-starts"),
                                   pytest.param("DELETE FROM samples", id="as-the-delete-starts")])
def test_a_rebuild_takes_the_write_lock_before_it_reads_the_raw_replies(tmp_path, probe):
    # A batch another connection stored between the read and the delete would lose its decoded rows: they
    # are deleted and never replayed. As on the phone, the rebuild holds the write lock from before its read
    # of the raw replies to the end, so a write that starts as the read starts, or as the delete starts, has
    # to wait. (Each probe alone misses one way to get this wrong: a read before the lock, or a lock let go
    # of between the read and the delete.)
    import sqlite3
    path = tmp_path / "ring.db"
    db = store.connect(path)
    _ingest_all(db, datetime(2026, 11, 14, 9, 0))
    other = store.connect(path)
    other.execute("PRAGMA busy_timeout = 100")
    tried = []

    def sync_in_between(sql):
        if not tried and sql.startswith(probe):
            at = datetime(2026, 11, 14, 9, 30)
            try:
                store.add_raw(other, at, "stress:2026-11-14", STRESS)
                ingest.ingest(other, "stress:2026-11-14", STRESS, at)
                tried.append("stored")
            except sqlite3.OperationalError as e:
                tried.append(str(e))

    db.set_trace_callback(sync_in_between)
    ingest.reparse(db)
    db.set_trace_callback(None)
    assert tried == ["database is locked"]
    other.close()


@pytest.mark.parametrize("probe", [pytest.param("SELECT COALESCE(MAX(batch)", id="as-the-read-starts"),
                                   pytest.param("INSERT INTO raw_packets", id="as-the-insert-starts")])
def test_two_writers_at_once_never_give_two_batches_the_same_number(tmp_path, probe):
    # add_raw holds the write lock from before it reads the highest batch number to after its insert, so
    # a second writer that starts as that read starts, or as the insert starts, has to wait. Without the
    # lock, or with the read before it, both could store batch 1, and a rebuild would replay the two
    # replies as one batch.
    import sqlite3
    path = tmp_path / "ring.db"
    db, other = store.connect(path), store.connect(path)
    other.execute("PRAGMA busy_timeout = 100")
    at, tried = datetime(2026, 11, 14, 9, 0), []

    def second_writer(sql):
        if not tried and sql.startswith(probe):
            try:
                tried.append(store.add_raw(other, at, "hr:2026-11-14", [bytes(16)]))
            except sqlite3.OperationalError as e:
                tried.append(str(e))

    db.set_trace_callback(second_writer)
    store.add_raw(db, at, "hr:2026-11-14", [bytes(16)])
    db.set_trace_callback(None)
    assert tried == ["database is locked"]
    store.add_raw(other, at, "hr:2026-11-14", [bytes(16)])
    assert [b for (b,) in db.execute("SELECT batch FROM raw_packets ORDER BY id")] == [1, 2]
    other.close()


SYNTH_LOG = [["2026-01-01T09:00", 90, True], ["2026-01-01T12:00", 70, False], ["2026-01-02T08:00", 30, None]]


def test_backfill_from_logs_is_idempotent(db):
    n1 = store.backfill_battery_from_logs(db, SYNTH_LOG)
    n2 = store.backfill_battery_from_logs(db, SYNTH_LOG)
    h = store.battery_history(db)
    assert n1 == 3 and n2 == 0 and len(h) == 3
    assert h[0] == (datetime(2026, 1, 1, 9, 0), 90, True, "log-backfill")
    assert h[2][2] is None
    assert all(src == "log-backfill" for *_, src in h)


# ---------- sync runs incl. failures ----------
def test_failed_runs_recorded_and_ignored_by_success_check(db):
    t = datetime(2026, 11, 15, 8, 0)
    store.record_run(db, t, "failed", None, {"error": "ring not found"})
    assert not store.synced_ok_since(db, datetime(2026, 11, 15, 5))
    store.record_run(db, t + timedelta(hours=1), "ok", 80, {"hr": 3})
    assert store.synced_ok_since(db, datetime(2026, 11, 15, 5))
    rows = db.execute("SELECT status FROM sync_runs ORDER BY synced_at").fetchall()
    assert rows == [("failed",), ("ok",)]


def test_old_sync_runs_rows_count_as_ok(db):
    db.execute("INSERT INTO sync_runs (synced_at, battery, notes) VALUES ('2026-11-15T06:00', 50, '{}')")
    assert store.synced_ok_since(db, datetime(2026, 11, 15, 5))


# ---------- midnight-safe dating ----------
def test_day_for_uses_request_time_not_sync_start():
    assert ingest.day_for(0, datetime(2026, 11, 15, 0, 1)) == datetime(2026, 11, 15)
    assert ingest.day_for(2, datetime(2026, 11, 15, 0, 1)) == datetime(2026, 11, 13)


# ---------- ingest + reparse ----------
STEPS = [pkt(0x43, 0xF0, 0x05, 0x01), pkt(0x43, 0x26, 0x11, 0x14, 0x20, 0, 1, 0x10, 0, 0x64, 0, 0x50, 0)]
HR = [pkt(0x15, 0x00, 0x02, 0x05), pkt(0x15, 0x01, 0, 0, 0, 0, 58, 0, 60)]
HRV = [pkt(0x39, 0x01, 0x1E, 40, 0, 44)]
STRESS = [pkt(0x37, 0x01, 0x1E, 30)]
SLEEP = big(0x27, bytes([1, 0, 4 + 4]) + (1380).to_bytes(2, "little") + (420).to_bytes(2, "little")
            + bytes([0x02, 200, 0x03, 220]))


def _ingest_all(db, at):
    for label, pk in [("steps:0", STEPS), ("hr:2026-11-14", HR), ("hrv:2026-11-14", HRV),
                      ("stress:2026-11-14", STRESS), ("big:sleep", [SLEEP])]:
        store.add_raw(db, at, label, pk)
        ingest.ingest(db, label, pk, at)


def test_ingest_routes_every_label(db):
    _ingest_all(db, datetime(2026, 11, 14, 9, 0))
    kinds = dict(db.execute("SELECT kind, COUNT(*) FROM samples GROUP BY kind").fetchall())
    assert kinds == {"steps": 1, "calories": 1, "distance": 1, "hr": 2, "hrv": 2, "stress": 1}
    assert store.sleep_for_day(db, date(2026, 11, 14))["start"] == datetime(2026, 11, 13, 23, 0)


def test_reparse_rebuilds_identical_derived_data_and_keeps_battery(db):
    _ingest_all(db, datetime(2026, 11, 14, 9, 0))
    store.add_battery(db, datetime(2026, 11, 14, 9), 50, False, "sync-start")
    before = db.execute("SELECT * FROM samples ORDER BY kind, ts").fetchall()
    db.execute("UPDATE samples SET value = -1")  # corrupt derived data
    counts = ingest.reparse(db)
    assert db.execute("SELECT * FROM samples ORDER BY kind, ts").fetchall() == before
    assert counts["hr"] == 2 and counts["sleep_sessions"] == 1
    assert len(store.battery_history(db)) == 1


def test_three_temperature_frames_in_one_reply_give_three_days(db):
    """The R09 answers the temperature request with one frame per day, days_ago 02, 01, 00
    (docs/PROTOCOL.md 7.2). Stored as three big:temp rows, every frame is decoded by its own days_ago,
    live and on reparse; the phone's sync stores and decodes them the same way."""
    at = datetime(2026, 11, 14, 9, 0)
    frames = [big(0x25, bytes([d, 0x1E]) + bytes([150 + d] * 48)) for d in (2, 1, 0)]
    store.add_raw(db, at, "big:temp", frames)
    assert ingest.ingest(db, "big:temp", frames, at) == {"temp": 144}
    assert db.execute("SELECT COUNT(*) FROM raw_packets WHERE label = 'big:temp'").fetchone()[0] == 3
    days = db.execute("SELECT substr(ts, 1, 10), COUNT(*), MIN(value) FROM samples WHERE kind = 'temp' "
                      "GROUP BY 1 ORDER BY 1").fetchall()
    assert days == [("2026-11-12", 48, 35.2), ("2026-11-13", 48, 35.1), ("2026-11-14", 48, 35.0)]
    before = db.execute("SELECT * FROM samples ORDER BY kind, ts").fetchall()
    assert ingest.reparse(db)["temp"] == 144
    assert db.execute("SELECT * FROM samples ORDER BY kind, ts").fetchall() == before


def test_ingest_unknown_label_is_ignored(db):
    assert ingest.ingest(db, "mystery:1", [b"\x00"], datetime(2026, 11, 14)) == {}


# ---------- baseline guard ----------
def test_baseline_needs_three_nights():
    two = [{"resting_hr": 55, "hrv_night": 40, "temp_night": 36.0, "steps": 5000}] * 2
    b = S.baseline(two)
    assert b["resting_hr"] is None and b["hrv_night"] is None and b["temp_night"] is None
    assert S.baseline(two * 2)["resting_hr"] == 55


def test_readiness_calibrating_until_three_nights():
    r = S.readiness_score({"resting_hr": 50, "hrv_night": 60, "temp_night": 36.0}, S.baseline([]), 80, None)
    assert r["calibrating"] is True and set(r["parts"]) == {"sleep"}
    full = S.baseline([{"resting_hr": 55, "hrv_night": 40, "temp_night": 36.0, "steps": 5000}] * 3)
    r2 = S.readiness_score({"resting_hr": 50, "hrv_night": 60, "temp_night": 36.0}, full, 80, 5000)
    assert r2["calibrating"] is False and "resting_hr" in r2["parts"]


def test_insight_says_calibrating():
    t = S.insights({"sleep": {"score": None, "parts": {}},
                    "readiness": {"score": 80, "parts": {"sleep": 80}, "calibrating": True, "nights": 1},
                    "activity": {"score": None, "parts": {}}, "metrics": {"steps": None}, "sleep_raw": None})
    assert "Calibrating" in t["readiness"] and "1 of 3" in t["readiness"]


# ---------- real-time measurement always stopped ----------
class FakeClient:
    def __init__(self, fail):
        self.fail, self.sent = fail, []

    async def get_realtime_heart_rate(self):
        await asyncio.sleep(0)
        if self.fail:
            raise RuntimeError("link dropped")
        return [60]

    async def send_packet(self, p):
        self.sent.append(bytes(p))


@pytest.mark.parametrize("fail", [False, True])
def test_realtime_hr_always_sends_stop(fail):
    import read_connected as R
    c = FakeClient(fail)
    if fail:
        with pytest.raises(RuntimeError):
            asyncio.run(R.realtime_hr_safe(c))
    else:
        assert asyncio.run(R.realtime_hr_safe(c)) == [60]
    assert c.sent and c.sent[-1][0] == 0x6A  # stop packet


# ---------- GATT discovery filter (prepared, off by default) ----------
def test_gatt_filter_lists_only_data_services(monkeypatch):
    import read_connected as R
    monkeypatch.delenv("RING_GATT_FILTER", raising=False)
    assert R.gatt_services() is None
    monkeypatch.setenv("RING_GATT_FILTER", "1")
    svcs = [s.lower() for s in R.gatt_services()]
    assert "00001812-0000-1000-8000-00805f9b34fb" not in svcs  # HID never discovered
    assert {"6e40fff0-b5a3-f393-e0a9-e50e24dcca9e", "de5bf728-d711-4e47-af26-65e3012a5dc7",
            "0000180a-0000-1000-8000-00805f9b34fb"} <= set(svcs)
