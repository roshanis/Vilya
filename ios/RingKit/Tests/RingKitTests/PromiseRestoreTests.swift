// RingKitTests: the data promises D2 and D7 (docs/PROMISES.md): an import or a restore only adds, doing it
// twice changes nothing, the phone's own rows are never overwritten or deleted, and a locked backup without
// its key changes nothing. Random made-up rows from a fixed seed, in temporary files only.
import Foundation
import XCTest
import RingKit
import RingStore

/// XOR with the key plus a 16-byte check, enough to tell a wrong key (as AES-GCM does). Not encryption.
private struct XorSealer: BackupSealer {
    private func check(_ key: Data, _ aad: Data, _ body: Data) -> Data {
        var acc = [UInt8](repeating: 0, count: 16)
        for (i, b) in (key + aad + body).enumerated() { acc[i % 16] = acc[i % 16] &* 31 &+ b &+ UInt8(i & 0xFF) }
        return Data(acc)
    }

    private func mix(_ data: Data, _ key: Data) -> Data {
        Data(data.enumerated().map { $0.element ^ key[key.startIndex + $0.offset % key.count] })
    }

    func seal(_ plain: Data, key: Data, aad: Data) throws -> Data {
        let body = mix(plain, key)
        return body + check(key, aad, body)
    }

    func open(_ sealed: Data, key: Data, aad: Data) throws -> Data {
        let body = Data(sealed.dropLast(16))
        guard sealed.count >= 16, Data(sealed.suffix(16)) == check(key, aad, body) else { throw BackupLockError.damaged }
        return mix(body, key)
    }
}

final class PromiseRestoreTests: XCTestCase {
    private var dir: URL!
    private let now = WallMinute(iso: "2026-11-19T09:00")!
    private var state: UInt64 = 0

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("promise-restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func path(_ name: String) -> String { dir.appendingPathComponent(name).path }

    private func next(_ n: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(n))
    }

    /// A history of random made-up heart rate, HRV and steps rows over a few days.
    private func randomHistory(_ name: String, seed: UInt64) throws -> RingHistory {
        state = seed
        let history = try RingHistory(path: path(name))
        let first = try XCTUnwrap(RingDay(iso: "2026-11-10"))
        for d in 0..<(2 + next(5)) {
            let day = try XCTUnwrap(first.adding(days: d))
            try history.database.upsertSeries(kind: "hr", rows: (0..<(1 + next(30))).map {
                SeriesPoint(ts: day.midnight.adding(minutes: 30 * $0)!, value: Double(45 + next(40)))
            })
            try history.database.upsertSeries(kind: "hrv", rows: (0..<(1 + next(8))).map {
                SeriesPoint(ts: day.midnight.adding(minutes: 60 * $0)!, value: Double(20 + next(60)))
            })
            try history.database.upsertSteps((0..<(1 + next(12))).map {
                StepRow(start: day.midnight.adding(minutes: 7 * 60 + 15 * $0)!, steps: next(900), calories: 5, distance: 100)
            })
        }
        return history
    }

    /// Every stored row of the tables the import touches, as text, for an exact before/after comparison.
    private func snapshot(_ db: RingDatabase) throws -> [String] {
        var out: [String] = []
        for sql: SQL in ["SELECT kind, ts, value FROM samples ORDER BY kind, ts",
                         "SELECT * FROM sleep_sessions ORDER BY 1", "SELECT * FROM raw_packets ORDER BY 1",
                         "SELECT * FROM sync_runs ORDER BY 1", "SELECT * FROM battery_log ORDER BY 1"] {
            out += try db.connection.query(sql).map { "\($0)" }
        }
        return out
    }

    private func hr(_ db: RingDatabase) throws -> [String: String] {
        var out: [String: String] = [:]
        for row in try db.connection.query("SELECT ts, value FROM samples WHERE kind = 'hr'") {
            out[row[0].string ?? ""] = "\(row[1])"
        }
        return out
    }

    func test_D2_D7_restoringTwiceAddsNothingAndNeverOverwritesThePhonesOwnRows() throws {
        for seed: UInt64 in 1...12 {
            let backup = try randomHistory("source-\(seed).db", seed: seed)
            let copy = try backup.writeBackup(toPath: path("ring-phone-2026-11-19-\(seed).db"))
            let phone = try randomHistory("phone-\(seed).db", seed: seed &* 977)
            let ownBefore = try hr(phone.database)
            let rowsBefore = try snapshot(phone.database).count

            _ = try phone.importPhoneBackup(atPath: copy.path, now: now)
            let afterFirst = try snapshot(phone.database)
            // Nothing the phone held is gone or changed.
            let ownAfter = try hr(phone.database)
            for (ts, value) in ownBefore { XCTAssertEqual(ownAfter[ts], value, "seed \(seed) \(ts)") }
            XCTAssertGreaterThanOrEqual(afterFirst.count, rowsBefore)
            // Every reading in the backup is now on the phone (the phone's own value where both had one).
            for ts in try hr(backup.database).keys { XCTAssertNotNil(ownAfter[ts], "seed \(seed) \(ts)") }

            let again = try phone.importPhoneBackup(atPath: copy.path, now: now)
            XCTAssertEqual(again.rowsAdded, 0)
            XCTAssertEqual(try snapshot(phone.database), afterFirst, "seed \(seed)")
        }
    }

    func test_D7_aLockedBackupWithoutItsKeyChangesNothing() throws {
        let key = Data((0..<32).map { UInt8(($0 * 7 + 3) & 0xFF) })
        let wrong = Data((0..<32).map { UInt8(($0 * 11 + 5) & 0xFF) })
        let source = try randomHistory("source.db", seed: 42)
        let plain = try source.writeBackup(toPath: path(PhoneBackupName(day: RingDay(iso: "2026-11-18")!).fileName))
        let locked = try BackupLock.lockCopy(plain, key: key, sealer: XorSealer())
        let phone = try randomHistory("phone.db", seed: 43)
        let before = try snapshot(phone.database)
        for keys in [[wrong], []] {
            XCTAssertThrowsError(try phone.importPhoneBackup(atPath: locked.path, keys: keys, sealer: XorSealer(), now: now)) {
                XCTAssertEqual($0 as? BackupLockError, .wrongKey)
            }
            XCTAssertEqual(try snapshot(phone.database), before)
        }
    }
}
