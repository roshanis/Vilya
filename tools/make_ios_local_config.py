"""Write ios/RingDiary/Config/Local.xcconfig once: the Apple team id and a bundle id for Ring Diary.

    .venv/bin/python tools/make_ios_local_config.py            # finds the team by itself
    .venv/bin/python tools/make_ios_local_config.py --team ABCDE12345

The team id comes from the Apple ID signed in to Xcode (Xcode > Settings > Apple Accounts), a free
Personal Team first. If Xcode's settings don't list it, the "Apple Development" signing
certificate in the keychain is read instead (its OU field is the team id). The bundle id is
"local.ringdiary." plus 10 random characters: unique, and with no name or email in it.
The widget's bundle id is this id plus `.widget`, and the keychain group the app shares with its
widget is the team id, a dot and this id; both are worked out by the build, not written here.

An existing Local.xcconfig is never written anew, because changing the bundle id makes a new,
empty app. With --team, only the team in it is changed: every plain DEVELOPMENT_TEAM line (the last
one is the one a build takes), and nothing else. Nothing is sent anywhere.
"""
import argparse
import plistlib
import re
import secrets
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LOCAL = ROOT / "ios" / "RingDiary" / "Config" / "Local.xcconfig"
XCODE_PREFS = Path.home() / "Library" / "Preferences" / "com.apple.dt.Xcode.plist"
TEAM_RE = re.compile(r"\A[A-Z0-9]{10}\Z")


def teams_from_xcode(prefs: Path) -> list[dict]:
    """[{"id", "name", "free"}] from Xcode's settings file, or [] if there is none."""
    try:
        data = plistlib.loads(prefs.read_bytes())
    except (OSError, plistlib.InvalidFileException, ValueError):
        return []
    found = {}
    # Xcode 16.2 and later use IDEProvisioningTeamByIdentifier; IDEProvisioningTeams is the older
    # key and may hold teams of an Apple ID that is no longer signed in, so it is read only when
    # the new key has none.
    for key in ("IDEProvisioningTeamByIdentifier", "IDEProvisioningTeams"):
        groups = data.get(key) or {}
        _collect(groups.values() if isinstance(groups, dict) else [], found)
        if found:
            break
    return list(found.values())


def _collect(groups, found: dict) -> None:
    for group in groups:
        for t in group if isinstance(group, list) else []:
            tid = str(t.get("teamID", "")) if isinstance(t, dict) else ""
            if TEAM_RE.match(tid):
                free = bool(t.get("isFreeProvisioningTeam")) or t.get("teamType") == "Personal Team"
                found[tid] = {"id": tid, "name": str(t.get("teamName", "")), "free": free}


def teams_from_certificates() -> list[dict]:
    """Team ids from the OU field of "Apple Development" certificates in the keychain."""
    try:
        pems = subprocess.run(["security", "find-certificate", "-a", "-c", "Apple Development", "-p"],
                              capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.SubprocessError):
        return []
    ids = []
    for pem in re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", pems, re.S):
        try:
            subject = subprocess.run(["openssl", "x509", "-noout", "-subject"], input=pem,
                                     capture_output=True, text=True, timeout=20).stdout
        except (OSError, subprocess.SubprocessError):
            continue
        m = re.search(r"OU\s*=\s*([A-Z0-9]{10})\b", subject)
        if m and m.group(1) not in ids:
            ids.append(m.group(1))
    return [{"id": i, "name": "", "free": False} for i in ids]


def choose_team(teams: list[dict]) -> dict | None:
    free = [t for t in teams if t["free"]]
    if len(free) == 1:
        return free[0]
    return teams[0] if len(teams) == 1 else None


def new_bundle_id() -> str:
    return "local.ringdiary." + secrets.token_hex(5)


def text(team: str, bundle: str) -> str:
    return ("// Made by tools/make_ios_local_config.py. Git ignores this file. Never change the\n"
            "// bundle id: a new id is a new, empty app (docs/IPHONE.md).\n"
            f"DEVELOPMENT_TEAM = {team}\nRING_BUNDLE_ID = {bundle}\n")


_SETTING = re.compile(r"[ \t]*([A-Za-z_][A-Za-z0-9_]*)((?:\[[^\]]*\])*)[ \t]*=(.*)")
_MARK = "\ufeff"   # a byte order mark: some editors put one in front of a file


def _setting(line: str) -> tuple[str, str, str] | None:
    """(name, condition, value) for a line that sets something: "NAME = value", or with a condition
    "NAME[sdk=iphoneos*] = value". None for any other line. A // comment is not part of the line."""
    m = _SETTING.fullmatch(line.split("//", 1)[0])
    return (m.group(1), m.group(2), m.group(3).strip()) if m else None


def with_team(old: str, team: str) -> tuple[str | None, str]:
    """`old`, the text of a Local.xcconfig, with its team set to `team` and nothing else changed:
    (the new text, ""). When that cannot be done safely: (None, why), and the file is to be left alone.

    Every plain DEVELOPMENT_TEAM line gets the team, since a build takes the last one; its indentation
    and a comment after the value stay. With no such line, one is added as the last line. A team set
    for some builds only ("DEVELOPMENT_TEAM[sdk=...] = ...") is the file's own business: no guess is
    made about which line a build takes.

    A byte order mark in front of the file stays there and is not read as part of the first line.
    Whether a build reads the line behind it is not known here, so when the only plain team line is
    that one, the team is added as the last line too."""
    mark = _MARK if old.startswith(_MARK) else ""
    lines = old[len(mark):].split("\n")
    settings = [(_setting(line), number) for number, line in enumerate(lines, 1)]
    if not any(s and s[0] == "RING_BUNDLE_ID" and s[2] for s, _ in settings):
        return None, "has no RING_BUNDLE_ID line with a value, so it is left as it is."
    conditional = [number for s, number in settings if s and s[0] == "DEVELOPMENT_TEAM" and s[1]]
    if conditional:
        return None, (f"sets DEVELOPMENT_TEAM for some builds only (line {', '.join(map(str, conditional))}), "
                      "so it is left as it is. Change the team there by hand.")
    plain = [number for s, number in settings if s and s[0] == "DEVELOPMENT_TEAM"]
    for number in plain:
        code, slashes, comment = lines[number - 1].partition("//")
        indent = code[:len(code) - len(code.lstrip(" \t"))]
        lines[number - 1] = f"{indent}DEVELOPMENT_TEAM = {team}" + (f" //{comment}" if slashes else "")
    new = mark + "\n".join(lines)
    if not plain or (mark and plain == [1]):
        new += ("" if not new or new.endswith("\n") else "\n") + f"DEVELOPMENT_TEAM = {team}\n"
    return new, ""


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--team", help="the 10-character team id, if it cannot be found by itself")
    ap.add_argument("--out", type=Path, default=LOCAL, help=argparse.SUPPRESS)
    ap.add_argument("--xcode-prefs", type=Path, default=XCODE_PREFS, help=argparse.SUPPRESS)
    ap.add_argument("--no-keychain", action="store_true", help=argparse.SUPPRESS)
    a = ap.parse_args(argv)
    if a.team and not TEAM_RE.match(a.team):
        print("A team id is 10 capital letters and digits.")
        return 2
    if a.out.exists():
        if a.team:
            # Read and written as UTF-8 whatever text encoding the shell's language settings name: a byte
            # order mark is found only in a file read as UTF-8.
            try:
                old = a.out.read_text(encoding="utf-8")
            except UnicodeDecodeError:
                print(f"{a.out.name} is not UTF-8 text, so it is left as it is.")
                return 1
            updated, why_not = with_team(old, a.team)
            if updated is None:
                print(f"{a.out.name} {why_not}")
                return 1
            a.out.write_text(updated, encoding="utf-8")
            print(f"set the team in {a.out.name} to {a.team}; the bundle id is unchanged")
            return 0
        print(f"{a.out.name} already exists; it is left as it is (a new bundle id would be a new app).")
        return 0
    if a.team:
        team = {"id": a.team, "name": "", "free": False}
    else:
        teams = teams_from_xcode(a.xcode_prefs) or ([] if a.no_keychain else teams_from_certificates())
        team = choose_team(teams)
        if team is None:
            if not teams:
                print("No Apple team found. Sign in under Xcode > Settings > Apple Accounts, then run this again.")
            else:
                print("More than one Apple team was found. Run this again with --team and one of:")
                for t in teams:
                    print(f"  {t['id']}  {t['name']}{'  (Personal Team)' if t['free'] else ''}")
            return 1
    a.out.write_text(text(team["id"], new_bundle_id()))
    print(f"wrote {a.out.name} (team {team['id']})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
