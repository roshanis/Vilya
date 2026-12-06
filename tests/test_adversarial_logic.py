import json, re
from datetime import date, datetime, timedelta
import parsers as P, store, scores, build_dashboard as B

NOW = datetime(2026, 11, 13, 12, 0)
def fr(t, body): return bytes([0xBC, t, len(body) & 255, len(body) >> 8, 0, 0]) + bytes(body)

def test_wrong_frame_type_parsed_as_sleep():
    # a late SpO2 frame landing in the sleep window is parsed blindly by label
    spo2 = fr(0x2a, [1] + [95, 99] * 24 + [0] + [90, 96] * 24)
    frames = P.reassemble_bigdata([spo2])
    assert P.parse_sleep(frames[0], NOW) == []  # should reject type != 0x27

def test_stress_slots_spill_into_next_day():
    pkts = [bytes([0x37, n] + [50] * 13 + [0]) for n in range(1, 6)]
    out = P.parse_stress(pkts, NOW)
    assert all(t.date() == NOW.date() for t, _ in out), max(t for t, _ in out)

def test_hr_missing_packet_silently_shifts_times():
    p0 = bytes([0x15, 0, 4, 5] + [0] * 12)
    p1 = bytes([0x15, 1, 0, 0, 0, 0] + [60] * 9 + [0])
    p2 = bytes([0x15, 2] + [61] * 13 + [0])
    p3 = bytes([0x15, 3] + [62] * 13 + [0])
    full = dict(P.parse_hr_log([p0, p1, p2, p3], NOW))
    lost = dict(P.parse_hr_log([p0, p1, p3], NOW))
    t62 = datetime(2026, 11, 13, 0, 0) + timedelta(minutes=5 * 22)
    assert full[t62] == 62 and lost.get(t62) == 62  # packet 3 must stay at its slot

def test_hr_duplicate_packet_double_counts():
    p0 = bytes([0x15, 0, 3, 5] + [0] * 12)
    p1 = bytes([0x15, 1, 0, 0, 0, 0] + [60] * 9 + [0])
    p2 = bytes([0x15, 2] + [61] * 13 + [0])
    assert P.parse_hr_log([p0, p1, p2, p2], NOW) == P.parse_hr_log([p0, p1, p2], NOW)

def test_sleep_stage_pk_collision_steals_rows():
    db = store.connect(":memory:")
    a = {"start": datetime(2026, 11, 12, 23), "end": datetime(2026, 11, 13, 7),
         "stages": [(datetime(2026, 11, 12, 23), "light", 480)]}
    b = {"start": datetime(2026, 11, 12, 22), "end": datetime(2026, 11, 13, 6),
         "stages": [(datetime(2026, 11, 12, 22), "light", 60), (datetime(2026, 11, 12, 23), "deep", 420)]}
    store.upsert_sleep(db, [a]); store.upsert_sleep(db, [b])
    # Overlapping sessions = the ring revising the same night: B replaces A
    # entirely and keeps all of its own stages (stage PK is now (session, ts)).
    assert db.execute("SELECT start FROM sleep_sessions").fetchall() == [("2026-11-12T22:00",)]
    n = db.execute("SELECT COUNT(*) FROM sleep_stages WHERE session=?", ("2026-11-12T22:00",)).fetchone()[0]
    assert n == 2
    assert db.execute("SELECT COUNT(*) FROM sleep_stages").fetchone()[0] == 2

def test_revised_session_start_leaves_stale_duplicate():
    db = store.connect(":memory:")
    mk = lambda st: {"start": st, "end": datetime(2026, 11, 13, 7), "stages": [(st, "light", 400)]}
    store.upsert_sleep(db, [mk(datetime(2026, 11, 12, 23))])
    store.upsert_sleep(db, [mk(datetime(2026, 11, 12, 23, 5))])
    assert db.execute("SELECT COUNT(*) FROM sleep_sessions").fetchone()[0] == 1

def test_missing_prev_day_steps_penalises_readiness_balance():
    r = scores.readiness_score({}, {"steps": 8000}, None, 0)
    assert r["parts"].get("activity_balance") is None  # no data != zero steps

def test_empty_day_gets_activity_zero_not_none():
    db = store.connect(":memory:")
    assert scores.activity_score(store.day_metrics(db, date(2026, 11, 13)))["score"] is None

def test_script_breakout():
    db = store.connect(":memory:")
    db.execute("INSERT INTO sync_runs (synced_at, battery, notes) VALUES (?,?,?)", ("<!--<script>x", None, ""))
    html = B.build(db, date(2026, 11, 13))
    blob = re.search(r"const DATA = (.*?);\n", html).group(1)
    assert "<!--" not in blob and "<script" not in blob.lower()
    json.loads(blob.replace("<\\/", "</"))

def test_battery_none_text():
    db = store.connect(":memory:")
    db.execute("INSERT INTO sync_runs (synced_at, battery, notes) VALUES (?,?,?)", ("2026-11-13T10:00", None, ""))
    assert "None" not in B.build(db, date(2026, 11, 13))

def test_sleep_assigned_to_wrong_day_when_end_before_start_same_day():
    # start 23:30 end 00:30 reported with days_ago=0 -> start prior day, end today
    body = [1, 0, 6, 23*60+30 & 255, (23*60+30) >> 8, 30, 0, 2, 60]  # L = 4 + 2 x 1 stage
    s = P.parse_sleep(fr(0x27, body), NOW)[0]
    assert s["start"] == datetime(2026, 11, 12, 23, 30) and s["end"] == datetime(2026, 11, 13, 0, 30)
