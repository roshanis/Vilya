// RingStore: encrypted companion bundle for user-typed JSON files stored beside ring.db
// (day-tags.json, morning-checkins.json, experiments.json). Sealed with the same AES-256-GCM
// BackupLock envelope as the database copy so backups protect everything the person typed as well as
// every ring reading, while leaving ring-phone-YYYY-MM-DD.db.gz completely backward-compatible.
import Foundation

public enum PhoneBackupCompanionError: Error, Equatable, Sendable {
    case invalidBundle
    case oversizedBundle
    case disallowedFileName(String)
}

/// Seals and safely restores the user-typed companion files (`day-tags.json`, `morning-checkins.json`,
/// `experiments.json`) alongside encrypted SQLite backups.
public enum PhoneBackupCompanion {
    public static let kind = "roshi-ring-user-files"
    public static let schema = 1
    /// Allow-listed user-typed files beside `ring.db`. Only these exact names are ever sealed or restored.
    public static let defaultFileNames = [
        "day-tags.json",
        "morning-checkins.json",
        "experiments.json",
    ]
    /// Hard cap on total uncompressed companion payload (10 MiB) to bound memory on open/restore.
    public static let maxPlainBytes = 10 * 1024 * 1024

    public struct RestoreReport: Equatable, Sendable {
        public let restored: [String]
        public let skippedExisting: [String]

        public init(restored: [String], skippedExisting: [String]) {
            self.restored = restored
            self.skippedExisting = skippedExisting
        }
    }

    private struct Envelope: Codable {
        let kind: String
        let schema: Int
        let files: [String: String]
    }

    /// Encodes and seals `files` (`[fileName: rawJSONBytes]`) using `key` and `sealer`.
    /// Rejects any file name outside `defaultFileNames` or total size exceeding `maxPlainBytes`.
    public static func seal(files: [String: Data], key: Data, sealer: BackupSealer) throws -> Data {
        let plain = try encodePlain(files: files)
        return try BackupLock.lock(plain, key: key, sealer: sealer)
    }

    /// Encodes and seals `files` using a passphrase (`BackupKeyKind.password`).
    public static func sealWithPassword(
        files: [String: Data],
        password: String,
        salt: Data,
        rounds: UInt32 = BackupRecoveryKey.defaultRounds,
        sealer: BackupSealer
    ) throws -> Data {
        let plain = try encodePlain(files: files)
        return try BackupLock.lockWithPassword(plain, password: password, salt: salt, rounds: rounds, sealer: sealer)
    }

    /// Reads whichever `fileNames` exist inside `directory` and seals them into one locked bundle.
    /// Returns nil when none of the files exist yet.
    public static func sealDirectory(
        _ directory: URL,
        fileNames: [String] = defaultFileNames,
        key: Data,
        sealer: BackupSealer
    ) throws -> Data? {
        let files = try collect(from: directory, fileNames: fileNames)
        guard !files.isEmpty else { return nil }
        return try seal(files: files, key: key, sealer: sealer)
    }

    /// Opens a sealed companion bundle with whichever key in `keys` matches its header.
    public static func open(_ sealed: Data, keys: [Data], sealer: BackupSealer) throws -> [String: Data] {
        guard let key = BackupLock.key(for: sealed, among: keys) else {
            _ = try BackupLockHeader.read(sealed)
            throw BackupLockError.wrongKey
        }
        let plain = try BackupLock.unlock(sealed, key: key, sealer: sealer)
        return try decodePlain(plain)
    }

    /// Opens a password-sealed companion bundle.
    public static func openWithPassword(_ sealed: Data, password: String, sealer: BackupSealer) throws -> [String: Data] {
        let plain = try BackupLock.unlockWithPassword(sealed, password: password, sealer: sealer)
        return try decodePlain(plain)
    }

    /// Add-only restore: opens `sealed` and writes any missing allow-listed user file into `directory`.
    /// Existing files on disk are never overwritten (reported in `skippedExisting`).
    @discardableResult
    public static func restore(
        _ sealed: Data,
        into directory: URL,
        keys: [Data],
        sealer: BackupSealer
    ) throws -> RestoreReport {
        let files = try open(sealed, keys: keys, sealer: sealer)
        return try writeAddOnly(files, into: directory)
    }

    /// Add-only restore for a password-sealed companion bundle.
    @discardableResult
    public static func restoreWithPassword(
        _ sealed: Data,
        into directory: URL,
        password: String,
        sealer: BackupSealer
    ) throws -> RestoreReport {
        let files = try openWithPassword(sealed, password: password, sealer: sealer)
        return try writeAddOnly(files, into: directory)
    }

    private static func collect(from directory: URL, fileNames: [String]) throws -> [String: Data] {
        let fm = FileManager.default
        var files: [String: Data] = [:]
        var total = 0
        for name in fileNames {
            guard defaultFileNames.contains(name) else {
                throw PhoneBackupCompanionError.disallowedFileName(name)
            }
            let url = directory.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path) else { continue }
            let data = try Data(contentsOf: url)
            total += data.count
            guard total <= maxPlainBytes else { throw PhoneBackupCompanionError.oversizedBundle }
            files[name] = data
        }
        return files
    }

    private static func encodePlain(files: [String: Data]) throws -> Data {
        var encoded: [String: String] = [:]
        var total = 0
        for (name, data) in files {
            guard defaultFileNames.contains(name) else {
                throw PhoneBackupCompanionError.disallowedFileName(name)
            }
            total += data.count
            guard total <= maxPlainBytes else { throw PhoneBackupCompanionError.oversizedBundle }
            encoded[name] = data.base64EncodedString()
        }
        let env = Envelope(kind: kind, schema: schema, files: encoded)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(env)
    }

    private static func decodePlain(_ plain: Data) throws -> [String: Data] {
        guard plain.count <= maxPlainBytes * 2 else { throw PhoneBackupCompanionError.oversizedBundle }
        guard let env = try? JSONDecoder().decode(Envelope.self, from: plain),
              env.kind == kind, env.schema == schema else {
            throw PhoneBackupCompanionError.invalidBundle
        }
        var out: [String: Data] = [:]
        var total = 0
        for (name, b64) in env.files {
            guard defaultFileNames.contains(name) else {
                throw PhoneBackupCompanionError.disallowedFileName(name)
            }
            guard let data = Data(base64Encoded: b64) else {
                throw PhoneBackupCompanionError.invalidBundle
            }
            total += data.count
            guard total <= maxPlainBytes else { throw PhoneBackupCompanionError.oversizedBundle }
            out[name] = data
        }
        return out
    }

    private static func writeAddOnly(_ files: [String: Data], into directory: URL) throws -> RestoreReport {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var restored: [String] = []
        var skipped: [String] = []
        for name in files.keys.sorted() {
            guard let data = files[name] else { continue }
            let target = directory.appendingPathComponent(name)
            if fm.fileExists(atPath: target.path) {
                skipped.append(name)
                continue
            }
            try data.write(to: target, options: .atomic)
            restored.append(name)
        }
        return RestoreReport(restored: restored, skippedExisting: skipped)
    }
}
