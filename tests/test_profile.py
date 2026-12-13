import asyncio
import json
from argparse import Namespace
from datetime import datetime

import pytest

import ring_sync as S
from ring_standin import RingStandIn
from ring_sync import PROFILE, profile_drift, profile_problems


def test_no_drift_when_matching():
    cur = {k: dict(v) for k, v in PROFILE.items()}
    assert profile_drift(cur, PROFILE) == []


def test_drift_detects_reset_ring_and_interval_change():
    reset = {k: {"enabled": False, "interval_min": 30} for k in PROFILE}  # battery died -> all off
    assert set(profile_drift(reset, PROFILE)) == {k for k, v in PROFILE.items() if v["enabled"]}
    cur = {k: dict(v) for k, v in PROFILE.items()}
    cur["heart_rate"]["interval_min"] = 10
    assert profile_drift(cur, PROFILE) == ["heart_rate"]


def test_unreadable_setting_counts_as_drift():
    assert "hrv" in profile_drift({"hrv": {"error": "no reply"}}, PROFILE)


def test_heart_rate_interval_is_defined_once():
    # read_connected.py --enable-logging and the sync profile must write the same interval
    import read_connected
    assert read_connected.HR_INTERVAL_MIN == PROFILE["heart_rate"]["interval_min"]


# ---------- a profile is checked before it is written ----------
def test_the_profile_in_ring_sync_has_no_problems():
    assert profile_problems(PROFILE) == []
    assert profile_problems({"heart_rate": {"enabled": False}}) == []  # no interval given: fine
    assert profile_problems({}) == []


BAD_PROFILES = [
    ({**PROFILE, "heart_rate": {"enabled": True, "interval_min": 7}}, "not one of 5, 10, ... 60"),
    ({**PROFILE, "heart_rate": {"enabled": True, "interval_min": 90}}, "not one of 5, 10, ... 60"),
    ({**PROFILE, "heart_rate": {"enabled": True, "interval_min": 0}}, "not one of 5, 10, ... 60"),
    ({**PROFILE, "heart_rate": {"enabled": True, "interval_min": "30"}}, "not one of 5, 10, ... 60"),
    ({**PROFILE, "heart_rate": {"enabled": True, "interval_min": 30.0}}, "not one of 5, 10, ... 60"),
    ({**PROFILE, "heart_rate": {"enabled": True, "interval_min": None}}, "not one of 5, 10, ... 60"),
    ({**PROFILE, "heart_rate": {"enabled": False, "interval_min": 7}}, "not one of 5, 10, ... 60"),
    ({**PROFILE, "spo2": {"enabled": True, "interval_min": 30}}, 'spo2: "interval_min" is only for heart_rate'),
    ({**PROFILE, "spo2": {"enabled": "off"}}, 'spo2: "enabled" must be True or False'),
    ({**PROFILE, "spo2": {"enabled": 0}}, 'spo2: "enabled" must be True or False'),
    ({**PROFILE, "spo2": {}}, 'spo2: "enabled" must be True or False'),
    ({**PROFILE, "spo2": True}, 'spo2: "enabled" must be True or False'),
    ({**PROFILE, "SPO2": {"enabled": True}}, "'SPO2' is not one of heart_rate, spo2, stress, hrv, temperature"),
    ([("spo2", True)], "it is not a dictionary"),
    (None, "it is not a dictionary"),
]


@pytest.mark.parametrize("profile, said", BAD_PROFILES, ids=lambda x: str(x)[-48:])
def test_profile_problems_says_what_is_wrong(profile, said):
    assert any(said in problem for problem in profile_problems(profile))


def _keep(ring, monkeypatch, tmp_path, profile=PROFILE):
    """The profile goes where a person's choice lives: the "logging" part of settings.local.json."""
    import settings
    monkeypatch.setattr(S, "HERE", tmp_path)
    monkeypatch.setattr(settings, "SETTINGS_FILE", tmp_path / "settings.local.json")
    (tmp_path / "settings.local.json").write_text(json.dumps({"schema": 1, "logging": profile}))
    asyncio.run(S.keep_profile(None, ring, datetime(2026, 3, 14, 8, 0, 5)))


def test_keep_profile_writes_the_profile_when_the_ring_differs(monkeypatch, tmp_path, capsys):
    ring = RingStandIn(enabled=False, interval_min=10)
    _keep(ring, monkeypatch, tmp_path)
    assert len(ring.sent) == len(PROFILE) and (0x16, [0x02, 0x01, 30]) in ring.sent
    said = capsys.readouterr().out.strip()
    assert "logging profile re-applied" in said and said.endswith("; verified")
    saved = json.loads((tmp_path / "settings-backup-20260314-080005.json").read_text())
    assert saved["heart_rate"]["enabled"] is False and saved["heart_rate"]["interval_min"] == 10


def test_keep_profile_writes_nothing_when_the_ring_matches(monkeypatch, tmp_path, capsys):
    ring = RingStandIn(enabled=True, interval_min=30)
    _keep(ring, monkeypatch, tmp_path)
    assert ring.sent == [] and list(tmp_path.glob("settings-backup-*")) == []
    assert "logging profile OK" in capsys.readouterr().out


def test_keep_profile_does_not_say_verified_when_the_ring_keeps_another_interval(monkeypatch, tmp_path, capsys):
    ring = RingStandIn(enabled=True, interval_min=10, keeps_interval=True)
    _keep(ring, monkeypatch, tmp_path)
    said = capsys.readouterr().out
    assert "NOT accepted: ['heart_rate']" in said and "verified" not in said


@pytest.mark.parametrize("profile, said", BAD_PROFILES, ids=lambda x: str(x)[-48:])
def test_keep_profile_writes_nothing_for_a_profile_with_a_problem(monkeypatch, tmp_path, capsys, profile, said):
    ring = RingStandIn(enabled=False, interval_min=10)
    _keep(ring, monkeypatch, tmp_path, profile)  # must not raise: the sync goes on and reads the history
    assert ring.sent == [] and list(tmp_path.glob("settings-backup-*")) == []
    out = capsys.readouterr().out
    assert "the logging settings were not used" in out and said in out
    assert "The ring's logging settings were left as they are." in out


def test_the_sync_runs_the_profile_step_after_battery_and_before_history_and_clock(monkeypatch):
    order = []

    class Client:
        async def __aenter__(self):
            return self

        async def __aexit__(self, *exc):
            return False

        async def set_time(self, when):
            order.append("clock")

    class Stop(Exception):
        pass

    async def found():
        return Namespace(name="ring stand-in")

    async def battery(client, db, source):
        order.append("battery")
        return Namespace(battery_level=80, charging=False)

    async def keep(client, tap, started):
        order.append("profile")
        raise Stop  # the test ends here, before history requests and clock set

    monkeypatch.setattr(S, "connected_ring", found)
    monkeypatch.setattr(S, "make_client", lambda dev: Client())
    monkeypatch.setattr(S, "Tap", lambda client: object())
    monkeypatch.setattr(S, "_battery", battery)
    monkeypatch.setattr(S, "keep_profile", keep)
    with pytest.raises(Stop):
        asyncio.run(S.sync(None, datetime(2026, 3, 14, 8)))
    assert order == ["battery", "profile"]
