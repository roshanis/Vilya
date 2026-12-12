"""Tests for PR 910: exact numerical score contributor breakdown and data-confidence indicator."""

from datetime import datetime
import pytest

import scores


def test_readiness_breakdown_identities_and_confidence():
    result = {
        "score": 87,
        "parts": {
            "resting_hr": 95,
            "hrv": 65,
            "temperature": 100,
            "sleep": 88,
            "activity_balance": 100,
        },
        "calibrating": False,
        "nights": 14,
    }
    b = scores.score_breakdown("readiness", result)
    assert b is not None
    assert b["coverage_pct"] == 100
    assert b["missing"] == []
    assert b["confidence"] == {"level": "high", "label": "High confidence", "detail": None}
    assert sum(c["max_points"] for c in b["contributors"]) == 100
    assert sum(c["points"] for c in b["contributors"]) == 87
    assert b["baseline"] + sum(c["delta"] for c in b["contributors"]) == 87
    by_name = {c["name"]: c for c in b["contributors"]}
    assert by_name["hrv"]["delta"] == -5


def test_confidence_tiers_learning_low_moderate_and_high():
    learning = scores.score_breakdown(
        "readiness", {"score": 82, "parts": {"sleep": 82}, "calibrating": True, "nights": 2}
    )
    assert learning["confidence"]["level"] == "learning"
    assert "2 of 3 nights" in learning["confidence"]["detail"]

    low = scores.score_breakdown(
        "readiness", {"score": 78, "parts": {"sleep": 78}, "calibrating": False, "nights": 10}
    )
    assert low["coverage_pct"] == 25
    assert low["confidence"]["level"] == "low"
    assert low["confidence"]["label"] == "Limited data"
    assert "resting heart rate" in low["confidence"]["detail"]
    assert low["baseline"] + sum(c["delta"] for c in low["contributors"]) == 78

    moderate = scores.score_breakdown(
        "readiness",
        {"score": 84, "parts": {"resting_hr": 86, "hrv": 80, "sleep": 86}, "calibrating": False, "nights": 14},
    )
    assert moderate["coverage_pct"] == 75
    assert moderate["confidence"]["level"] == "moderate"
    assert moderate["missing"] == ["temperature", "activity_balance"]
    assert moderate["baseline"] + sum(c["delta"] for c in moderate["contributors"]) == 84


def test_real_sleep_and_activity_scores_break_down_exactly():
    sl = scores.sleep_score(
        {
            "start": datetime(2026, 11, 17, 23, 0),
            "end": datetime(2026, 11, 18, 6, 45),
            "stages": [
                (datetime(2026, 11, 17, 23, 0), "light", 220),
                (datetime(2026, 11, 18, 2, 40), "deep", 90),
                (datetime(2026, 11, 18, 4, 10), "rem", 110),
                (datetime(2026, 11, 18, 6, 0), "awake", 45),
            ],
        }
    )
    sb = scores.score_breakdown("sleep", sl)
    assert sb is not None
    assert sb["coverage_pct"] == 100
    assert sum(c["max_points"] for c in sb["contributors"]) == 100
    assert sum(c["points"] for c in sb["contributors"]) == sl["score"]
    assert sb["baseline"] + sum(c["delta"] for c in sb["contributors"]) == sl["score"]

    act = scores.activity_score({"steps": 4230, "active_hours": 6})
    ab = scores.score_breakdown("activity", act)
    assert ab is not None
    assert sum(c["points"] for c in ab["contributors"]) == act["score"]
    assert ab["baseline"] + sum(c["delta"] for c in ab["contributors"]) == act["score"]

    assert scores.score_breakdown("sleep", {"score": None, "parts": {}}) is None
    with pytest.raises(ValueError):
        scores.score_breakdown("unknown", {"score": 50, "parts": {"x": 50}})
