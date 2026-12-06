// RingStore: a consistent copy of the phone's database, made through SQLite itself (the snapshot of a
// phone backup). Source of truth for the method: backup_db.sh, which copies ring.db with SQLite's
// online backup (`.backup`), checks the copy, and only then keeps it.
//
// Rules:
// - The copy is made with `SQLiteConnection.backup(intoNewFileAt:)` on this database's own connection,
//   never as a plain file copy. It only reads this database: no row is added, changed or removed.
// - Refused while this connection is writing: inside `withNoDeletes` (a sync session or an import is
//   running on it) or inside an open transaction. So the copy is always one consistent moment.
// - The destination must not exist yet.
// - The copy is an ordinary database file (journal mode DELETE), also when this database is in WAL mode.
// - The copy must pass the same check a restore runs (`HistoryImport.checkSource`: PRAGMA
//   integrity_check, then the ring tables and columns), so a copy that is kept can be brought back.
// - On any failure after the destination file exists, that file is removed (this code made it).
import Foundation

/// A checked copy of the database: where it is, its size and its SHA-256 (lower-case hex).
public struct PhoneBackupCopy: Hashable, Sendable {
    public let path: String
    public let bytes: Int64
    public let sha256: String

    public init(path: String, bytes: Int64, sha256: String) {
        self.path = path
        self.bytes = bytes
        self.sha256 = sha256
    }
}

/// Why no copy was made. The database itself is unchanged in every case.
public enum PhoneBackupError: Error, Hashable, Sendable {
    /// A file already exists at the destination; it was left as it is.
    case destinationExists
    /// A sync session or an import is writing to this database (inside `withNoDeletes`).
    case storeBusy
    /// A transaction is open on this connection.
    case insideTransaction
    /// SQLite's backup failed (its message).
    case copyFailed(String)
    /// The copy failed its integrity check (the first message).
    case copyDamaged(String)
    /// The copy lacks ring tables or columns (those listed).
    case copyNotRingDatabase([String])
}

extension RingDatabase {
    /// Writes a checked copy of this database to the new file `path` (see the rules above).
    public func writeBackup(toPath path: String) throws -> PhoneBackupCopy {
        guard !deletesBlocked else { throw PhoneBackupError.storeBusy }
        guard !connection.inTransaction else { throw PhoneBackupError.insideTransaction }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: path) else { throw PhoneBackupError.destinationExists }
        if let mine = connection.filePath, Self.samePath(mine, path) { throw PhoneBackupError.destinationExists }

        do {
            try connection.backup(intoNewFileAt: path)
        } catch {
            // The file did not exist before this call, so whatever is there now was made by it.
            Self.removeMadeFile(path)
            throw PhoneBackupError.copyFailed(String(describing: error))
        }
        do {
            do {
                let copy = try SQLiteConnection.openReadOnly(path: path)
                _ = try HistoryImport.checkSource(copy)
            }
            let size = (try fm.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? -1
            guard size > 0 else { throw PhoneBackupError.copyFailed("the copy is empty") }
            return PhoneBackupCopy(path: path, bytes: size, sha256: try RingSHA256.hex(fileAtPath: path))
        } catch {
            Self.removeMadeFile(path)
            switch error {
            case let e as PhoneBackupError: throw e
            case HistoryImportError.damaged(let why): throw PhoneBackupError.copyDamaged(why)
            case HistoryImportError.notRingDatabase(let missing): throw PhoneBackupError.copyNotRingDatabase(missing)
            default: throw PhoneBackupError.copyFailed(String(describing: error))
            }
        }
    }

    /// Removes the copy this code made at `path`, and the journal, WAL or shared-memory file SQLite may
    /// have left next to it.
    private static func removeMadeFile(_ path: String) {
        let fm = FileManager.default
        for p in [path, path + "-journal", path + "-wal", path + "-shm"] where fm.fileExists(atPath: p) {
            try? fm.removeItem(atPath: p)
        }
    }
}
