"""Tests for PR 909: iOS Ring tab > Your backups > Restore from a backup UI invariants."""

from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
APP = REPO / "ios" / "RingDiary" / "RingDiary"


def test_phone_backup_restore_uses_coordinated_read_and_no_deletes():
    mac_copy = (APP / "MacBackupCopy.swift").read_text(encoding="utf-8")
    store = (APP / "PhoneRingStore.swift").read_text(encoding="utf-8")
    model = (APP / "RingSyncModel.swift").read_text(encoding="utf-8")
    section = (APP / "BackupSection.swift").read_text(encoding="utf-8")
    screen = (APP / "RingScreen.swift").read_text(encoding="utf-8")

    # Coordinated read-only copy of picked file (never modifies user's backup).
    assert "static func copyPickedBackup(_ url: URL)" in mac_copy
    assert "url.startAccessingSecurityScopedResource()" in mac_copy
    assert "options: [.withoutChanges]" in mac_copy

    # Store delegates to RingHistory.importPhoneBackup (which enforces withNoDeletes).
    assert "func importPhoneBackup(atPath path: String, now: Date)" in store
    assert "history.importPhoneBackup(atPath: path, now: minute)" in store

    # Model imports off-thread, always cleans up temp copy, and refreshes summary.
    assert "func restorePhoneBackup(from url: URL)" in model
    assert "store.importPhoneBackup(atPath: copy.path" in model
    assert "copy.remove()" in model

    # UI exposes Restore in both on/off states and wires fileImporter cleanly.
    assert section.count("restoreButton") >= 3  # both branches + definition
    assert "PhoneBackupRestoreWording.buttonTitle" in section
    assert "pickingRestoreFile" in screen
    assert "ring.restorePhoneBackup(from: url)" in screen
