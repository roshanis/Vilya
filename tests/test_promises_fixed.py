# SPDX-License-Identifier: MIT
"""The promises in docs/PROMISES.md: the checks that need no extra package.

- the saved random months for the phone (Golden/promises.json) match today's Python (S5);
- fixed examples on both sides of each threshold, with the numbers written out here rather than read
  from the code, so changing a threshold fails a test (S4, S6–S9, N1, N2, N7);
- direct checks for Ring Safety (R1–R3), Data Safety (D1–D3), Privacy (P1–P4), and Wording &
  Readability (W1–W2);
- docs/PROMISES.md lists every promise the tests check, and every listed promise has a test here or
  in tests/test_promises.py.

The random-input checks are in tests/test_promises.py (they need `hypothesis`). Every value is made up.
"""
import re
import sqlite3
import subprocess
import sys
from datetime import date, datetime, timedelta
from pathlib import Path

import pytest

import body_drift
import ring_guard
import ring_pin
import scores
import store
import vilya

ROOT = Path(__file__).resolve().parent.parent
IOS_APP = ROOT / "ios" / "RingDiary" / "RingDiary"
IOS_WIDGET = ROOT / "ios" / "RingDiary" / "RingWidget"
IOS_SHARED = ROOT / "ios" / "RingDiary" / "Shared"
RINGKIT = ROOT / "ios" / "RingKit" / "Sources"
CORE = ROOT / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore"
DAY = date(2026, 11, 30)


def days_before(n_with, key, value, total=34, extra=None):
    """A metrics callable: `key` has `value` on the n_with days just before DAY, nothing else (plus
    `extra` on DAY itself)."""
    rows = {}
    for i in range(1, total + 1):
        d = DAY - timedelta(days=i)
        rows[d] = {"date": d.isoformat(), key: value if i <= n_with else None}
    rows[DAY] = {"date": DAY.isoformat(), **(extra or {})}

    def get(d):
        r = {"date": d.isoformat(), "steps": None, "distance_m": None, "active_hours": None,
             "resting_hr": None, "hrv_night": None, "temp_night": None, "sleep": None}
        r.update(rows.get(d, {}))
        return r
    return get


# ------------------------------------------------------------------ S4 at its thresholds

@pytest.mark.parametrize("key", ["resting_hr", "hrv_night", "temp_night"])
def test_S4_learning_ends_at_3_prior_nights_not_before(key):
    value = {"resting_hr": 55.0, "hrv_night": 45.0, "temp_night": 35.2}[key]
    today = {key: value}
    two = scores.daily(days_before(2, key, value, extra=today), DAY)["readiness"]
    three = scores.daily(days_before(3, key, value, extra=today), DAY)["readiness"]
    assert two["calibrating"] is True
    assert three["calibrating"] is False


def test_S4_activity_balance_needs_7_days_of_steps():
    def month(step_days):
        base = days_before(14, "resting_hr", 55.0, extra={"resting_hr": 55.0})

        def get(d):
            r = base(d)
            i = (DAY - d).days
            if 1 <= i <= step_days:
                r["steps"] = 8000
            return r
        return get
    six = scores.daily(month(6), DAY)["readiness"]
    seven = scores.daily(month(7), DAY)["readiness"]
    assert six["score"] is not None and "activity_balance" not in six["parts"]
    assert "activity_balance" in seven["parts"]


def test_S4_no_overnight_reading_no_readiness_number():
    r = scores.daily(days_before(14, "resting_hr", 55.0, extra={"steps": 9000}), DAY)["readiness"]
    assert r["score"] is None


def test_S4_normal_range_needs_21_baseline_nights_and_3_recent():
    def nights(recent, base):
        return [50.0] * recent + [None] * (7 - recent) + [50.0 + (i % 3) for i in range(base)] + [None] * (28 - base)
    assert scores.normal_range("resting_hr", nights(3, 20))["state"] == "learning"
    assert scores.normal_range("resting_hr", nights(2, 21))["state"] == "learning"
    assert scores.normal_range("resting_hr", nights(3, 21))["state"] in ("below", "within", "above")


# ------------------------------------------------------------------ N1, N2 at their thresholds

def run_of(nights):
    """60 steady days, then `nights` with resting heart rate +5 and HRV -10 (two signals off)."""
    def get(d):
        i = (DAY - d).days
        if not 0 <= i < 60:
            return {}
        hit = i < nights
        return {"resting_hr": 55.0 + (5 if hit else 0), "hrv_night": 45.0 - (10 if hit else 0), "temp_night": 35.2}
    return get


def test_N1_two_nights_no_nudge_three_nights_nudge():
    assert body_drift.compute(DAY, run_of(2)) is None
    got = body_drift.compute(DAY, run_of(3))
    assert got["nights"] == 3
    assert "3 nights" in got["headline"]


def test_N1_the_count_stops_at_exactly_14():
    assert body_drift.compute(DAY, run_of(14))["nights"] == 14
    assert body_drift.compute(DAY, run_of(20))["nights"] == 14


def test_N2_doctor_line_from_5_nights_not_at_4():
    assert body_drift.compute(DAY, run_of(4))["doctor_line"] == ""
    assert body_drift.compute(DAY, run_of(5))["doctor_line"] == "If this continues, a chat with your doctor may help."


@pytest.mark.parametrize("spiked", ["resting_hr", "hrv_night", "temp_night"])
def test_N7_one_spiked_signal_with_others_steady_never_nudges(spiked):
    """Even when all three signals exist and one spikes far off baseline for 5 nights while the
    other two stay steady on baseline, the nudge never shows."""
    def get(d):
        i = (DAY - d).days
        if not 0 <= i < 60:
            return {}
        hit = i < 5
        row = {"resting_hr": 55.0, "hrv_night": 50.0, "temp_night": 35.2}
        if hit:
            if spiked == "resting_hr":
                row["resting_hr"] = 75.0
            elif spiked == "hrv_night":
                row["hrv_night"] = 15.0
            else:
                row["temp_night"] = 37.5
        return row
    assert body_drift.compute(DAY, get) is None


# ------------------------------------------------------------------ S6–S9: smoothness, unknown stages, personal, guidance

def _sleep_record(day_obj: date, bed_hour: int, asleep_min: int = 460) -> dict:
    bed = datetime(day_obj.year, day_obj.month, day_obj.day, bed_hour, 0)
    if bed_hour >= 18:
        bed -= timedelta(days=1)
    deep = int(asleep_min * 0.20)
    rem = int(asleep_min * 0.22)
    light = asleep_min - deep - rem
    awake = 15
    end = bed + timedelta(minutes=asleep_min + awake)
    return {
        "start": bed,
        "end": end,
        "stages": [
            (bed, "light", light),
            (bed + timedelta(minutes=light), "deep", deep),
            (bed + timedelta(minutes=light + deep), "rem", rem),
            (bed + timedelta(minutes=asleep_min), "awake", awake),
        ],
    }


def test_S6_no_score_cliffs_on_one_unit_changes():
    # 1-step daily activity change never jumps more than 2 points.
    for s in (0, 999, 4999, 5999, 9999, 14999, 15000):
        a = scores.activity_score({"steps": s, "active_hours": 8})["score"]
        b = scores.activity_score({"steps": s + 1, "active_hours": 8})["score"]
        assert abs(b - a) <= 2, (s, a, b)

    # 1-step yesterday change around the 0.6x and 1.5x balance boundaries never causes a cliff.
    base = {"resting_hr": 58.0, "hrv_night": 48.0, "temp_night": 35.5, "steps": 10000.0, "nights": 14}
    today = {"resting_hr": 58.0, "hrv_night": 48.0, "temp_night": 35.5}
    for s in (1, 5999, 6000, 14999, 15000, 15001):
        a = scores.readiness_score(today, base, 85, s)["score"]
        b = scores.readiness_score(today, base, 85, s + 1)["score"]
        assert abs(b - a) <= 2, (s, a, b)

    # 1-bpm RHR shift against 14-day baseline and 1-min sleep shift never jump more than 2 points.
    for rhr in range(45, 85):
        a = scores.readiness_score({**today, "resting_hr": float(rhr)}, base, 85, 9000)["score"]
        b = scores.readiness_score({**today, "resting_hr": float(rhr + 1)}, base, 85, 9000)["score"]
        assert abs(b - a) <= 2, (rhr, a, b)
    for mins in (180, 359, 419, 420, 539, 540, 600):
        a = scores.sleep_score(_sleep_record(DAY, 23, mins))["score"]
        b = scores.sleep_score(_sleep_record(DAY, 23, mins + 1))["score"]
        assert abs(b - a) <= 2, (mins, a, b)


def test_S7_unknown_sleep_stages_never_count_as_sleep():
    bed = datetime(2026, 11, 29, 23, 0)
    unknown_only = {
        "start": bed,
        "end": bed + timedelta(hours=7),
        "stages": [(bed, "stage_9", 210), (bed + timedelta(minutes=210), "0x05", 210)],
    }
    sl = scores.sleep_score(unknown_only)
    assert sl["score"] is None and sl["parts"] == {}

    # A mixed night does not count unknown minutes as sleep.
    clean = {
        "start": bed,
        "end": bed + timedelta(minutes=240),
        "stages": [(bed, "light", 150), (bed + timedelta(minutes=150), "deep", 45),
                   (bed + timedelta(minutes=195), "rem", 45)],
    }
    mixed = {
        "start": bed,
        "end": bed + timedelta(minutes=240),
        "stages": clean["stages"] + [(bed + timedelta(minutes=240), "0x05", 120)],
    }
    assert scores.sleep_score(mixed)["parts"]["total"] == scores.sleep_score(clean)["parts"]["total"]


def test_S8_scores_compare_against_own_history_not_population_averages():
    # RHR shift invariance: 45 bpm athlete vs 72 bpm adult, both at usual and both at +5 bpm.
    athlete_base = [45.0 + (i % 5 - 2) for i in range(28)]
    adult_base = [72.0 + (i % 5 - 2) for i in range(28)]
    for delta in (0.0, 5.0):
        a = scores.normal_range("resting_hr", [45.0 + delta] * 7 + athlete_base)
        b = scores.normal_range("resting_hr", [72.0 + delta] * 7 + adult_base)
        assert a["state"] == b["state"] and abs(a["points"] - b["points"]) < 1e-9

    # HRV scale invariance: 25 ms person vs 80 ms person, both at 0.85x and 1.0x their own usual.
    low_hrv = [25.0 * (0.9 + 0.05 * (i % 5)) for i in range(28)]
    high_hrv = [80.0 * (0.9 + 0.05 * (i % 5)) for i in range(28)]
    for mult in (0.85, 1.0):
        a = scores.normal_range("hrv", [25.0 * mult] * 7 + low_hrv)
        b = scores.normal_range("hrv", [80.0 * mult] * 7 + high_hrv)
        assert a["state"] == b["state"] and abs(a["points"] - b["points"]) < 1e-6

    # Skin temperature shift invariance: +0.4 C above own baseline scores identically at 35.0 C vs 36.2 C.
    t_a = scores.readiness_score(
        {"resting_hr": 55.0, "hrv_night": 50.0, "temp_night": 35.4},
        {"resting_hr": 55.0, "hrv_night": 50.0, "temp_night": 35.0, "steps": 8000.0, "nights": 14}, 85, 8000,
    )["parts"]["temperature"]
    t_b = scores.readiness_score(
        {"resting_hr": 55.0, "hrv_night": 50.0, "temp_night": 36.6},
        {"resting_hr": 55.0, "hrv_night": 50.0, "temp_night": 36.2, "steps": 8000.0, "nights": 14}, 85, 8000,
    )["parts"]["temperature"]
    assert t_a == t_b

    # Sleep timing personalization: early sleeper (21:00), night owl (02:00), and day sleeper (09:00).
    on_time = []
    for bed_h in (21, 2, 9):
        nights = [_sleep_record(DAY - timedelta(days=28 - i), bed_h) for i in range(29)]
        usual = scores.usual_sleep_midpoint(nights[:28])
        on_time.append(scores.sleep_score(nights[28], usual_midpoint=usual)["parts"]["timing"])
    assert on_time == [100, 100, 100]


def test_S9_flagged_body_signals_never_allow_a_push_day():
    # Swift CardioStrainTests checks DynamicDailyTarget directly; verify the screen passes both flags.
    cards = (IOS_APP / "DashboardCards.swift").read_text(encoding="utf-8")
    assert "flagged: page.bodySignals || !page.readiness.flagged.isEmpty" in cards
    target_tests = (ROOT / "ios" / "RingDiaryCore" / "Tests" / "RingDiaryCoreTests" / "CardioStrainTests.swift").read_text(encoding="utf-8")
    assert "testS9FlaggedDayNeverRecommendsPushDay" in target_tests


# ------------------------------------------------------------------ R1–R3: ring safety

def test_R1_destructive_ring_writes_are_refused_by_the_guard():
    def frame(cmd: int) -> bytes:
        payload = bytes([cmd]) + bytes(14)
        return payload + bytes([sum(payload) & 0xFF])

    for dangerous in (0x08, 0xFF, 0x10):
        assert ring_guard._verdict("uart", frame(dangerous)) is not None, hex(dangerous)
    assert ring_guard._verdict("unknown-channel", frame(0x03)) is not None
    # Phone write guard exists and checks outgoing packets.
    guard_swift = (RINGKIT / "RingGuard" / "PacketGuard.swift").read_text(encoding="utf-8")
    assert "public static func" in guard_swift or "public func" in guard_swift


def test_R2_history_is_read_before_setting_the_ring_clock():
    # iPhone: SyncEngine sets state.historyPulled only after historyCommands, before .setTime.
    engine = (RINGKIT / "RingSync" / "SyncEngine.swift").read_text(encoding="utf-8")
    assert engine.index("SyncPlan.historyCommands(") < engine.index("state.historyPulled =") < engine.index(".setTime(")
    # Mac: ring_sync.py pulls UART + V2 big-data history before calling await set_clock(client).
    mac_sync = (ROOT / "mac" / "ring_sync.py").read_text(encoding="utf-8")
    assert mac_sync.index("for name, req in BIG.items():") < mac_sync.index("await set_clock(client)")


def test_R3_sync_connects_only_to_the_pinned_ring(tmp_path):
    assert ring_pin.load_pin(tmp_path / "missing-pin.local.json") is None
    other = [("dev-other", "FF:FF:FF:FF:FF:FF")]
    assert ring_pin.pick_pinned(other, "00:00:00:00:00:00") is None
    matched = [("dev-mine", "00:00:00:00:00:00")] + other
    assert ring_pin.pick_pinned(matched, "00:00:00:00:00:00") == "dev-mine"


# ------------------------------------------------------------------ D1–D3: data safety

def test_D1_raw_packets_and_samples_cannot_be_deleted_during_sync(tmp_path):
    db = store.connect(tmp_path / "ring.db")
    try:
        store.add_raw(db, datetime(2026, 11, 30, 8, 0), "hr", [bytes(16)])
        store.upsert_series(db, "hr", [(datetime(2026, 11, 30, 7, 0), 56.0)])
        with store.no_deletes(db):
            with pytest.raises(sqlite3.IntegrityError):
                db.execute("DELETE FROM samples")
            with pytest.raises(sqlite3.IntegrityError):
                db.execute("DELETE FROM raw_packets")
    finally:
        db.close()


def test_D2_backup_import_is_add_only_and_refuses_views():
    sqlite_swift = (RINGKIT / "RingStore" / "SQLite.swift").read_text(encoding="utf-8")
    assert "PRAGMA trusted_schema = OFF" in sqlite_swift
    imp = (RINGKIT / "RingStore" / "HistoryImport.swift").read_text(encoding="utf-8")
    assert "WHERE type = 'table'" in imp
    assert "withNoDeletes" in imp
    assert "INSERT OR REPLACE" not in imp and "DELETE FROM" not in imp


def test_D3_damaged_db_never_overwrites_backups():
    script = (ROOT / "scripts" / "backup_db.sh").read_text(encoding="utf-8")
    assert "PRAGMA integrity_check" in script
    assert "gzip -t" in script
    phone_backup = (RINGKIT / "RingStore" / "PhoneBackup.swift").read_text(encoding="utf-8")
    assert "HistoryImport.checkSource" in phone_backup
    assert "BackupGzip.verify" in phone_backup


# ------------------------------------------------------------------ P1–P4: privacy

def test_P1_iphone_app_and_widget_have_no_network_code():
    roots = [IOS_APP, IOS_WIDGET, IOS_SHARED, RINGKIT, CORE]
    forbidden = ("URLSession", "NSURLConnection", "NWConnection", "CFNetwork", "import Network")
    hits = []
    for base in roots:
        for path in sorted(base.rglob("*.swift")):
            code = "\n".join(line.split("//", 1)[0] for line in path.read_text(encoding="utf-8").splitlines())
            for token in forbidden:
                if token in code:
                    hits.append(f"{path.relative_to(ROOT)}: {token}")
    assert hits == [], hits


def test_P2_privacy_mode_and_widget_hide_readings():
    today = (IOS_APP / "TodayView.swift").read_text(encoding="utf-8")
    assert ".redacted(reason: (privacyMode || waiting) ? .placeholder : [])" in today
    fold = (IOS_APP / "FoldCard.swift").read_text(encoding="utf-8")
    assert "redactionReasons.contains(.placeholder) ? nil : summary" in fold
    widget_provider = (IOS_WIDGET / "ScoresProvider.swift").read_text(encoding="utf-8")
    assert "read.locked" in widget_provider and "placeholder(in: context)" in widget_provider
    faces = (IOS_SHARED / "WidgetFaces.swift").read_text(encoding="utf-8")
    assert ".privacySensitive()" in faces


def test_P3_no_personal_data_or_device_ids_in_repo_or_probe():
    report = vilya.probe_report()
    assert set(report) == {"os", "os_release", "machine", "python", "sqlite", "bleak"}
    assert (ROOT / "tests" / "test_repo_privacy.py").is_file()


def test_P4_optional_sharing_and_ai_features_default_to_off():
    today = (IOS_APP / "TodayView.swift").read_text(encoding="utf-8")
    assert "@AppStorage(CheckInFirst.enabledKey) private var checkInFirst = false" in today
    sync_model = (IOS_APP / "RingSyncModel.swift").read_text(encoding="utf-8")
    assert "remindersOn = defaults.bool(forKey: Key.reminders)" in sync_model
    assert "weekReminderOn = defaults.bool(forKey: Key.weekReminder)" in sync_model
    apple_note = (IOS_APP / "AppleNoteModel.swift").read_text(encoding="utf-8")
    assert "switchOn = defaults.bool(forKey: Key.on)" in apple_note


# ------------------------------------------------------------------ W1–W2: wording and contrast

def test_W1_wellness_wording_across_nudge_and_app_copy():
    banned = ("abnormal", "diagnos", "disease", "infection", "fever", "covid", "symptom", "treat")
    texts = [body_drift.HEADLINE.format(n=3), body_drift.DOCTOR_LINE, *body_drift.SIGNAL_WORDS.values()]
    for name in ("CheckInFirst.swift", "WeekReviewWording.swift", "DoctorReportWording.swift", "HealthWording.swift"):
        text = (CORE / name).read_text(encoding="utf-8")
        texts += re.findall(r'"([^"\\]{8,})"', text)
    for text in texts:
        words = "".join(c if c.isalpha() else " " for c in text.lower()).split()
        for b in banned:
            assert not any(w.startswith(b) for w in words), (b, text)


def test_W2_text_colours_meet_wcag_aa_contrast():
    tests_dir = str(ROOT / "tests")
    if tests_dir not in sys.path:
        sys.path.insert(0, tests_dir)
    import test_app_colours as colours

    for mode in (colours.LIGHT, colours.DARK):
        card = colours.T["Surface.card"][mode]
        for name in colours.inks():
            ratio = colours.contrast(colours.T[name][mode], card)
            assert ratio >= 5.1, (name, mode, round(ratio, 2))
    dark_track = colours.T["Surface.track"][colours.DARK]
    for name in ("Ink.primary", "Ink.secondary"):
        assert colours.contrast(colours.T[name][colours.DARK], dark_track) >= 5.2


# ------------------------------------------------------------------ S5 and the list itself

@pytest.mark.skipif(sys.version_info < (3, 12), reason="sum() of floats changed in Python 3.12")
def test_S5_promise_golden_is_current():
    """The phone's PromiseGoldenTests replay these months; the file must match today's Python."""
    r = subprocess.run([sys.executable, "tools/make_promise_golden.py", "--check"], cwd=ROOT)
    assert r.returncode == 0, "run tools/make_promise_golden.py"


def test_promises_doc_lists_every_promise_tested():
    doc = (ROOT / "docs" / "PROMISES.md").read_text(encoding="utf-8")
    listed = set(re.findall(r"\*\*([SNRDPW]\d+)\*\*", doc))
    tested = set()
    for path in (ROOT / "tests" / "test_promises.py", Path(__file__)):
        for name in re.findall(r"^def test_(\w+)", path.read_text(encoding="utf-8"), re.M):
            tested |= {p for p in name.split("_") if re.fullmatch(r"[SNRDPW]\d+", p)}
    assert tested, "no promise tests found"
    assert tested <= listed, f"tested but not in docs/PROMISES.md: {sorted(tested - listed)}"
    assert listed <= tested, f"in docs/PROMISES.md but never tested: {sorted(listed - tested)}"
