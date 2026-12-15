// RingStoreTests: the locked phone backup's header, key ids and errors (#128). On Linux with a test
// sealer; the real AES-GCM sealer (CryptoKit) is tested where CryptoKit exists (the Mac).
import Foundation
import XCTest
@testable import RingStore

/// A stand-in for AES-GCM that is NOT encryption: the bytes XOR the key, and a 16-byte check of key,
/// additional data and bytes. Enough to test what is around the sealing.
private struct TestSealer: BackupSealer {
    private func check(_ key: Data, _ aad: Data, _ body: Data) -> Data {
        var sha = RingSHA256()
        sha.update(Array(key)); sha.update(Array(aad)); sha.update(Array(body))
        return Data(sha.finalize().prefix(16))
    }

    private func mix(_ data: Data, _ key: Data) -> Data {
        Data(data.enumerated().map { $0.element ^ key[key.startIndex + $0.offset % key.count] })
    }

    func seal(_ plain: Data, key: Data, aad: Data) throws -> Data {
        let body = mix(plain, key)
        return body + check(key, aad, body)
    }

    func open(_ sealed: Data, key: Data, aad: Data) throws -> Data {
        guard sealed.count >= 16 else { throw BackupLockError.damaged }
        let body = Data(sealed.dropLast(16))
        guard Data(sealed.suffix(16)) == check(key, aad, body) else { throw BackupLockError.damaged }
        return mix(body, key)
    }
}

final class PhoneBackupLockTests: XCTestCase {
    private let key = Data((0..<32).map { UInt8($0) })
    private let otherKey = Data((0..<32).map { UInt8(255 - $0) })
    private let plain = Data("SQLite format 3\u{0}made-up backup bytes".utf8)

    func testLockedThenUnlockedWithTheSameKey() throws {
        let file = try BackupLock.lock(plain, key: key, sealer: TestSealer())
        XCTAssertTrue(BackupLock.isLocked(file))
        XCTAssertFalse(file.range(of: Data("SQLite format 3".utf8)) != nil, "the plain header must not show")
        XCTAssertEqual(try BackupLock.unlock(file, key: key, sealer: TestSealer()), plain)
    }

    func testTheHeader() throws {
        let file = try BackupLock.lock(plain, key: key, sealer: TestSealer())
        XCTAssertEqual(Data(file.prefix(6)), Data([0x52, 0x52, 0x42, 0x4B, 1, 1]))
        let header = try BackupLockHeader.read(file)
        XCTAssertEqual(header, BackupLockHeader(kind: .appKey, keyID: BackupLock.keyID(key)))
        XCTAssertEqual(header.bytes, Data(file.prefix(BackupLockHeader.size)))
        let password = BackupLockHeader(kind: .password, keyID: Data(repeating: 7, count: 8),
                                        salt: Data(repeating: 9, count: 16), rounds: 600_000)
        XCTAssertEqual(try BackupLockHeader.read(password.bytes), password)
    }

    func testAWrongKeyIsToldApartFromDamage() throws {
        var file = try BackupLock.lock(plain, key: key, sealer: TestSealer())
        XCTAssertThrowsError(try BackupLock.unlock(file, key: otherKey, sealer: TestSealer())) {
            XCTAssertEqual($0 as? BackupLockError, .wrongKey)
        }
        file[file.count - 20] ^= 1
        XCTAssertThrowsError(try BackupLock.unlock(file, key: key, sealer: TestSealer())) {
            XCTAssertEqual($0 as? BackupLockError, .damaged)
        }
    }

    func testAChangedHeaderDoesNotOpen() throws {
        var file = try BackupLock.lock(plain, key: key, sealer: TestSealer())
        file[20] ^= 1   // the salt: authenticated, so the file no longer opens
        XCTAssertThrowsError(try BackupLock.unlock(file, key: key, sealer: TestSealer())) {
            XCTAssertEqual($0 as? BackupLockError, .damaged)
        }
    }

    func testAPlainCopyOrANewerFileIsRefused() throws {
        XCTAssertFalse(BackupLock.isLocked(plain))
        XCTAssertThrowsError(try BackupLock.unlock(plain, key: key, sealer: TestSealer())) {
            XCTAssertEqual($0 as? BackupLockError, .notLocked)
        }
        var file = try BackupLock.lock(plain, key: key, sealer: TestSealer())
        file[4] = 2
        XCTAssertThrowsError(try BackupLock.unlock(file, key: key, sealer: TestSealer())) {
            XCTAssertEqual($0 as? BackupLockError, .newerVersion)
        }
        XCTAssertThrowsError(try BackupLock.lock(plain, key: Data(count: 16), sealer: TestSealer())) {
            XCTAssertEqual($0 as? BackupLockError, .badKey)
        }
    }

    func testTheKeyIDIsFixedAndPerKey() {
        XCTAssertEqual(BackupLock.keyID(key).count, 8)
        XCTAssertEqual(BackupLock.keyID(key), BackupLock.keyID(key))
        XCTAssertNotEqual(BackupLock.keyID(key), BackupLock.keyID(otherKey))
        XCTAssertNotEqual(BackupLock.keyID(key), Data(key.prefix(8)))
    }

    #if canImport(CryptoKit)
    func testAESGCMRoundTripAndRefusals() throws {
        let sealer = AESGCMBackupSealer()
        let realKey = AESGCMBackupSealer.newKey()
        XCTAssertEqual(realKey.count, 32)
        let file = try BackupLock.lock(plain, key: realKey, sealer: sealer)
        XCTAssertEqual(file.count, BackupLockHeader.size + 12 + plain.count + 16)
        XCTAssertEqual(try BackupLock.unlock(file, key: realKey, sealer: sealer), plain)
        // Two locks of the same copy differ (a fresh nonce each time).
        XCTAssertNotEqual(try BackupLock.lock(plain, key: realKey, sealer: sealer), file)
        var changed = file
        changed[changed.count - 1] ^= 1
        XCTAssertThrowsError(try BackupLock.unlock(changed, key: realKey, sealer: sealer)) {
            XCTAssertEqual($0 as? BackupLockError, .damaged)
        }
        XCTAssertThrowsError(try BackupLock.unlock(file, key: AESGCMBackupSealer.newKey(), sealer: sealer)) {
            XCTAssertEqual($0 as? BackupLockError, .wrongKey)
        }
    }
    #endif

    func testPBKDF2HMACSHA256MatchesStandardVectors() {
        // RFC 6070 / PBKDF2-HMAC-SHA256 standard test vectors ("password", "salt", c=1 and c=2, dkLen=32).
        let salt = Data("salt".utf8)
        let c1 = BackupRecoveryKey.deriveKey(password: "password", salt: salt, rounds: 1, length: 32)
        XCTAssertEqual(
            c1.map { String(format: "%02x", $0) }.joined(),
            "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b"
        )
        let c2 = BackupRecoveryKey.deriveKey(password: "password", salt: salt, rounds: 2, length: 32)
        XCTAssertEqual(
            c2.map { String(format: "%02x", $0) }.joined(),
            "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43"
        )
    }

    func testRecoveryKeyFormatParseAndTypoRejection() throws {
        let code = try BackupRecoveryKey.format(key)
        let groups = code.split(separator: "-")
        XCTAssertEqual(groups.count, 11)
        XCTAssertTrue(groups.allSatisfy { $0.count == 5 })
        XCTAssertEqual(BackupRecoveryKey.parse(code), key)
        // Case-insensitive, whitespace-tolerant, and Crockford O->0 / I,L->1 tolerant.
        let sloppy = code.lowercased().replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "0", with: "o").replacingOccurrences(of: "1", with: "l")
        XCTAssertEqual(BackupRecoveryKey.parse(sloppy), key)
        // Flipping any single character breaks the 16-bit checksum.
        var chars = Array(code)
        chars[0] = chars[0] == "0" ? "2" : "0"
        XCTAssertNil(BackupRecoveryKey.parse(String(chars)))
        XCTAssertThrowsError(try BackupRecoveryKey.format(Data(count: 16))) {
            XCTAssertEqual($0 as? BackupLockError, .badKey)
        }
    }

    func testPasswordLockedBackupRoundTripAndRefusals() throws {
        let salt = Data((100..<116).map { UInt8($0) })
        let sealed = try BackupLock.lockWithPassword(plain, password: "correct horse battery staple",
                                                     salt: salt, rounds: 1_000, sealer: TestSealer())
        let header = try BackupLockHeader.read(sealed)
        XCTAssertEqual(header.kind, .password)
        XCTAssertEqual(header.salt, salt)
        XCTAssertEqual(header.rounds, 1_000)
        XCTAssertEqual(
            try BackupLock.unlockWithPassword(sealed, password: "correct horse battery staple", sealer: TestSealer()),
            plain
        )
        XCTAssertThrowsError(
            try BackupLock.unlockWithPassword(sealed, password: "wrong password", sealer: TestSealer())
        ) {
            XCTAssertEqual($0 as? BackupLockError, .wrongKey)
        }
        var tampered = sealed
        tampered[tampered.count - 5] ^= 1
        XCTAssertThrowsError(
            try BackupLock.unlockWithPassword(tampered, password: "correct horse battery staple", sealer: TestSealer())
        ) {
            XCTAssertEqual($0 as? BackupLockError, .damaged)
        }
    }

    func testCompanionBundleSealsUserFilesAndRestoresAddOnly() throws {
        let fm = FileManager.default
        let src = fm.temporaryDirectory.appendingPathComponent("companion-src-" + UUID().uuidString, isDirectory: true)
        let dst = fm.temporaryDirectory.appendingPathComponent("companion-dst-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: src); try? fm.removeItem(at: dst) }

        let tags = Data("{\"kind\":\"ring-diary-tags\",\"schema\":1,\"days\":{}}".utf8)
        let checkins = Data("{\"kind\":\"ring-diary-morning-checkins\",\"schema\":1,\"days\":{}}".utf8)
        let exps = Data("{\"kind\":\"ring-diary-experiments\",\"schema\":1,\"experiments\":[]}".utf8)
        try tags.write(to: src.appendingPathComponent("day-tags.json"))
        try checkins.write(to: src.appendingPathComponent("morning-checkins.json"))
        try exps.write(to: src.appendingPathComponent("experiments.json"))

        let sealed = try XCTUnwrap(PhoneBackupCompanion.sealDirectory(src, key: key, sealer: TestSealer()))
        XCTAssertTrue(BackupLock.isLocked(sealed))
        // Pre-populate day-tags.json in destination so we verify add-only never overwrites existing files.
        let existingTags = Data("{\"existing\":true}".utf8)
        try existingTags.write(to: dst.appendingPathComponent("day-tags.json"))

        let report = try PhoneBackupCompanion.restore(sealed, into: dst, keys: [key], sealer: TestSealer())
        XCTAssertEqual(report.skippedExisting, ["day-tags.json"])
        XCTAssertEqual(report.restored, ["experiments.json", "morning-checkins.json"])
        XCTAssertEqual(try Data(contentsOf: dst.appendingPathComponent("day-tags.json")), existingTags)
        XCTAssertEqual(try Data(contentsOf: dst.appendingPathComponent("morning-checkins.json")), checkins)
        XCTAssertEqual(try Data(contentsOf: dst.appendingPathComponent("experiments.json")), exps)

        // Disallowed file names (e.g. path traversal) are rejected on seal.
        XCTAssertThrowsError(try PhoneBackupCompanion.seal(files: ["../evil.json": Data()], key: key, sealer: TestSealer())) {
            XCTAssertEqual($0 as? PhoneBackupCompanionError, .disallowedFileName("../evil.json"))
        }
    }
}
