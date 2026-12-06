// RingStoreTests: the phone's database in WAL mode, its read-only reader (held while a sync runs), and a
// backup copy of a database in WAL mode. Synthetic rows in temporary files only.
import Foundation
import XCTest
import RingTime
@testable import RingStore

final class WALTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = try ImportFixtures.tempDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func path(_ name: String) -> String { dir.appendingPathComponent(name).path }

    private func addHR(_ db: RingDatabase, _ iso: String, _ value: Double) throws {
        try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: try XCTUnwrap(WallMinute(iso: iso)), value: value)])
    }

    private func hrRows(_ db: RingDatabase) throws -> Int {
        try XCTUnwrap(db.connection.scalar("SELECT count(*) FROM samples WHERE kind='hr'")?.int)
    }

    private func walBytes(_ name: String) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: path(name) + "-wal")
        return try XCTUnwrap((attributes[.size] as? NSNumber)?.intValue)
    }

    func testEnableWALPutsTheFileInWALModeWithFullSync() throws {
        let db = try RingDatabase(path: path("ring.db"))
        try db.enableWAL()
        // The -wal and -shm files are there before any write: Apple's SQLite lets only a read-write
        // connection make them, and a reader may read before the first write.
        for suffix in ["-wal", "-shm"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: path("ring.db") + suffix), suffix)
        }
        XCTAssertEqual(try db.connection.scalar("PRAGMA journal_mode")?.string, "wal")
        XCTAssertEqual(try db.connection.scalar("PRAGMA synchronous")?.int, 2, "FULL")
        // The mode stays in the file: the next connection opens in it.
        let next = try SQLiteConnection(path: path("ring.db"))
        XCTAssertEqual(try next.scalar("PRAGMA journal_mode")?.string, "wal")
    }

    func testEnableWALThrowsWhenTheModeCannotChange() throws {
        XCTAssertThrowsError(try RingDatabase.inMemory().enableWAL())
        let db = try RingDatabase(path: path("ring.db"))
        try db.connection.transaction {
            XCTAssertThrowsError(try db.enableWAL())
        }
        XCTAssertEqual(try db.connection.scalar("PRAGMA journal_mode")?.string, "delete")
    }

    func testAReaderReadsBeforeTheFirstWrite() throws {
        let writer = try RingDatabase(path: path("ring.db"))
        try writer.enableWAL()
        let reader = try RingDatabase.openConcurrentReader(path: path("ring.db"))
        XCTAssertEqual(try hrRows(reader), 0)
        try reader.connection.beginReadSnapshot()
        XCTAssertEqual(try hrRows(reader), 0)
        reader.connection.endReadSnapshot()
    }

    func testTheReaderSeesEachCommitAndRefusesWrites() throws {
        let writer = try RingDatabase(path: path("ring.db"))
        try writer.enableWAL()
        let reader = try RingDatabase.openConcurrentReader(path: path("ring.db"))
        XCTAssertTrue(reader.connection.isReadOnly)
        try addHR(writer, "2026-11-20T03:00", 58)
        XCTAssertEqual(try hrRows(reader), 1)
        XCTAssertThrowsError(try addHR(reader, "2026-11-20T03:05", 60))
        XCTAssertEqual(try hrRows(writer), 1)
        XCTAssertThrowsError(try RingDatabase.openConcurrentReader(path: path("missing.db")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path("missing.db")))
    }

    func testAHeldReaderSeesTheDataAsItWasUntilReleased() throws {
        let writer = try RingDatabase(path: path("ring.db"))
        try writer.enableWAL()
        try addHR(writer, "2026-11-20T03:00", 58)
        let reader = try RingDatabase.openConcurrentReader(path: path("ring.db"))
        try reader.connection.beginReadSnapshot()
        // Commits while the read is held, as a sync's do: none waits, none is seen.
        try addHR(writer, "2026-11-20T03:05", 59)
        try writer.upsertSleep([SleepSession(start: try XCTUnwrap(WallMinute(iso: "2026-11-19T23:00")),
                                             end: try XCTUnwrap(WallMinute(iso: "2026-11-20T06:30")),
                                             stages: [])])
        XCTAssertEqual(try hrRows(reader), 1)
        XCTAssertNil(try reader.sleepForDay(try XCTUnwrap(RingDay(iso: "2026-11-20"))))
        XCTAssertEqual(try hrRows(writer), 2)
        reader.connection.endReadSnapshot()
        XCTAssertFalse(reader.connection.inTransaction)
        XCTAssertEqual(try hrRows(reader), 2)
        XCTAssertNotNil(try reader.sleepForDay(try XCTUnwrap(RingDay(iso: "2026-11-20"))))
    }

    func testAReadSnapshotNeedsAReadOnlyConnectionWithNoTransactionOpen() throws {
        let writer = try RingDatabase(path: path("ring.db"))
        try writer.enableWAL()
        XCTAssertThrowsError(try writer.connection.beginReadSnapshot())
        XCTAssertFalse(writer.connection.inTransaction)
        let reader = try RingDatabase.openConcurrentReader(path: path("ring.db"))
        try reader.connection.beginReadSnapshot()
        XCTAssertThrowsError(try reader.connection.beginReadSnapshot())
        XCTAssertTrue(reader.connection.inTransaction)
        reader.connection.endReadSnapshot()
        reader.connection.endReadSnapshot()   // none open: nothing happens
        XCTAssertFalse(reader.connection.inTransaction)
    }

    func testACheckpointAfterTheHeldReadEmptiesTheWAL() throws {
        let writer = try RingDatabase(path: path("ring.db"))
        try writer.enableWAL()
        let reader = try RingDatabase.openConcurrentReader(path: path("ring.db"))
        // Three syncs, each committing only while the reader holds its read, as on the phone: the -wal
        // file keeps their frames.
        for (i, iso) in ["2026-11-20T03:00", "2026-11-20T03:05", "2026-11-20T03:10"].enumerated() {
            try reader.connection.beginReadSnapshot()
            try addHR(writer, iso, Double(58 + i))
            reader.connection.endReadSnapshot()
        }
        XCTAssertGreaterThan(try walBytes("ring.db"), 0)
        try writer.checkpointWAL()
        XCTAssertEqual(try walBytes("ring.db"), 0)
        // Every row is in the file, and the writer and the reader carry on.
        XCTAssertEqual(try hrRows(writer), 3)
        try addHR(writer, "2026-11-20T03:15", 61)
        XCTAssertEqual(try hrRows(reader), 4)
        // A checkpoint is only possible with no read held: while one is, it waits, then throws, and keeps
        // every frame.
        try writer.connection.setBusyTimeout(milliseconds: 50)
        try reader.connection.beginReadSnapshot()
        try addHR(writer, "2026-11-20T03:20", 62)
        XCTAssertThrowsError(try writer.checkpointWAL())
        reader.connection.endReadSnapshot()
        XCTAssertEqual(try hrRows(reader), 5)
        try writer.checkpointWAL()
        XCTAssertEqual(try walBytes("ring.db"), 0)
        XCTAssertEqual(try hrRows(writer), 5)
    }

    func testABackupOfADatabaseInWALModeIsAnOrdinaryFile() throws {
        let db = try BackupSnapshotTests.makePhoneDatabase(at: path("ring.db"))
        try db.enableWAL()
        try addHR(db, "2026-11-20T03:00", 58)   // a commit that is still only in the -wal file
        let copyPath = path("copy.db")
        let copy = try db.writeBackup(toPath: copyPath)
        XCTAssertGreaterThan(copy.bytes, 0)
        let header = try XCTUnwrap(FileManager.default.contents(atPath: copyPath))
        XCTAssertEqual([header[18], header[19]], [1, 1], "a rollback-journal file; WAL would be 2, 2")
        for suffix in ["-wal", "-shm", "-journal"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: copyPath + suffix), suffix)
        }
        // Every row is in the copy, the one only in the -wal file too, and it opens in its old mode.
        let opened = try SQLiteConnection(path: copyPath)
        XCTAssertEqual(try opened.scalar("PRAGMA journal_mode")?.string, "delete")
        XCTAssertEqual(try opened.scalar("SELECT value FROM samples WHERE kind='hr' AND ts='2026-11-20T03:00'")?.double, 58)
        XCTAssertEqual(try opened.scalar("SELECT count(*) FROM samples")?.int, try db.connection.scalar("SELECT count(*) FROM samples")?.int)
        // The phone's own database stays in WAL mode.
        XCTAssertEqual(try db.connection.scalar("PRAGMA journal_mode")?.string, "wal")
    }
}
