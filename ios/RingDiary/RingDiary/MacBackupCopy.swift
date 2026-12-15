import Foundation
import RingDiaryCore
import RingKit

/// Copies a chosen backup file (for Ring tab > Your backups > Restore from a backup) into the app's
/// own temporary folder via a coordinated read. Never changes the chosen file. Runs off the main thread.
enum MacBackupCopy {
    /// A private copy, deleted with `remove()` once imported.
    struct Copied: Sendable {
        let path: String
        let folder: URL
        let name: String

        func remove() {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    struct Problem: Error, Sendable {
        let text: String
    }

    static let notCopied = "Roshi Ring couldn't copy that backup. Try again in a minute."
    static let restoreFolderPrefix = "phone-restore-"

    /// Copies a single backup file chosen by the person (locked, or a plain `.db.gz` / `.db`) into the
    /// app's own temporary folder via a coordinated read. Never changes the chosen file.
    static func copyPickedBackup(_ url: URL) -> Result<Copied, Problem> {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }

        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        switch SummaryModel.waitForDownload(url, seconds: 120) {
        case .missing:
            return .failure(Problem(text: PhoneBackupRestoreWording.copyFailed))
        case .stillDownloading:
            return .failure(Problem(text: PhoneBackupRestoreWording.stillDownloading))
        case .ready:
            break
        }

        TempCopiesOnDisk.removeLeftovers(prefixes: [restoreFolderPrefix])
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent(restoreFolderPrefix + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        } catch {
            return .failure(Problem(text: PhoneBackupRestoreWording.copyFailed))
        }
        let name = url.lastPathComponent
        let copy = work.appendingPathComponent(name)
        var copied = false
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { file in
            copied = (try? FileManager.default.copyItem(at: file, to: copy)) != nil
        }
        guard coordinationError == nil, copied, FileManager.default.fileExists(atPath: copy.path) else {
            try? FileManager.default.removeItem(at: work)
            return .failure(Problem(text: PhoneBackupRestoreWording.copyFailed))
        }
        return .success(Copied(path: copy.path, folder: work, name: name))
    }
}
