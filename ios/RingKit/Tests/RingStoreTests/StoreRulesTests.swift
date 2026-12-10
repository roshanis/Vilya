// RingStoreTests: the safety rules of the SQLite wrapper and of the store (hand-made values only).
import Foundation
import XCTest
import RingTime
@testable import RingStore

final class StoreRulesTests: XCTestCase {
    private let t0 = WallMinute(iso: "2026-11-10T08:00")!

    // MARK: - SQLite wrapper

    func testOneStatementPerCall() throws {
        let db = try SQLiteConnection(path: ":memory:")
        try db.execute("CREATE TABLE t (x INTEGER)")
        XCTAssertThrowsError(try db.execute("INSERT INTO t VALUES (1); DROP TABLE t")) { error in
            XCTAssertEqual((error as? SQLiteError)?.message, "only one statement per call")
        }
        XCTAssertEqual(try db.scalar("SELECT COUNT(*) FROM t")?.int, 0)   // nothing ran
        try db.execute("INSERT INTO t VALUES (1); -- a trailing comment is fine")
        try db.execute("INSERT INTO t VALUES (2);  ")
        XCTAssertEqual(try db.scalar("SELECT COUNT(*) FROM t")?.int, 2)
    }

    func testValuesOnlyThroughBindings() throws {
        let db = try SQLiteConnection(path: ":memory:")
        try db.execute("CREATE TABLE t (s TEXT, r REAL, i INTEGER, b BLOB, n TEXT)")
        let hostile = "x'); DROP TABLE t; --"
        try db.execute("INSERT INTO t VALUES (?,?,?,?,?)",
                       [.text(hostile), .real(1.5), .integer(-7), .blob([0, 1, 0xFF]), .null])
        XCTAssertEqual(try db.query("SELECT s, r, i, b, n FROM t"),
                       [[.text(hostile), .real(1.5), .integer(-7), .blob([0, 1, 0xFF]), .null]])
        try db.execute("INSERT INTO t (s, b) VALUES (?, ?)", [.text(""), .blob([])])
        XCTAssertEqual(try db.query("SELECT s, length(b) FROM t WHERE s = ''"), [[.text(""), .integer(0)]])
        XCTAssertThrowsError(try db.execute("INSERT INTO t (s) VALUES (?)", []))
        XCTAssertThrowsError(try db.execute("INSERT INTO t (s) VALUES (?)", [.null, .null]))
        XCTAssertThrowsError(try db.execute("SELECT * FROM no_such_table"))
    }

    func testTransactionRollsBackOnError() throws {
        let db = try SQLiteConnection(path: ":memory:")
        try db.execute("CREATE TABLE t (x INTEGER PRIMARY KEY)")
        struct Boom: Error {}
        XCTAssertThrowsError(try db.transaction {
            try db.execute("INSERT INTO t VALUES (1)")
            throw Boom()
        })
        XCTAssertFalse(db.inTransaction)
        XCTAssertEqual(try db.scalar("SELECT COUNT(*) FROM t")?.int, 0)

        // A nested failure undoes only its own work.
        try db.transaction {
            try db.execute("INSERT INTO t VALUES (1)")
            XCTAssertThrowsError(try db.transaction {
                try db.execute("INSERT INTO t VALUES (2)")
                try db.execute("INSERT INTO t VALUES (1)")    // primary key clash
            })
            try db.execute("INSERT INTO t VALUES (3)")
        }
        XCTAssertEqual(try db.query("SELECT x FROM t ORDER BY x"), [[.integer(1)], [.integer(3)]])
    }

    // MARK: - Store rules

    func testRawPacketsArePlainInsertsWithNewBatches() throws {
        let store = try RingDatabase.inMemory()
        XCTAssertEqual(try store.addRaw(syncedAt: t0, label: "steps:0", packets: [[0x43, 0xFF]]), 1)
        XCTAssertEqual(try store.addRaw(syncedAt: t0, label: "steps:0", packets: [[0x43, 0xFF]]), 2)
        let rows = try store.rawPackets()
        XCTAssertEqual(rows.map(\.id), [1, 2])                 // the same bytes twice are two rows
        XCTAssertEqual(rows.map(\.batch), [1, 2])
        XCTAssertEqual(rows.map(\.hex), ["43 ff", "43 ff"])
        XCTAssertEqual(rows.map(\.syncedAt), ["2026-11-10T08:00", "2026-11-10T08:00"])
    }

    func testSampleValuesAreStoredAsReal() throws {
        let store = try RingDatabase.inMemory()
        try store.upsertSteps([StepRow(start: t0, steps: 12, calories: 3, distance: 9)])
        XCTAssertEqual(try store.connection.query("SELECT DISTINCT typeof(value) FROM samples"), [[.text("real")]])
    }

    func testNoDeletesBlocksDeletesAndRawUpdatesButAllowsUpserts() throws {
        let store = try RingDatabase.inMemory()
        try store.addRaw(syncedAt: t0, label: "steps:0", packets: [[0x43, 0xFF]])
        try store.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: t0, value: 60)])
        try store.withNoDeletes {
            XCTAssertThrowsError(try store.connection.execute("DELETE FROM samples"))
            XCTAssertThrowsError(try store.connection.execute("DELETE FROM raw_packets"))
            XCTAssertThrowsError(try store.connection.execute("UPDATE raw_packets SET hex = ''"))
            try store.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: t0, value: 61)])   // REPLACE still works
            try store.addRaw(syncedAt: t0, label: "steps:0", packets: [[0x43, 0xFF]])
        }
        XCTAssertEqual(try store.series(kind: "hr", start: t0, end: t0.adding(minutes: 1)!).map(\.value), [61])
        XCTAssertEqual(try store.rawPackets().count, 2)
        // The guard is gone afterwards, also after an error inside it.
        struct Boom: Error {}
        XCTAssertThrowsError(try store.withNoDeletes { throw Boom() })
        try store.connection.execute("DELETE FROM samples WHERE kind = ?", [.text("hr")])
        XCTAssertTrue(try store.series(kind: "hr", start: t0, end: t0.adding(minutes: 1)!).isEmpty)
    }

    func testNestedNoDeletesKeepsTheOuterGuard() throws {
        let store = try RingDatabase.inMemory()
        try store.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: t0, value: 60)])
        try store.addRaw(syncedAt: t0, label: "steps:0", packets: [[0x43, 0xFF]])   // triggers fire per row
        XCTAssertFalse(store.deletesBlocked)
        try store.withNoDeletes {
            try store.withNoDeletes { XCTAssertTrue(store.deletesBlocked) }
            // The inner call ended; the outer one must still refuse deletes.
            XCTAssertTrue(store.deletesBlocked)
            XCTAssertThrowsError(try store.connection.execute("DELETE FROM samples"))
            XCTAssertThrowsError(try store.connection.execute("UPDATE raw_packets SET hex = ''"))
        }
        XCTAssertFalse(store.deletesBlocked)
        XCTAssertEqual(try store.series(kind: "hr", start: t0, end: t0.adding(minutes: 1)!).map(\.value), [60])
    }

    func testNestedTransactionNeverCommitsAfterTheOuterOneWasRolledBack() throws {
        let db = try SQLiteConnection(path: ":memory:")
        try db.execute("CREATE TABLE t (x INTEGER)")
        XCTAssertThrowsError(try db.transaction {
            try db.execute("INSERT INTO t VALUES (1)")
            // What SQLite does by itself after SQLITE_FULL, SQLITE_IOERR, SQLITE_NOMEM or an interrupt.
            try db.execute("ROLLBACK")
            try db.transaction { try db.execute("INSERT INTO t VALUES (2)") }
        }) { error in
            XCTAssertEqual(error as? SQLiteError, SQLiteError.transactionLost)
        }
        XCTAssertFalse(db.inTransaction)
        XCTAssertEqual(try db.scalar("SELECT COUNT(*) FROM t")?.int, 0)
        // The connection works normally afterwards.
        try db.transaction { try db.execute("INSERT INTO t VALUES (3)") }
        XCTAssertEqual(try db.scalar("SELECT COUNT(*) FROM t")?.int, 1)
    }

    func testSleepStagesFollowEachOther() throws {
        let store = try RingDatabase.inMemory()
        let start = WallMinute(iso: "2026-11-09T23:00")!
        try store.upsertSleep([SleepSession(start: start, end: WallMinute(iso: "2026-11-10T00:30")!, stages: [
            SleepStage(start: nil, stage: "light", minutes: 30),
            SleepStage(start: nil, stage: "deep", minutes: 45),
            SleepStage(start: nil, stage: "awake", minutes: 15),
        ])])
        let night = try XCTUnwrap(try store.sleepForDay(RingDay(iso: "2026-11-10")!))
        XCTAssertEqual(night.stages.compactMap { $0.start?.iso },
                       ["2026-11-09T23:00", "2026-11-09T23:30", "2026-11-10T00:15"])
        XCTAssertEqual(night.wakeDay.iso, "2026-11-10")
    }

    func testFailedRunNeverOverwritesSuccess() throws {
        let store = try RingDatabase.inMemory()
        try store.recordRun(ts: t0, status: "ok", battery: 80, notesJSON: "{}")
        try store.recordRun(ts: t0, status: "failed", battery: nil, notesJSON: "{\"error\": 1}")
        XCTAssertEqual(try store.connection.query("SELECT battery, notes, status FROM sync_runs"),
                       [[.integer(80), .text("{}"), .text("ok")]])
        XCTAssertTrue(try store.syncedOK(since: t0))
    }

    func testPacketHex() {
        XCTAssertEqual(PacketHex.encode([]), "")
        XCTAssertEqual(PacketHex.encode([0x00, 0x0B, 0xFF]), "00 0b ff")
        XCTAssertEqual(PacketHex.decode("00 0b ff"), [0x00, 0x0B, 0xFF])
        XCTAssertEqual(PacketHex.decode("000BfF"), [0x00, 0x0B, 0xFF])
        XCTAssertEqual(PacketHex.decode(""), [])
        XCTAssertNil(PacketHex.decode("0"))
        XCTAssertNil(PacketHex.decode("0 0"))
        XCTAssertNil(PacketHex.decode("zz"))
        for n in 0..<64 {
            let bytes = (0..<n).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }
            XCTAssertEqual(PacketHex.decode(PacketHex.encode(bytes)), bytes)
        }
    }

    func testUpsertSeriesBatchAndDuplicateTimestampsKeepPastSamples() throws {
        let store = try RingDatabase.inMemory()
        let t0 = WallMinute(iso: "2026-01-10T08:00")!
        let t1 = WallMinute(iso: "2026-01-10T08:05")!
        try store.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: t0, value: 60), SeriesPoint(ts: t1, value: 62)])
        try store.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: t0, value: 64), SeriesPoint(ts: t1, value: 62)])
        try store.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: t0, value: 68), SeriesPoint(ts: t0, value: 72)])
        let series = try store.series(kind: "hr", start: t0, end: WallMinute(iso: "2026-01-10T09:00")!)
        XCTAssertEqual(series, [SeriesPoint(ts: t0, value: 72), SeriesPoint(ts: t1, value: 62)])
        let past = try store.connection.query("SELECT value FROM past_samples WHERE kind='hr' AND ts='2026-01-10T08:00' ORDER BY value")
        XCTAssertEqual(past.compactMap { $0.first?.double }, [60, 64, 68])
    }

    func testSeriesKindsMatchesSingleKindReads() throws {
        let store = try RingDatabase.inMemory()
        let start = WallMinute(iso: "2026-01-10T00:00")!
        let mid = WallMinute(iso: "2026-01-10T08:00")!
        let end = WallMinute(iso: "2026-01-11T00:00")!
        try store.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: start, value: 55), SeriesPoint(ts: mid, value: 70)])
        try store.upsertSeries(kind: "hrv", rows: [SeriesPoint(ts: start, value: 44)])
        let batched = try store.series(kinds: ["hr", "hrv", "spo2"], start: start, end: end)
        XCTAssertEqual(batched["hr"], try store.series(kind: "hr", start: start, end: end))
        XCTAssertEqual(batched["hrv"], try store.series(kind: "hrv", start: start, end: end))
        XCTAssertEqual(batched["spo2"], [])
        XCTAssertEqual(try store.series(kinds: [], start: start, end: end), [:])
    }

    func testNestedTransactionsUseDistinctSavepoints() throws {
        let store = try RingDatabase.inMemory()
        let t0 = WallMinute(iso: "2026-01-10T08:00")!
        let t1 = WallMinute(iso: "2026-01-10T08:05")!
        struct Stop: Error {}
        try store.connection.transaction {
            try store.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: t0, value: 60)])
            try? store.connection.transaction {
                try store.connection.transaction {
                    try store.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: t1, value: 70)])
                    throw Stop()
                }
            }
        }
        let rows = try store.series(kind: "hr", start: t0, end: WallMinute(iso: "2026-01-10T09:00")!)
        XCTAssertEqual(rows, [SeriesPoint(ts: t0, value: 60)])
    }

    func testLegacySamplesMigratesToWithoutRowid() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("ringstore-legacy-samples-\(UUID().uuidString).db").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        do {
            let raw = try SQLiteConnection(path: path)
            try raw.executeScript("""
                CREATE TABLE samples (kind TEXT, ts TEXT, value REAL, PRIMARY KEY (kind, ts));
                INSERT INTO samples VALUES ('hr', '2026-01-10T01:00', 54.0);
                INSERT INTO samples VALUES ('hr', NULL, 99.0);
                """)
        }
        let store = try RingDatabase(path: path)
        let ddl = try XCTUnwrap(try store.connection.scalar(
            "SELECT sql FROM sqlite_master WHERE type='table' AND name='samples'")?.string)
        XCTAssertTrue(ddl.uppercased().contains("WITHOUT ROWID"))
        let got = try store.series(kind: "hr", start: WallMinute(iso: "2026-01-10T00:00")!,
                                   end: WallMinute(iso: "2026-01-10T03:00")!)
        XCTAssertEqual(got, [SeriesPoint(ts: WallMinute(iso: "2026-01-10T01:00")!, value: 54.0)])
        XCTAssertTrue(try store.integrityOK())
    }

    func testAddRawStoresBlobsAndKeepsEveryRepeat() throws {
        let store = try RingDatabase.inMemory()
        let am = WallMinute(iso: "2026-01-10T08:00")!
        let pm = WallMinute(iso: "2026-01-10T20:00")!
        let pkt: [[UInt8]] = [[0x43, 0xFF]]
        let b1 = try store.addRaw(syncedAt: am, label: "steps:0", packets: pkt)
        XCTAssertEqual(try store.connection.scalar("SELECT typeof(hex) FROM raw_packets WHERE batch=?", [.integer(b1)])?.string, "blob")
        let b2 = try store.addRaw(syncedAt: pm, label: "steps:0", packets: pkt)
        XCTAssertEqual(b2, b1 + 1)
        let rows = try store.rawPackets()
        XCTAssertEqual(rows.map(\.syncedAt), ["2026-01-10T08:00", "2026-01-10T20:00"])
        XCTAssertEqual(rows.map(\.hex), ["43 ff", "43 ff"])
        XCTAssertEqual(rows.map(\.payload), [[0x43, 0xFF], [0x43, 0xFF]])
    }

    func testAFailedSamplesCopyLeavesTheOldTable() throws {
        // A hand-made table without the key holds two rows for one (kind, ts): the copy fails part way.
        let db = try SQLiteConnection(path: ":memory:")
        try db.executeScript("""
            CREATE TABLE samples (kind TEXT, ts TEXT, value REAL);
            INSERT INTO samples VALUES ('hr', '2026-01-10T01:00', 54.0);
            INSERT INTO samples VALUES ('hr', '2026-01-10T01:00', 55.0);
            """)
        XCTAssertThrowsError(try RingSchema.migrate(db))
        let ddl = try XCTUnwrap(try db.scalar("SELECT sql FROM sqlite_master WHERE name='samples'")?.string)
        XCTAssertFalse(ddl.uppercased().contains("WITHOUT ROWID"))
        XCTAssertEqual(try db.scalar("SELECT COUNT(*) FROM samples")?.int, 2)
        XCTAssertNil(try db.scalar("SELECT name FROM sqlite_master WHERE name='samples_v2'")?.string)
    }
}
