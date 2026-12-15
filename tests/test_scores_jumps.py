"""The rare places where a small change moves a score a lot (docs/SCORES.md, "Where a score can jump").

These used to be promise S9 ("one more unit never moves a score much"). Codex's review showed it was
not true, and the owner chose to drop S9 on 2026-12-13. The jumps are pinned here so a change to the
scoring that makes them bigger, or removes them, is seen and the guide updated with it.
"""
import sys
from datetime import date, datetime, timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "reference"))
import scores  # noqa: E402

MIDNIGHT = datetime(2026, 1, 1, 0, 0)


def _night(stages):
    minutes = sum(m for _, _, m in stages)
    return {"start": MIDNIGHT, "end": MIDNIGHT + timedelta(minutes=minutes), "stages": stages}


def test_sleep_first_minute_of_deep_adds_its_part():
    light = [(MIDNIGHT, "light", 5)]
    deep = light + [(MIDNIGHT + timedelta(minutes=5), "deep", 1)]
    assert scores.sleep_score(_night(light))["score"] == 35
    assert scores.sleep_score(_night(deep))["score"] == 50


def test_readiness_heart_rate_alone_is_5_points_per_bpm():
    usual = {"resting_hr": 58.0, "nights": 14}
    assert scores.readiness_score({"resting_hr": 58.0}, usual, None, None)["score"] == 85
    assert scores.readiness_score({"resting_hr": 59.0}, usual, None, None)["score"] == 80


def test_readiness_heart_rate_rounding_can_add_one_more_point():
    usual = {"resting_hr": 72.5, "nights": 14}
    assert scores.readiness_score({"resting_hr": 88.0}, usual, None, None)["score"] == 8
    assert scores.readiness_score({"resting_hr": 89.0}, usual, None, None)["score"] == 2


def test_readiness_narrow_normal_range_makes_1_bpm_count_more():
    today = date(2026, 3, 1)

    def metrics(rhr_today):
        def day(d):
            back = (today - d).days
            if back == 0:
                rhr = rhr_today
            elif back in (1, 2):
                rhr = 57.0
            elif 3 <= back <= 6:
                rhr = None          # not worn
            else:
                rhr = 55.0          # 4 weeks at 55
            return {"date": d, "sleep": None, "resting_hr": rhr, "hrv_night": None,
                    "temp_night": None, "steps": None, "active_hours": None}
        return day

    assert scores.daily(metrics(57.0), today)["readiness"]["score"] == 80
    assert scores.daily(metrics(58.0), today)["readiness"]["score"] == 73


def test_activity_250th_step_adds_an_active_hour():
    assert scores.activity_score({"steps": 249, "active_hours": 0})["score"] == 1
    assert scores.activity_score({"steps": 250, "active_hours": 1})["score"] == 6
