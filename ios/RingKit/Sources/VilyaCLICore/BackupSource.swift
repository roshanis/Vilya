// VilyaCLICore: read-only resolver for local ring.db files and iPhone backup folders
// (plain .db, streaming gzipped .db.gz, and optional AES-GCM locked phone backups).
// Never modifies the source database or backup folder.
import Foundation
import RingKit
import RingStore
import RingTime

public enum BackupSourceError: Error, LocalizedError, Equatable {
    case notFound(String)
    case noBackupsInFolder(String)
    case lockedBackupNeedsKey(String)
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let path):
            return "Database or backup not found: \(path)"
        case .noBackupsInFolder(let folder):
            return "No ring database or backup found in \(folder)"
        case .lockedBackupNeedsKey(let name):
            return "\(name) is an encrypted iPhone backup. Unlock it with your Apple ID iCloud Keychain in the Vilya Mac app, or supply an unencrypted .db / .db.gz copy."
        case .unreadable(let detail):
            return "Could not open backup: \(detail)"
        }
    }
}

/// A read-only handle to an opened `RingHistory` snapshot, removing any temporary decompressed copy
/// automatically when closed or deallocated.
public final class OpenedRingSnapshot {
    public let history: RingHistory
    public let sourceURL: URL
    public let latestDay: RingDay?
    private let cleanupDir: URL?

    init(history: RingHistory, sourceURL: URL, latestDay: RingDay?, cleanupDir: URL?) {
        self.history = history
        self.sourceURL = sourceURL
        self.latestDay = latestDay
        self.cleanupDir = cleanupDir
    }

    deinit {
        if let cleanupDir {
            try? FileManager.default.removeItem(at: cleanupDir)
        }
    }
}

public enum BackupSource {
    /// Picks the newest ring backup or `ring.db` inside `folder` without touching the folder.
    /// Prefers iPhone backups (`ring-phone-YYYY-MM-DD.db.gz` / `.db`), then legacy `ring-YYYY-MM-DD`,
    /// then `ring.db`.
    public static func newestFile(in folder: URL) throws -> URL {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: folder.path) else {
            throw BackupSourceError.notFound(folder.path)
        }

        // 1. iPhone backups: ring-phone-YYYY-MM-DD.db.gz / .db (newest date, preferring .db.gz)
        if let best = PhoneBackupName.newest(in: entries) {
            return folder.appendingPathComponent(best.fileName)
        }

        // 2. Legacy dated backups: ring-YYYY-MM-DD.db.gz / .db
        if let macBest = MacBackupName.newest(in: entries) {
            return folder.appendingPathComponent(macBest.fileName)
        }

        // 3. Direct ring.db
        if entries.contains("ring.db") {
            return folder.appendingPathComponent("ring.db")
        }

        throw BackupSourceError.noBackupsInFolder(folder.path)
    }

    /// Opens a `.db`, `.db.gz`, or locked phone backup file (or the newest backup in a directory)
    /// as a read-only `OpenedRingSnapshot`. Never mutates the source file.
    public static func openReadOnly(at path: String,
                                    keys: [Data] = [],
                                    sealer: BackupSealer? = nil) throws -> OpenedRingSnapshot {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else {
            throw BackupSourceError.notFound(path)
        }
        let targetURL = isDir.boolValue ? try newestFile(in: URL(fileURLWithPath: path)) : URL(fileURLWithPath: path)
        return try openFileReadOnly(targetURL, keys: keys, sealer: sealer)
    }

    /// Opens a single backup or database file read-only, unlocking / decompressing into a private
    /// temporary directory when necessary.
    public static func openFileReadOnly(_ fileURL: URL,
                                        keys: [Data] = [],
                                        sealer: BackupSealer? = nil) throws -> OpenedRingSnapshot {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            throw BackupSourceError.notFound(fileURL.path)
        }

        // Peek header to detect locked backup (RRBK) or gzip (1F 8B)
        guard let fh = try? FileHandle(forReadingFrom: fileURL) else {
            throw BackupSourceError.unreadable("cannot open \(fileURL.lastPathComponent)")
        }
        let header = (try? fh.read(upToCount: 4)) ?? Data()
        try? fh.close()

        var cleanupDir: URL?
        var sqlitePath = fileURL.path

        if BackupLock.isLocked(header) {
            guard !keys.isEmpty, let sealer else {
                throw BackupSourceError.lockedBackupNeedsKey(fileURL.lastPathComponent)
            }
            let lockedBytes = try Data(contentsOf: fileURL)
            guard let key = BackupLock.key(for: lockedBytes, among: keys) else {
                throw BackupSourceError.lockedBackupNeedsKey(fileURL.lastPathComponent)
            }
            let plain = try BackupLock.unlock(lockedBytes, key: key, sealer: sealer)
            let work = fm.temporaryDirectory.appendingPathComponent("vilya-ro-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            cleanupDir = work
            let rawFile = work.appendingPathComponent("unlocked.bin")
            try plain.write(to: rawFile)
            if BackupGzip.isGzipFile(atPath: rawFile.path) {
                let dbFile = work.appendingPathComponent("ring.db")
                try BackupGzip.decompress(from: rawFile.path, to: dbFile.path)
                try? fm.removeItem(at: rawFile)
                sqlitePath = dbFile.path
            } else {
                sqlitePath = rawFile.path
            }
        } else if BackupGzip.isGzipFile(atPath: fileURL.path) {
            let work = fm.temporaryDirectory.appendingPathComponent("vilya-ro-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            cleanupDir = work
            let dbFile = work.appendingPathComponent("ring.db")
            try BackupGzip.decompress(from: fileURL.path, to: dbFile.path)
            sqlitePath = dbFile.path
        }

        do {
            let db = try RingDatabase.openConcurrentReader(path: sqlitePath)
            let history = RingHistory(database: db)
            let latest = latestRecordedDay(in: db)
            return OpenedRingSnapshot(history: history, sourceURL: fileURL, latestDay: latest, cleanupDir: cleanupDir)
        } catch {
            if let cleanupDir { try? fm.removeItem(at: cleanupDir) }
            throw BackupSourceError.unreadable(String(describing: error))
        }
    }

    /// Finds the newest calendar day present in `samples` or `sleep_sessions`, or nil if empty.
    public static func latestRecordedDay(in db: RingDatabase) -> RingDay? {
        var best: RingDay?
        let queries: [SQL] = [
            "SELECT MAX(substr(ts, 1, 10)) FROM samples",
            "SELECT MAX(wake_day) FROM sleep_sessions",
        ]
        for sql in queries {
            if let rows = try? db.connection.query(sql),
               let first = rows.first?.first,
               case .text(let iso) = first,
               let day = RingDay(iso: iso) {
                if best == nil || day > best! { best = day }
            }
        }
        return best
    }
}
