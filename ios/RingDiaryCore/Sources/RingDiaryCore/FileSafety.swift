import Foundation

/// The app's own temporary copies of the whole ring database: a phone backup's snapshot
/// (`tmp/phone-backup-<random>/`) and a copy of the Mac's backup for the history import
/// (`tmp/mac-import-<random>/`). Each is removed when its work ends; one left behind by an app that was
/// stopped midway is removed by the app later, with the names this picks.
public enum TempCopies {
    /// The names in the app's temporary folder to remove: those that start with one of `prefixes` followed
    /// by a whole random id (a UUID, as the app makes them), and nothing else. An empty prefix matches nothing.
    public static func leftovers(in names: [String], prefixes: [String]) -> [String] {
        names.filter { name in
            prefixes.contains { prefix in
                !prefix.isEmpty && name.hasPrefix(prefix) && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
            }
        }
    }
}

/// Reading a small file whole, with a limit on its size, so a file much bigger than expected (today.json
/// from the Mac, the marker in the backups folder, the cached summary) is never read into memory whole.
public enum CappedRead {
    /// One megabyte: far above any file the app reads this way (a few kilobytes).
    public static let limit = 1 << 20

    public enum Outcome: Equatable, Sendable {
        /// The file's bytes, at most `limit` of them.
        case data(Data)
        /// The file has more than `limit` bytes; nothing of it is returned.
        case tooBig
        /// The file could not be opened or read.
        case unreadable
    }

    /// Reads the file at `url`, or says it is too big or unreadable. Reads at most `limit` + 1 bytes.
    public static func read(_ url: URL, limit: Int = CappedRead.limit) -> Outcome {
        guard limit >= 0, let handle = try? FileHandle(forReadingFrom: url) else { return .unreadable }
        defer { try? handle.close() }
        var data = Data()
        while data.count <= limit {
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: limit + 1 - data.count)
            } catch {
                return .unreadable
            }
            guard let chunk, !chunk.isEmpty else { break }
            data.append(chunk)
        }
        return data.count > limit ? .tooBig : .data(data)
    }

    /// Keep the migration source until the replacement is readable through the normal path.
    public static func writeVerified(_ bytes: Data, to url: URL, options: Data.WritingOptions = []) -> Bool {
        guard bytes.count <= limit else { return false }
        do {
            try bytes.write(to: url, options: options.union(.atomic))
            return data(url) == bytes
        } catch {
            return false
        }
    }

    /// The bytes, or nil when the file is too big or unreadable.
    public static func data(_ url: URL, limit: Int = CappedRead.limit) -> Data? {
        if case .data(let data) = read(url, limit: limit) { return data }
        return nil
    }
}

/// Moving the cached today.json out of the app's settings into its file, once (`SummaryCache.moveOut`). The old
/// copy goes only when a good copy is safely in the file: a file that is there but empty or unreadable never
/// counts, so the last good summary is not lost (Codex review of vilya PR 61).
public enum CacheMove: Equatable, Sendable {
    /// Nothing to move.
    case nothing
    /// The file already holds a good copy: remove the old one.
    case removeOld
    /// Write the old copy into the file; remove the old one only if that write succeeds.
    case writeOldThenRemove
    /// Neither copy is good: remove the old one (nothing worth keeping).
    case dropOld

    /// `old` is the copy in the settings, `current` the file's bytes (nil when none or unreadable), and
    /// `isGood` whether bytes decode as a summary.
    public static func decide(old: Data?, current: Data?, isGood: (Data) -> Bool) -> CacheMove {
        guard let old else { return .nothing }
        if let current, isGood(current) { return .removeOld }
        return isGood(old) ? .writeOldThenRemove : .dropOld
    }
}

/// A separate directory per share. A cancelled writer can only clean up its own files.
public struct TemporaryExport: Sendable {
    public let directory: URL

    public init(root: URL) {
        directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    public func write<T>(_ writeFiles: (URL) throws -> T) rethrows -> T {
        do {
            return try writeFiles(directory)
        } catch {
            remove()
            throw error
        }
    }

    public func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Only before new shares start, inside the dedicated export root.
    public static func cleanInterrupted(in root: URL) {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for file in files where UUID(uuidString: file.lastPathComponent) != nil {
            try? manager.removeItem(at: file)
        }
    }
}
