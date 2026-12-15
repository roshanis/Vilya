"""Contract tests for PR 915: configurable ring HR interval and sensor toggles."""

from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
PREFS = REPO / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "RingLoggingPreferences.swift"
STORE = REPO / "ios" / "RingDiary" / "RingDiary" / "PhoneRingStore.swift"
MODEL = REPO / "ios" / "RingDiary" / "RingDiary" / "RingSyncModel.swift"
SETTINGS = REPO / "ios" / "RingDiary" / "RingDiary" / "RingSettingsSection.swift"


def test_ring_logging_preferences_and_ui_wiring():
    prefs = PREFS.read_text(encoding="utf-8")
    store = STORE.read_text(encoding="utf-8")
    model = "\n".join(p.read_text(encoding="utf-8") for p in sorted(MODEL.parent.glob("RingSyncModel*.swift")))
    settings = SETTINGS.read_text(encoding="utf-8")

    assert "hrIntervalChoices: [Int] = [5, 10, 15, 30]" in prefs
    assert "defaultHRInterval = 30" in prefs
    assert "\u2014" not in prefs

    assert "static func loggingProfile(for prefs: RingLoggingPreferences)" in store
    assert "static let loggingProfile: SettingsProfile = loggingProfile(for: .standard)" in store

    assert "func setLoggingPreferences(" in model
    assert "desiredLoggingProfile" in model

    assert 'DisclosureGroup("Sensor logging settings"' in settings
    assert 'Picker("Heart rate interval"' in settings
    assert 'Toggle("Blood oxygen (SpO2)"' in settings
    assert 'Toggle("Daytime stress"' in settings
    assert "\u2014" not in settings
