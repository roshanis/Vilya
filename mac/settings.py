# SPDX-License-Identifier: MIT
"""The Mac's settings: settings.local.json in the project folder (git-ignored, like every *.local.json).

What it holds (both parts are optional; anything left out keeps its default):

    {
      "schema": 1,
      "logging": {"heart_rate": {"enabled": true, "interval_min": 30}, "spo2": {"enabled": false}},
      "icloud_backup": true
    }

- "logging": what the ring measures on its own. Each state is true or false; the heart-rate interval
  is one of 5, 10, ... 60 minutes. The sync re-applies it every time (a dead battery can reset it).
- "icloud_backup": whether backup_db.sh also copies the backups and today.json into iCloud Drive.

Change it with ./vilya settings (no need to open the file):

    ./vilya settings                       show every setting
    ./vilya settings heart-rate 15         heart rate every 15 minutes (5, 10, ... 60)
    ./vilya settings heart-rate off        heart rate logging off (on turns it back on)
    ./vilya settings spo2 off              also: stress, hrv, temperature (on or off)
    ./vilya settings icloud off            keep backups on this Mac only
    ./vilya settings reset                 back to the defaults; never turns the iCloud copy on

A settings file that cannot be used (also: a link to another file, or one other users can change) is
never guessed at: the sync then leaves the ring's settings as
they are (and still reads the history), and the backup skips the iCloud copy (the local copy is still
made). Both say why.

This module imports nothing for Bluetooth, so backup_db.sh can ask it about iCloud:
    python mac/settings.py icloud-check    exits 0 for on, 1 for off, 2 (printing why) for a broken file
"""
from __future__ import annotations

import contextlib
import json
import os
import stat
import sys
import tempfile
from pathlib import Path

_HERE_DIR = Path(__file__).resolve().parent
HERE = _HERE_DIR.parent if _HERE_DIR.name == "mac" else _HERE_DIR
SETTINGS_FILE = HERE / "settings.local.json"

# Logging profile (2026-11-14). HR every 30 min still gives ~12 overnight readings for resting HR.
# An earlier profile with HR every 10 min coincided with a fast battery drain, but the cause of that
# drain is not established. SpO2 is on even though the ring can't limit it to nights and it is the
# costliest optical measurement.
DEFAULT_LOGGING = {
    "heart_rate": {"enabled": True, "interval_min": 30},
    "spo2": {"enabled": True},  # costs battery; the ring can't limit SpO2 to nights
    "stress": {"enabled": True},
    "hrv": {"enabled": True},
    "temperature": {"enabled": True},
}
DEFAULT_ICLOUD = True
# Same names as read_connected.PREFS and the same intervals as read_connected.HR_INTERVALS_OK
# (docs/PROTOCOL.md); a test keeps them equal. Kept here so this module never imports Bluetooth code.
LOGGING_NAMES = tuple(DEFAULT_LOGGING)
HR_INTERVALS_OK = range(5, 61, 5)
ICLOUD_ON, ICLOUD_OFF, BROKEN = 0, 1, 2  # exit codes of `settings.py icloud-check`
# What a person types after ./vilya settings, and the setting it means.
TYPED_NAMES = {"heart-rate": "heart_rate", "spo2": "spo2", "stress": "stress", "hrv": "hrv",
               "temperature": "temperature", "icloud": "icloud_backup"}


class SettingsProblem(ValueError):
    """settings.local.json exists but cannot be used. The message says why, in plain words."""


class WrongValue(SettingsProblem):
    """What was typed after ./vilya settings is not a setting or not one of its values. The file is fine
    and unchanged, so the answer is the accepted values, never a reset."""


def profile_problems(profile) -> list[str]:
    """Reasons why a logging profile must not be written to the ring; empty when it is fine."""
    if not isinstance(profile, dict):
        return ["it is not a dictionary"]
    out = []
    for name, want in profile.items():
        if name not in LOGGING_NAMES:
            out.append(f"{name!r} is not one of {', '.join(LOGGING_NAMES)}")
        elif not isinstance(want, dict) or type(want.get("enabled")) is not bool:
            out.append(f'{name}: "enabled" must be True or False')
        elif name == "heart_rate" and "interval_min" in want and not (
                type(want["interval_min"]) is int and want["interval_min"] in HR_INTERVALS_OK):
            out.append(f'heart_rate: "interval_min" is {want["interval_min"]!r}, not one of 5, 10, ... 60')
        elif name != "heart_rate" and "interval_min" in want:
            out.append(f'{name}: "interval_min" is only for heart_rate')
        elif set(want) - ({"enabled", "interval_min"} if name == "heart_rate" else {"enabled"}):
            extra = sorted(set(want) - {"enabled", "interval_min"})
            out.append(f"{name}: {', '.join(map(repr, extra))} is not part of this setting")
    return out


def read_file(path: Path | None = None) -> dict:
    """The settings file as written ({} when there is none). Raises SettingsProblem when it is unusable."""
    path = SETTINGS_FILE if path is None else Path(path)
    try:
        st = path.lstat()
    except FileNotFoundError:
        return {}
    except OSError as e:
        raise SettingsProblem(f"{path.name} cannot be read ({getattr(e, 'strerror', None) or e})")
    # It decides what is written to the ring and what goes to iCloud: only a plain file that only you can change.
    if stat.S_ISLNK(st.st_mode):
        raise SettingsProblem(f"{path.name} is a link to another file, which is not used")
    if not stat.S_ISREG(st.st_mode):
        raise SettingsProblem(f"{path.name} is not a plain file")
    if st.st_mode & 0o022:
        raise SettingsProblem(f"{path.name} can be changed by other users of this Mac (run: chmod 600 {path.name})")
    try:
        text = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return {}
    except (OSError, UnicodeDecodeError) as e:
        raise SettingsProblem(f"{path.name} cannot be read ({getattr(e, 'strerror', None) or e})")
    try:
        data = json.loads(text)
    except (ValueError, RecursionError):
        raise SettingsProblem(f"{path.name} is not valid JSON")
    if not isinstance(data, dict):
        raise SettingsProblem(f"{path.name} does not hold settings")
    if data.get("schema", 1) != 1 or type(data.get("schema", 1)) is not int:
        raise SettingsProblem(f"{path.name}: its schema is {data.get('schema')!r}, not 1")
    unknown = sorted(set(data) - {"schema", "logging", "icloud_backup"})
    if unknown:
        raise SettingsProblem(f"{path.name}: {', '.join(map(repr, unknown))} is not a setting")
    if "icloud_backup" in data and type(data["icloud_backup"]) is not bool:
        raise SettingsProblem(f'{path.name}: "icloud_backup" must be true or false')
    if "logging" in data:
        problems = profile_problems(data["logging"])
        if problems:
            raise SettingsProblem(f"{path.name}: {'; '.join(problems)}")
    return data


def logging_profile(path: Path | None = None) -> dict:
    """The defaults with the file's logging part laid over them, setting by setting."""
    own = read_file(path).get("logging", {})
    out = {name: dict(want) for name, want in DEFAULT_LOGGING.items()}
    for name, want in own.items():
        out[name] = {**out[name], **want}
    problems = profile_problems(out)  # e.g. an interval laid over a setting that has none
    if problems:
        raise SettingsProblem("; ".join(problems))
    return out


def icloud_backup(path: Path | None = None) -> bool:
    return read_file(path).get("icloud_backup", DEFAULT_ICLOUD)


def write_file(data: dict, path: Path | None = None) -> None:
    """Through a temp file of its own in the same folder, then a rename: a cut-off write never leaves
    half a file. The temp name ends in .local.json, so git ignores it too."""
    path = SETTINGS_FILE if path is None else Path(path)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".tmp-settings-", suffix=".local.json")  # mode 0600
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(json.dumps(data, indent=2) + "\n")
        os.replace(tmp, path)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(tmp)
        raise


def change(typed_name: str, value: str, path: Path | None = None) -> str:
    """Apply one `./vilya settings NAME VALUE` and return what changed, in words. Raises
    SettingsProblem for a name or value it does not take, and for a file it cannot use."""
    name = TYPED_NAMES.get(typed_name.lower())
    if name is None:
        raise WrongValue(f"{typed_name!r} is not a setting. Settings: {', '.join(TYPED_NAMES)}")
    value = value.lower()
    data = read_file(path)  # a broken file is reported, never overwritten
    data.setdefault("schema", 1)
    if name == "icloud_backup":
        if value not in ("on", "off"):
            raise WrongValue("icloud takes on or off")
        data["icloud_backup"] = value == "on"
        write_file(data, path)
        return f"iCloud Drive copy of the backups: {value}"
    logging = data.setdefault("logging", {})
    entry = dict(logging.get(name, {}))
    if value in ("on", "off"):
        entry["enabled"] = value == "on"
    elif name == "heart_rate" and value.isdigit() and int(value) in HR_INTERVALS_OK:
        entry.update(enabled=True, interval_min=int(value))
    elif name == "heart_rate":
        raise WrongValue("heart-rate takes on, off, or minutes: 5, 10, ... 60")
    else:
        raise WrongValue(f"{typed_name} takes on or off")
    entry.setdefault("enabled", DEFAULT_LOGGING[name]["enabled"])
    logging[name] = entry
    write_file(data, path)
    return f"{typed_name}: {describe(name, logging_profile(path)[name])}. The ring gets it at the next Mac sync."


def describe(name: str, want: dict) -> str:
    if not want["enabled"]:
        return "off"
    if name == "heart_rate":
        return f"on, every {want.get('interval_min', DEFAULT_LOGGING['heart_rate']['interval_min'])} minutes"
    return "on"


def show(path: Path | None = None) -> str:
    profile = logging_profile(path)
    rows = [f"  {typed:<12} {describe(name, profile[name])}" for typed, name in TYPED_NAMES.items()
            if name in profile]
    rows.append(f"  {'icloud':<12} {'on' if icloud_backup(path) else 'off'}")
    where = "settings.local.json" if (SETTINGS_FILE if path is None else Path(path)).exists() else "defaults"
    return f"Mac settings ({where}):\n" + "\n".join(rows)


def reset(path: Path | None = None) -> str:
    """Back to the defaults, except that reset never turns the iCloud copy on: an opt-out is kept, and
    when the file is damaged (the old choice can't be read) the copy stays off. Turning it on is always
    its own step: ./vilya settings icloud on."""
    try:
        was_on = icloud_backup(path)
        why = "" if was_on else " (kept off, as you had it)"
    except SettingsProblem:
        was_on, why = False, " (kept off: the old settings could not be read)"
    write_file({"schema": 1} if was_on else {"schema": 1, "icloud_backup": False}, path)
    tail = "" if was_on else "\nTo copy backups to iCloud Drive again: ./vilya settings icloud on"
    return f"Settings are back to the defaults; iCloud copy {'on' if was_on else 'off'}{why}.\n{show(path)}{tail}"


USAGE = """Usage: ./vilya settings [NAME VALUE | reset]
  ./vilya settings                    show every setting
  ./vilya settings heart-rate 15      every 5, 10, ... 60 minutes; or on / off
  ./vilya settings spo2 off           also stress, hrv, temperature: on / off
  ./vilya settings icloud off         backups stay on this Mac only
  ./vilya settings reset              back to the defaults (never turns the iCloud copy on)
These are the Mac's settings. The iPhone app has its own, on its Ring tab."""


def main(argv: list[str] | None = None, path: Path | None = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    try:
        if args == ["icloud-check"]:
            return ICLOUD_ON if icloud_backup(path) else ICLOUD_OFF
        if not args or args == ["show"]:
            print(show(path))
            return 0
        if args in (["-h"], ["--help"], ["help"]):
            print(USAGE)
            return 0
        if args == ["reset"]:
            print(reset(path))
            return 0
        if len(args) == 2:
            print(change(args[0], args[1], path))
            return 0
        print(USAGE, file=sys.stderr)
        return 2
    except WrongValue as e:
        print(f"settings: {e}. Nothing was changed.", file=sys.stderr)
        return BROKEN
    except SettingsProblem as e:
        print(f"settings: {e}. To start again from the defaults: ./vilya settings reset "
              "(it keeps the iCloud copy off unless it was clearly on)", file=sys.stderr)
        return BROKEN


if __name__ == "__main__":
    sys.exit(main())
