"""The ring's clock is set to local time only after all history has been read (test_pr905_reliability).
When it goes back (travel west, end of daylight saving), the sync now says so. Nothing else changes:
the same set-time command, at the same moment."""
import asyncio
import json
from datetime import datetime, timedelta, timezone

import ring_sync as S


class Client:
    def __init__(self):
        self.sent = []

    async def set_time(self, when):
        self.sent.append(when)


def _run(monkeypatch, offset_min):
    monkeypatch.setattr(S, "utc_offset_min", lambda now=None: offset_min)
    client = Client()
    asyncio.run(S.set_clock(client))
    return client


def test_offset_is_read_from_the_time_zone():
    assert S.utc_offset_min(datetime(2026, 3, 14, 8, tzinfo=timezone(timedelta(hours=-6)))) == -360
    assert S.utc_offset_min(datetime(2026, 3, 14, 8, tzinfo=timezone(timedelta(hours=5, minutes=30)))) == 330


def test_first_set_says_nothing_and_remembers_the_time_zone(monkeypatch, capsys):
    client = _run(monkeypatch, -360)
    assert len(client.sent) == 1
    out = capsys.readouterr().out
    assert "clock set to local time" in out and "goes back" not in out
    assert json.loads(S.CLOCK_FILE.read_text())["utc_offset_min"] == -360


def test_travelling_west_is_noted_and_the_clock_is_still_set(monkeypatch, capsys):
    _run(monkeypatch, 330)  # India
    capsys.readouterr()
    client = _run(monkeypatch, -360)  # back in US Central
    assert len(client.sent) == 1
    out = capsys.readouterr().out
    assert "goes back 11 h 30 min" in out and "read first and is saved" in out
    assert json.loads(S.CLOCK_FILE.read_text())["utc_offset_min"] == -360


def test_end_of_daylight_saving_is_noted_once(monkeypatch, capsys):
    _run(monkeypatch, -300)
    capsys.readouterr()
    _run(monkeypatch, -360)
    assert "goes back 1 h 00 min" in capsys.readouterr().out
    _run(monkeypatch, -360)  # the next morning: same time zone, nothing to say
    assert "goes back" not in capsys.readouterr().out


def test_travelling_east_says_nothing(monkeypatch, capsys):
    _run(monkeypatch, -360)
    _run(monkeypatch, 330)
    assert "goes back" not in capsys.readouterr().out


def test_an_unreadable_note_is_treated_as_unknown(monkeypatch, capsys):
    S.CLOCK_FILE.write_text("{not json")
    client = _run(monkeypatch, -360)
    assert len(client.sent) == 1 and "goes back" not in capsys.readouterr().out


def test_the_clock_note_is_private_and_replaces_a_link_instead_of_following_it(monkeypatch, tmp_path):
    target = tmp_path / "someone-elses-file"
    target.write_text("keep me")
    S.CLOCK_FILE.symlink_to(target)
    assert S.clock_moved_back(-360) == 0  # never read through a link
    _run(monkeypatch, -360)
    assert target.read_text() == "keep me"
    assert not S.CLOCK_FILE.is_symlink() and S.CLOCK_FILE.stat().st_mode & 0o077 == 0
