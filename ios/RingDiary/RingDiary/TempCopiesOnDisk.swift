import Foundation
import RingDiaryCore

/// Removes the app's own temporary copies of the ring database that a backup or a Mac import left behind
/// when the app was stopped midway (`TempCopies.leftovers` picks the names). Only folders directly in the
/// app's temporary folder, named with one of the prefixes and a random id, are removed; nothing else.
enum TempCopiesOnDisk {
    /// Both kinds: once per launch, before any backup or import can start.
    static let allPrefixes = [PhoneBackupFiles.snapshotFolderPrefix, MacBackupCopy.restoreFolderPrefix, "ring-import-gz-"]

    static func removeLeftovers(prefixes: [String]) {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        guard let names = try? fm.contentsOfDirectory(atPath: tmp.path) else { return }
        for name in TempCopies.leftovers(in: names, prefixes: prefixes) {
            try? fm.removeItem(at: tmp.appendingPathComponent(name, isDirectory: true))
        }
    }
}
