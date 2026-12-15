"""The home screen widget's snapshot file (ios/RingDiaryCore/Sources/RingDiaryCore/Widget.swift): the
synthetic fixture holds exactly the snapshot's keys, written compact with sorted keys, and nothing that names
a ring, a battery, a note, steps or a vital; the keys are the ones Widget.swift writes; Widget.swift needs
Foundation only; and the widget's texts have no em-dash, no word that names a physician (PHYSICIAN) and no
time with AM or PM.

Some patterns hold one letter in brackets, so this file does not hold the words it keeps out."""
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "ios" / "RingDiaryCore"
WIDGET = CORE / "Sources" / "RingDiaryCore" / "Widget.swift"
FACE_RULES = CORE / "Sources" / "RingDiaryCore" / "WidgetFaceRules.swift"
TESTS = CORE / "Tests" / "RingDiaryCoreTests" / "WidgetTests.swift"
FIXTURE = CORE / "Tests" / "RingDiaryCoreTests" / "Fixtures" / "widget-demo.json"

TOP_KEYS = {"app_expires", "days", "kind", "last_full_sync", "last_sync", "night_end", "readings_hidden",
            "ring_chosen", "schema", "wake_minute", "written_at"}
DAY_KEYS = {"date", "readiness", "sleep", "calibrating", "calibration_nights", "night"}
DATE_KEYS = {"app_expires", "last_full_sync", "last_sync", "night_end", "written_at"}
PHYSICIAN = re.compile(r"(?i)\bdocto[r]")


def _fixture():
    return json.loads(FIXTURE.read_text())


def test_the_fixture_holds_exactly_the_snapshot_keys():
    data = _fixture()
    assert set(data) == TOP_KEYS - {"readings_hidden"}  # written only while Privacy mode is on (P2)
    assert data["schema"] == 1 and data["kind"] == "ring-diary-widget"
    assert 1 <= len(data["days"]) <= 2
    for day in data["days"]:
        assert set(day) <= DAY_KEYS and set(day) >= DAY_KEYS - {"calibration_nights"}, day
        assert re.fullmatch(r"\d{4}-\d{2}-\d{2}", day["date"])
    # Today's row carries every day key; yesterday's has no calibration nights.
    assert set(data["days"][-1]) == DAY_KEYS
    assert "calibration_nights" not in data["days"][0]
    assert [d["date"] for d in data["days"]] == sorted(d["date"] for d in data["days"])
    for key in DATE_KEYS:
        assert re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z", data[key]), key
    assert 300 <= data["wake_minute"] <= 600


def test_the_fixture_is_written_compact_with_sorted_keys():
    text = FIXTURE.read_text()
    assert text == json.dumps(json.loads(text), sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    assert len(text.encode()) <= 600


def test_no_key_names_a_ring_battery_note_steps_or_vital():
    data = _fixture()
    keys = set(data) | {k for day in data["days"] for k in day}
    banned = ("battery", "note", "step", "insight", "name", "address", "serial", "uuid", "hrv", "heart", "spo2",
              "oxygen", "temperature", "stress", "vital", "activity")
    for key in keys:
        assert not any(word in key for word in banned), key
    # "ring" only in whether a ring is chosen, never a ring's name or identifier.
    assert {k for k in keys if "ring" in k} == {"ring_chosen"}
    text = FIXTURE.read_text()
    assert not re.search(r"R0[9]_[0-9A-Fa-f]{4}", text)
    assert not re.search(r"\b[0-9A-Fa-f]{2}([:-])(?:[0-9A-Fa-f]{2}\1){4}[0-9A-Fa-f]{2}\b", text)
    assert not re.search(r"/User[s]/", text) and "@" not in text


def _coding_key_cases(code):
    """Each case of the CodingKeys enums as (name, raw value or None)."""
    blocks = re.findall(r"enum CodingKeys: String, CodingKey \{(.*?)\n\s*\}", code, re.S)
    assert len(blocks) == 2
    cases = []
    for block in blocks:
        for line in block.splitlines():
            line = line.split("//", 1)[0].strip()
            if not line:
                continue
            assert line.startswith("case "), line
            for item in line[len("case "):].split(","):
                m = re.fullmatch(r'\s*(\w+)\s*(?:=\s*"([^"]*)")?\s*', item)
                assert m, item
                cases.append((m.group(1), m.group(2)))
    return cases


def test_the_keys_are_the_ones_widget_swift_writes():
    code = WIDGET.read_text()
    cases = _coding_key_cases(code)
    # The names the file holds are exactly the snapshot's keys.
    assert sorted(raw if raw is not None else name for name, raw in cases) == sorted(TOP_KEYS | DAY_KEYS)
    for key in TOP_KEYS | DAY_KEYS:
        if "_" in key:
            assert f'= "{key}"' in code, key
        else:
            # Written as a bare case, so the name in the file is the case's own name.
            assert (key, None) in cases, key
    assert 'kindName = "ring-diary-widget"' in code
    assert "supportedSchema = 1" in code


def test_widget_swift_needs_foundation_only():
    for path in (WIDGET, FACE_RULES):
        imports = re.findall(r"^\s*import\s+(\w+)", path.read_text(), re.M)
        assert imports == ["Foundation"], path.name
    # The package the widget links has no dependency, so no ring code, SQLite or Bluetooth comes with it.
    package = (CORE / "Package.swift").read_text()
    assert ".package(" not in package
    for path in sorted((CORE / "Sources").rglob("*.swift")):
        code = "\n".join(line.split("//", 1)[0] for line in path.read_text().splitlines())
        for word in ("import RingKit", "import RingSync", "SQLite", "CoreBluetooth", "UserDefaults(suiteName"):
            assert word not in code, f"{path.name}: {word}"


def test_the_widget_texts_follow_the_wording_rules():
    literal = re.compile(r'"(?:[^"\\\n]|\\.)*"')
    count = 0
    for path in (WIDGET, FACE_RULES, TESTS, FIXTURE, Path(__file__)):
        assert "\u2014" not in path.read_text(), f"{path.name}: an em-dash"
    assert not PHYSICIAN.search(FIXTURE.read_text())
    for lit in literal.findall(WIDGET.read_text() + FACE_RULES.read_text()):
        count += 1
        assert not PHYSICIAN.search(lit), lit
        assert not re.search(r"(?i)\b\d{1,2}:\d{2}\s*(AM|PM)\b", lit), lit
    assert count > 20


def test_the_docs_name_the_file_and_its_keys():
    # docs/IPHONE.md lists exactly the fixture's keys, so the doc and the file cannot drift apart.
    iphone = (ROOT / "docs" / "IPHONE.md").read_text()
    section = iphone[iphone.index("## The home screen widget"):]
    section = section[:section.index("\n## ")]
    line = next(ln for ln in section.splitlines() if "these keys:" in ln)
    listed = line[line.index("these keys:"):line.index(". The rules are")]
    days = re.search(r"`days` \(([^)]*)\)", listed).group(1)
    assert set(re.findall(r"`(\w+)`", days)) == DAY_KEYS
    assert set(re.findall(r"`(\w+)`", listed.replace(days, ""))) == TOP_KEYS
    assert '`"schema": 1` and `"kind": "ring-diary-widget"`' in line
    # docs/PRIVACY.md names the file and where it is.
    privacy = (ROOT / "docs" / "PRIVACY.md").read_text()
    assert "`widget.json`, kept as one entry in the phone's keychain that only Roshi Ring and its widget can read" in privacy
    assert "The widget reads only `widget.json`." in privacy
    # The app writes the entry whether or not a widget was added, and the table row names every key's meaning.
    row = next(ln for ln in privacy.splitlines() if ln.startswith("| For the home screen widget"))
    assert row.startswith("| For the home screen widget (kept whether or not you add the widget): ")
    for words in ("Readiness and Sleep scores", "whether last night is in and when the ring recorded its end",
                  "whether Readiness is still calibrating (and on how many nights)",
                  "when the phone last synced and last read the ring in full", "whether a ring is chosen",
                  "your wake-up time", "the date the app stops opening", "when the entry was written"):
        assert words in row, words
