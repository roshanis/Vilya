// RingStore: a locked (encrypted) phone backup (#128, #99). The copy of the database is sealed on the
// phone with AES-256-GCM before it is written anywhere, so a folder in iCloud Drive (or any other place)
// only ever holds a file that cannot be read without the owner's key.
//
// The file: a 34-byte header, then the sealed copy.
//   0  "RRBK"            magic
//   4  1                 version
//   5  key kind          1 = a random key kept by the app (`BackupKeyKind.appKey`), 2 = a password
//   6  key id (8)        the first 8 bytes of SHA-256("roshi-ring backup key v1" + key): which key opens it,
//                        so a wrong key is told apart from a damaged file; it says nothing about the key
//   14 salt (16)         for a password; zeros for an app key
//   30 rounds (4, BE)    the password's key-stretching rounds; 0 for an app key
//   34 nonce (12) + ciphertext + tag (16)    AES-GCM, with the whole header as additional data
// RingKit is Foundation-only and builds on Linux, where CryptoKit does not exist: the sealing itself is
// behind `BackupSealer`. `AESGCMBackupSealer` (CryptoKit) exists on Apple platforms only; the header,
// key ids and errors are tested everywhere with a test sealer, and the real one on the Mac.
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

public enum BackupKeyKind: UInt8, Sendable {
    case appKey = 1
    case password = 2
}

public enum BackupLockError: Error, Equatable, Sendable {
    /// The file is not a locked backup (no "RRBK" header): for example a plain copy from before.
    case notLocked
    /// A locked backup of a newer version than this app reads.
    case newerVersion
    /// The key given is not the one that locked it.
    case wrongKey
    /// The key is right but the file does not open: it was cut off or changed.
    case damaged
    /// A key that is not 32 bytes.
    case badKey
}

/// Seals and opens bytes with a 32-byte key. `aad` is authenticated but not encrypted.
public protocol BackupSealer {
    func seal(_ plain: Data, key: Data, aad: Data) throws -> Data
    /// Throws when the tag does not match (wrong key, or the bytes were changed).
    func open(_ sealed: Data, key: Data, aad: Data) throws -> Data
}

public struct BackupLockHeader: Equatable, Sendable {
    public static let magic = Data("RRBK".utf8)
    public static let version: UInt8 = 1
    public static let size = 34

    public var kind: BackupKeyKind
    public var keyID: Data
    public var salt: Data
    public var rounds: UInt32

    public init(kind: BackupKeyKind, keyID: Data, salt: Data = Data(count: 16), rounds: UInt32 = 0) {
        self.kind = kind
        self.keyID = keyID
        self.salt = salt
        self.rounds = rounds
    }

    public var bytes: Data {
        var d = Self.magic
        d.append(Self.version)
        d.append(kind.rawValue)
        d.append(keyID.prefix(8))
        d.append(salt.prefix(16))
        d.append(contentsOf: [UInt8(rounds >> 24 & 0xFF), UInt8(rounds >> 16 & 0xFF),
                              UInt8(rounds >> 8 & 0xFF), UInt8(rounds & 0xFF)])
        return d
    }

    /// The header at the start of `file`.
    public static func read(_ file: Data) throws -> BackupLockHeader {
        let b = [UInt8](file.prefix(size))
        guard b.count == size, Data(b[0..<4]) == magic else { throw BackupLockError.notLocked }
        guard b[4] == version else { throw BackupLockError.newerVersion }
        guard let kind = BackupKeyKind(rawValue: b[5]) else { throw BackupLockError.newerVersion }
        let rounds = UInt32(b[30]) << 24 | UInt32(b[31]) << 16 | UInt32(b[32]) << 8 | UInt32(b[33])
        return BackupLockHeader(kind: kind, keyID: Data(b[6..<14]), salt: Data(b[14..<30]), rounds: rounds)
    }
}

public enum BackupLock {
    /// Which key opens a file: 8 bytes of a SHA-256 of the key with a fixed label.
    public static func keyID(_ key: Data) -> Data {
        var sha = RingSHA256()
        sha.update(Array("roshi-ring backup key v1".utf8))
        sha.update(Array(key))
        return Data(sha.finalize().prefix(8))
    }

    /// Whether `file` starts like a locked backup (it may still be damaged).
    public static func isLocked(_ file: Data) -> Bool {
        file.prefix(4) == BackupLockHeader.magic
    }

    /// `plain` (a checked copy of the database) sealed with `key`.
    public static func lock(_ plain: Data, key: Data, kind: BackupKeyKind = .appKey, salt: Data = Data(count: 16),
                            rounds: UInt32 = 0, sealer: BackupSealer) throws -> Data {
        guard key.count == 32 else { throw BackupLockError.badKey }
        let header = BackupLockHeader(kind: kind, keyID: keyID(key), salt: salt, rounds: rounds).bytes
        return header + (try sealer.seal(plain, key: key, aad: header))
    }

    /// The copy inside `file`, opened with `key`.
    public static func unlock(_ file: Data, key: Data, sealer: BackupSealer) throws -> Data {
        guard key.count == 32 else { throw BackupLockError.badKey }
        let header = try BackupLockHeader.read(file)
        guard header.keyID == keyID(key) else { throw BackupLockError.wrongKey }
        do {
            return try sealer.open(Data(file.dropFirst(BackupLockHeader.size)), key: key,
                                   aad: Data(file.prefix(BackupLockHeader.size)))
        } catch {
            throw BackupLockError.damaged
        }
    }
}

#if canImport(CryptoKit)
/// AES-256-GCM through CryptoKit, with a fresh random 12-byte nonce for every seal.
public struct AESGCMBackupSealer: BackupSealer {
    public init() {}

    public func seal(_ plain: Data, key: Data, aad: Data) throws -> Data {
        guard let box = try AES.GCM.seal(plain, using: SymmetricKey(data: key), authenticating: aad).combined else {
            throw BackupLockError.damaged
        }
        return box
    }

    public func open(_ sealed: Data, key: Data, aad: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: SymmetricKey(data: key), authenticating: aad)
    }

    /// A new random 32-byte key.
    public static func newKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
}
#endif

extension BackupLock {
    /// The checked copy `copy` locked with `key`, written as the new file `copy.path + ".locked"` beside
    /// it (the same temporary folder, which the app removes afterwards). The plain copy is left where it
    /// is for the caller to remove; only the locked one is ever put into the backups folder.
    public static func lockCopy(_ copy: PhoneBackupCopy, key: Data, sealer: BackupSealer) throws -> PhoneBackupCopy {
        let plain = try Data(contentsOf: URL(fileURLWithPath: copy.path))
        guard Int64(plain.count) == copy.bytes, RingSHA256.hex(plain) == copy.sha256 else {
            throw BackupLockError.damaged
        }
        let locked = try lock(plain, key: key, sealer: sealer)
        let path = copy.path + ".locked"
        guard FileManager.default.createFile(atPath: path, contents: locked) else { throw BackupLockError.damaged }
        // contentSHA256 stays the database snapshot's, so an unchanged database is still seen as unchanged
        // (PhoneBackupSave) although every locked file differs (a new random nonce each time).
        return PhoneBackupCopy(path: path, bytes: Int64(locked.count), sha256: RingSHA256.hex(locked),
                               contentSHA256: copy.contentSHA256)
    }

    /// The key among `keys` that opens `file` (the one whose key id is in its header), or nil.
    public static func key(for file: Data, among keys: [Data]) -> Data? {
        guard let header = try? BackupLockHeader.read(file) else { return nil }
        return keys.first { $0.count == 32 && keyID($0) == header.keyID }
    }

    /// Seals `plain` with a key derived from `password` via PBKDF2-HMAC-SHA256 (`BackupKeyKind.password`).
    /// `salt` must be 16 random bytes and `rounds` must be at least 1 (`BackupRecoveryKey.defaultRounds`
    /// in production).
    public static func lockWithPassword(
        _ plain: Data,
        password: String,
        salt: Data,
        rounds: UInt32 = BackupRecoveryKey.defaultRounds,
        sealer: BackupSealer
    ) throws -> Data {
        guard !password.isEmpty, salt.count == 16, rounds >= 1 else { throw BackupLockError.badKey }
        let derived = BackupRecoveryKey.deriveKey(password: password, salt: salt, rounds: rounds)
        return try lock(plain, key: derived, kind: .password, salt: salt, rounds: rounds, sealer: sealer)
    }

    /// Opens a password-locked backup (`BackupKeyKind.password`) using the salt and rounds stored in
    /// its authenticated header. Throws `.wrongKey` if `password` does not match the header's key id,
    /// or `.damaged` if the file was modified or truncated.
    public static func unlockWithPassword(_ file: Data, password: String, sealer: BackupSealer) throws -> Data {
        guard !password.isEmpty else { throw BackupLockError.badKey }
        let header = try BackupLockHeader.read(file)
        guard header.kind == .password, header.salt.count == 16, header.rounds >= 1 else {
            throw BackupLockError.wrongKey
        }
        let derived = BackupRecoveryKey.deriveKey(password: password, salt: header.salt, rounds: header.rounds)
        return try unlock(file, key: derived, sealer: sealer)
    }
}

/// Offline backup recovery helpers:
/// 1. Lossless human-readable encoding of a 256-bit backup key (Crockford Base32 with a 16-bit SHA-256
///    checksum) so an owner can store a paper or password-manager recovery copy outside iCloud Keychain.
/// 2. Pure-Foundation PBKDF2-HMAC-SHA256 key derivation (RFC 2898 / RFC 8018) for password-locked
///    backups (`BackupKeyKind.password = 2`), running identically on iOS, macOS, and Linux.
public enum BackupRecoveryKey {
    /// Production PBKDF2-HMAC-SHA256 work factor for password-locked backups.
    public static let defaultRounds: UInt32 = 200_000

    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static let decodeTable: [Character: UInt8] = {
        var map: [Character: UInt8] = [:]
        for (i, ch) in alphabet.enumerated() { map[ch] = UInt8(i) }
        map["O"] = 0
        map["I"] = 1
        map["L"] = 1
        return map
    }()

    /// Encodes a 32-byte backup key as 11 hyphen-separated 5-character Crockford Base32 groups
    /// carrying a 16-bit SHA-256 checksum to catch transcription typos immediately.
    public static func format(_ key: Data) throws -> String {
        guard key.count == 32 else { throw BackupLockError.badKey }
        let payload = [UInt8](key) + checksum(key)
        var chars: [Character] = []
        chars.reserveCapacity(55)
        var buffer: UInt32 = 0
        var bits = 0
        for byte in payload {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                let idx = Int((buffer >> bits) & 0x1F)
                chars.append(alphabet[idx])
            }
        }
        if bits > 0 {
            let idx = Int((buffer << (5 - bits)) & 0x1F)
            chars.append(alphabet[idx])
        }
        var groups: [String] = []
        groups.reserveCapacity(11)
        var offset = 0
        while offset < chars.count {
            let end = min(offset + 5, chars.count)
            groups.append(String(chars[offset..<end]))
            offset = end
        }
        return groups.joined(separator: "-")
    }

    /// Parses a formatted recovery key (case-insensitive; ignores spaces and hyphens; maps O->0, I/L->1)
    /// and verifies its 16-bit checksum. Returns nil on bad length, invalid character, or checksum mismatch.
    public static func parse(_ text: String) -> Data? {
        var values: [UInt8] = []
        values.reserveCapacity(55)
        for ch in text.uppercased() {
            if ch == "-" || ch == " " || ch == "\n" || ch == "\t" { continue }
            guard let v = decodeTable[ch] else { return nil }
            values.append(v)
        }
        guard values.count == 55 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(34)
        var buffer: UInt32 = 0
        var bits = 0
        for v in values {
            buffer = (buffer << 5) | UInt32(v)
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8((buffer >> bits) & 0xFF))
            }
        }
        // Remaining 3 padding bits must be zero.
        guard bits == 3, (buffer & 0x07) == 0, bytes.count == 34 else { return nil }
        let key = Data(bytes[0..<32])
        let expected = checksum(key)
        guard bytes[32] == expected[0] && bytes[33] == expected[1] else { return nil }
        return key
    }

    private static func checksum(_ key: Data) -> [UInt8] {
        var sha = RingSHA256()
        sha.update(Array("roshi-ring recovery v1".utf8))
        sha.update(Array(key))
        return Array(sha.finalize().prefix(2))
    }

    /// HMAC-SHA256 (RFC 2104) implemented over `RingSHA256`.
    public static func hmacSHA256(key: [UInt8], message: [UInt8]) -> [UInt8] {
        var k = key
        if k.count > 64 {
            var sha = RingSHA256()
            sha.update(k)
            k = sha.finalize()
        }
        if k.count < 64 {
            k.append(contentsOf: repeatElement(0, count: 64 - k.count))
        }
        var inner = RingSHA256()
        inner.update(k.map { $0 ^ 0x36 })
        inner.update(message)
        let innerHash = inner.finalize()
        var outer = RingSHA256()
        outer.update(k.map { $0 ^ 0x5C })
        outer.update(innerHash)
        return outer.finalize()
    }

    /// PBKDF2-HMAC-SHA256 (RFC 2898 / RFC 8018) deriving `length` bytes (default 32 bytes for AES-256).
    public static func deriveKey(password: String, salt: Data, rounds: UInt32 = defaultRounds,
                                 length: Int = 32) -> Data {
        deriveKey(passwordBytes: Array(password.utf8), saltBytes: Array(salt), rounds: rounds, length: length)
    }

    static func deriveKey(passwordBytes: [UInt8], saltBytes: [UInt8], rounds: UInt32, length: Int = 32) -> Data {
        guard rounds >= 1, length > 0 else { return Data() }
        var k = passwordBytes
        if k.count > 64 {
            var sha = RingSHA256()
            sha.update(k)
            k = sha.finalize()
        }
        if k.count < 64 {
            k.append(contentsOf: repeatElement(0, count: 64 - k.count))
        }
        var innerBase = RingSHA256()
        innerBase.update(k.map { $0 ^ 0x36 })
        var outerBase = RingSHA256()
        outerBase.update(k.map { $0 ^ 0x5C })

        func hmac(_ msg: [UInt8]) -> [UInt8] {
            var i = innerBase
            i.update(msg)
            var o = outerBase
            o.update(i.finalize())
            return o.finalize()
        }

        let blockCount = (length + 31) / 32
        var derived: [UInt8] = []
        derived.reserveCapacity(blockCount * 32)
        for block in 1...blockCount {
            let b = UInt32(block)
            var saltBlock = saltBytes
            saltBlock.append(contentsOf: [
                UInt8((b >> 24) & 0xFF), UInt8((b >> 16) & 0xFF),
                UInt8((b >> 8) & 0xFF), UInt8(b & 0xFF),
            ])
            var u = hmac(saltBlock)
            var t = u
            if rounds > 1 {
                for _ in 1..<rounds {
                    u = hmac(u)
                    for idx in 0..<32 { t[idx] ^= u[idx] }
                }
            }
            derived.append(contentsOf: t)
        }
        return Data(derived.prefix(length))
    }
}
