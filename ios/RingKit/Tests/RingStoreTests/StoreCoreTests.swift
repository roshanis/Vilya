// RingStoreTests: pure-Swift tests for SQLite schema creation, CRUD, no-delete protection,
// and add-only history import idempotency. Synthetic data only.
import Foundation
import RingTime
import XCTest
@testable import RingStore

/// Builds temporary directories and file helpers for RingStore tests.
enum ImportFixtures {
    static func tempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ringstore-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func bytes(_ path: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: path))
    }

    static func listing(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }
}

final class StoreCoreTests: XCTestCase {
    private func textCol(_ row: [SQLValue]) -> String? {
        if case .text(let s) = row[0] { return s }
        return nil
    }

    func testFreshDatabaseCreatesExpectedTablesAndIndexes() throws {
        let db = try RingDatabase.inMemory()
        let tables = Set(try db.connection.query("SELECT name FROM sqlite_master WHERE type='table'").compactMap(textCol))
        for required in ["raw_packets", "samples", "sleep_sessions", "sleep_stages", "battery_log", "sync_runs", "morning_notes", "past_samples", "past_sleep"] {
            XCTAssertTrue(tables.contains(required), "missing table \(required)")
        }
        let indexes = Set(try db.connection.query("SELECT name FROM sqlite_master WHERE type='index'").compactMap(textCol))
        XCTAssertFalse(indexes.isEmpty)
    }

    func testSampleAndSleepUpsertRoundTripAndNoDeletesGuard() throws {
        let db = try RingDatabase.inMemory()
        let t0 = WallMinute(iso: "2026-06-15T01:00")!
        let t1 = WallMinute(iso: "2026-06-15T01:15")!
        _ = try db.upsertSeries(kind: "hr", rows: [
            SeriesPoint(ts: t0, value: 56.0),
            SeriesPoint(ts: t1, value: 58.0),
        ])
        let got = try db.series(kind: "hr", start: t0, end: WallMinute(iso: "2026-06-15T02:00")!)
        XCTAssertEqual(got.map(\.value), [56.0, 58.0])

        let wakeDay = RingDay(iso: "2026-06-15")!
        let sleepStart = WallMinute(iso: "2026-06-14T23:00")!
        let sleepEnd = WallMinute(iso: "2026-06-15T07:00")!
        let session = SleepSession(start: sleepStart, end: sleepEnd, stages: [
            SleepStage(start: sleepStart, stage: "light", minutes: 300),
            SleepStage(start: sleepStart.adding(minutes: 300)!, stage: "deep", minutes: 180),
        ])
        _ = try db.upsertSleep([session])
        XCTAssertEqual(try db.sleepForDay(wakeDay)?.wakeDay, wakeDay)

        // withNoDeletes blocks DELETE statements
        XCTAssertThrowsError(try db.withNoDeletes {
            try db.connection.execute("DELETE FROM samples")
        })
        XCTAssertEqual(try db.series(kind: "hr", start: t0, end: WallMinute(iso: "2026-06-15T02:00")!).count, 2)
    }

    func testImportHistoryIsAddOnlyAndIdempotent() throws {
        let dir = try ImportFixtures.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcPath = dir.appendingPathComponent("src.db").path
        let dstPath = dir.appendingPathComponent("dst.db").path
        let ts = WallMinute(iso: "2026-06-15T08:00")!
        do {
            let src = try RingDatabase(path: srcPath)
            _ = try src.addRaw(syncedAt: ts, label: "steps:0", packets: [[0x43, 0x00]])
            _ = try src.upsertSeries(kind: "steps", rows: [SeriesPoint(ts: ts, value: 450)])
            try src.addBattery(ts: ts, percent: 84, charging: false, source: "sync")
        }
        let dst = try RingDatabase(path: dstPath)
        let first = try dst.importHistory(fromBackupAt: srcPath, now: ts)
        XCTAssertFalse(first.alreadyImported)
        XCTAssertGreaterThan(first.tables["samples"]?.added ?? 0, 0)
        XCTAssertGreaterThan(first.tables["raw_packets"]?.added ?? 0, 0)
        let second = try dst.importHistory(fromBackupAt: srcPath, now: ts)
        XCTAssertTrue(second.alreadyImported)
        XCTAssertTrue(second.tables.isEmpty)
    }
}
