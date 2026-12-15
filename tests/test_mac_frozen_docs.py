"""Checks for the unified Apple-platform Swift core: iPhone is the single BLE collector, the legacy
Python stack / JSON goldens / PyMath / iPhone Mac-companion UI are gone, and macos/VilyaMac + vilya-cli
exist with zero Bluetooth and zero network code."""
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def test_single_swift_core_architecture_is_documented():
    agents = (ROOT / "AGENTS.md").read_text(encoding="utf-8")
    contributing = (ROOT / "CONTRIBUTING.md").read_text(encoding="utf-8")
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    assert "## Single Apple-platform Swift core" in agents
    assert "## Single Apple-platform Swift core" in contributing
    assert "## One Swift core, one Bluetooth collector" in readme
    assert "macos/VilyaMac" in readme and "vilya-cli" in readme


def test_legacy_python_stack_goldens_and_pymath_are_gone():
    for retired in (
        "reference",
        "vilya",
        "requirements-diagnostics.txt",
        "scripts/ring_sync.sh",
        "scripts/backup_db.sh",
        "ios/RingKit/Sources/RingScores/PyMath.swift",
        "ios/RingKit/Tests/Golden",
        "ios/RingKit/Tests/RingDecodeTests/Golden",
        "ios/RingKit/Tests/RingGuardTests/Golden",
        "ios/RingKit/Tests/RingKitTests/Golden",
        "ios/RingKit/Tests/RingScoresTests/Golden",
    ):
        assert not (ROOT / retired).exists(), f"retired path still exists: {retired}"
    assert list((ROOT / "tools").glob("make_*_golden.py")) == []


def test_dead_mac_companion_ui_is_gone_from_ios_app():
    app = ROOT / "ios" / "RingDiary" / "RingDiary"
    assert 'Text("Your Mac")' not in (app / "RingScreen.swift").read_text(encoding="utf-8")
    assert "Use my Mac's backups folder" not in (app / "SetupView.swift").read_text(encoding="utf-8")
    assert "sourceMenu" not in (app / "TodayView.swift").read_text(encoding="utf-8")
    assert "importFromMac" not in (app / "RingSyncModel.swift").read_text(encoding="utf-8")
    assert "MacImportRows" not in (app / "RingSettingsSection.swift").read_text(encoding="utf-8")


def test_macos_companion_and_swift_cli_exist_with_no_ble_or_network():
    assert (ROOT / "macos" / "VilyaMac" / "Package.swift").is_file()
    assert (ROOT / "ios" / "RingKit" / "Sources" / "VilyaCLI" / "main.swift").is_file()
    assert (ROOT / "ios" / "RingKit" / "Sources" / "VilyaCLICore" / "VilyaCLIApp.swift").is_file()
    for folder in (
        ROOT / "macos" / "VilyaMac" / "Sources",
        ROOT / "ios" / "RingKit" / "Sources" / "VilyaCLICore",
        ROOT / "ios" / "RingKit" / "Sources" / "VilyaCLI",
    ):
        for swift_file in sorted(folder.rglob("*.swift")):
            txt = swift_file.read_text(encoding="utf-8")
            for forbidden in ("URLSession", "import CoreBluetooth", "import Network", "import RingSync"):
                assert forbidden not in txt, f"{swift_file.relative_to(ROOT)} contains {forbidden}"
