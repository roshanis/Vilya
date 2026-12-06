from datetime import datetime

import scores as S

SL = {"start": datetime(2026, 11, 14, 1, 22), "end": datetime(2026, 11, 14, 7, 38),
      "stages": [(None, "light", 236), (None, "deep", 81), (None, "rem", 41), (None, "awake", 18)]}


def test_sleep_insight_names_short_night_and_low_rem():
    txt = S.insights({"sleep": S.sleep_score(SL), "readiness": {"score": 82, "parts": {"sleep": 75}, "calibrating": True, "nights": 1},
                      "activity": {"score": 15, "parts": {"steps": 11}},
                      "metrics": {"steps": 1135}, "sleep_raw": SL})
    assert "5h 58m" in txt["sleep"] and "REM" in txt["sleep"]
    assert "baseline" in txt["readiness"].lower()
    assert "1,135" in txt["activity"]


def test_insights_without_data():
    t = S.insights({"sleep": {"score": None, "parts": {}}, "readiness": {"score": None, "parts": {}},
                    "activity": {"score": None, "parts": {}}, "metrics": {"steps": None}, "sleep_raw": None})
    assert all("No " in v or "no " in v for v in t.values())


def test_kcal_from_small_calories():
    assert S.kcal(27390) == 27.4 and S.kcal(None) is None
