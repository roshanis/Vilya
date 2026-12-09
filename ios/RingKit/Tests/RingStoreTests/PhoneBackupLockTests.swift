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
}
