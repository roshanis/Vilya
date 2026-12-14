"""The app's version, the changelog's newest release heading and the README agree."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROJECT = (ROOT / "ios/RingDiary/RingDiary.xcodeproj/project.pbxproj").read_text()
CHANGELOG = (ROOT / "CHANGELOG.md").read_text()
README = (ROOT / "README.md").read_text()


def _app_versions():
    return set(re.findall(r"MARKETING_VERSION = ([^;]+);", PROJECT))


def _released():
    return re.findall(r"^## (\d+\.\d+\.\d+) - (\d{4}-\d{2}-\d{2})$", CHANGELOG, re.M)


def test_every_target_has_one_app_version_with_three_numbers():
    versions = _app_versions()
    assert len(versions) == 1, versions
    assert re.fullmatch(r"\d+\.\d+\.\d+", versions.pop())


def test_the_newest_release_heading_is_the_app_version():
    released = _released()
    assert released, "CHANGELOG.md has no release heading"
    assert released[0][0] == _app_versions().pop()


def test_release_headings_come_after_unreleased_newest_first():
    assert CHANGELOG.index("## Unreleased") < CHANGELOG.index(f"## {_released()[0][0]} - ")
    numbers = [tuple(int(n) for n in version.split(".")) for version, _ in _released()]
    assert numbers == sorted(numbers, reverse=True)
    assert len(set(numbers)) == len(numbers)


def test_the_readme_names_the_current_release_and_its_tag():
    version, day = _released()[0]
    assert f"Current release: **{version}** (tag `v{version}`, {day})" in README
