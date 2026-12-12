// RingStoreTests: PR 908 guarded GFS backup retention (7 daily / 4 weekly / 12 monthly / yearly forever),
// own-files-only guardrail, verify-before-prune, safety floor and graceful removal failure handling.
// Synthetic data in temporary directories only.
import Foundation
import XCTest
import RingTime
@testable import RingStore

final class GFSRetentionTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = try ImportFixtures.tempDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testThreeYearDailySimulationKeepsBoundedRestorePoints() throws {
        let start = try XCTUnwrap(RingDay(iso: "2024-01-01"))
        var days: [RingDay] = []
        var cur = start
        for _ in 0..<1095 {
            days.append(cur)
            cur = try XCTUnwrap(cur.adding(days: 1))
        }
        let kept = GFSRetention.keepDays(days)
        XCTAssertGreaterThanOrEqual(kept.count, 20)
        XCTAssertLessThanOrEqual(kept.count, 26)
        // Latest 7 days are always kept.
        for d in days.suffix(7) {
            XCTAssertTrue(kept.contains(d), d.iso)
        }
        // Every year has at least one checkpoint.
        XCTAssertEqual(Set(kept.map(\.year)), [2024, 2025, 2026])
        // At least 12 distinct calendar months kept.
        let months = Set(kept.map { "\($0.year)-\($0.month)" })
        XCTAssertGreaterThanOrEqual(months.count, 12)
    }

    func testClockJumpSafetyFloorNeverDropsBelowSeven() throws {
        let days = try ["2020-01-01", "2021-06-15", "2022-03-10", "2024-09-20",
                        "2025-11-01", "2026-11-18", "2035-01-01"].map { try XCTUnwrap(RingDay(iso: $0)) }
        XCTAssertEqual(GFSRetention.keepDays(days), Set(days))
    }

    func testPruneCandidatesSelectsOnlyOwnDownloadedCopiesOutsideGFS() throws {
        let folder = "folder-1"
        let start = try XCTUnwrap(RingDay(iso: "2026-10-01"))
        var listing: [ListedBackup] = [
            ListedBackup(name: PhoneBackupFolder.markerName, bytes: 90),
            ListedBackup(name: "photo.jpg", bytes: 1234),
            ListedBackup(name: ".ring-phone-2026-10-01.db.gz.tmp", bytes: 50),
            ListedBackup(name: ".ring-phone-2026-10-02.db.gz.icloud", bytes: nil),
            // Foreign copy (not in written) and wrong-size copy must never be pruned.
            ListedBackup(name: "ring-phone-2026-09-01.db.gz", bytes: 999),
            ListedBackup(name: "ring-phone-2026-09-02.db.gz", bytes: 500),
        ]
        var written: [WrittenCopy] = [
            // Wrong size (listed 500 vs written 501): treated as someone else's.
            WrittenCopy(folder: folder, day: "2026-09-02", bytes: 501),
            // Wrong folder number: never pruned here.
            WrittenCopy(folder: "folder-other", day: "2026-09-01", bytes: 999),
        ]
        var cur = start
        for i in 0..<20 {
            let name = PhoneBackupName(day: cur).fileName
            let size = Int64(1000 + i)
            listing.append(ListedBackup(name: name, bytes: size))
            written.append(WrittenCopy(folder: folder, day: cur.iso, bytes: size))
            cur = try XCTUnwrap(cur.adding(days: 1))
        }
        let newest = try XCTUnwrap(start.adding(days: 19))
        let candidates = PhoneBackupRetention.pruneCandidates(
            listing: listing, written: written, folder: folder, protectedDay: newest
        )
        XCTAssertFalse(candidates.isEmpty)
        for protected in [PhoneBackupFolder.markerName, "photo.jpg",
                          ".ring-phone-2026-10-01.db.gz.tmp", ".ring-phone-2026-10-02.db.gz.icloud",
                          "ring-phone-2026-09-01.db.gz", "ring-phone-2026-09-02.db.gz",
                          PhoneBackupName(day: newest).fileName] {
            XCTAssertFalse(candidates.contains(protected), protected)
        }
        // Remaining own copies stay >= 7.
        XCTAssertGreaterThanOrEqual(20 - candidates.count, 7)
    }

    func testSavePrunesOldOwnCopiesAfterVerifiedWriteAndToleratesRemoveFailure() throws {
        let folderURL = root.appendingPathComponent("Chosen", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let folder = DirectoryFolder(folderURL)
        try PhoneBackupFolder.markerData(owner: "me", folder: "f1")
            .write(to: folderURL.appendingPathComponent(PhoneBackupFolder.markerName))

        // Seed 20 older own copies plus an untouched foreign file.
        try Data("foreign".utf8).write(to: folderURL.appendingPathComponent("ring-phone-2026-09-01.db.gz"))
        let start = try XCTUnwrap(RingDay(iso: "2026-10-01"))
        var written: [WrittenCopy] = []
        var cur = start
        for i in 0..<20 {
            let name = PhoneBackupName(day: cur).fileName
            let payload = Data("old-backup-\(i)".utf8)
            try payload.write(to: folderURL.appendingPathComponent(name))
            written.append(WrittenCopy(folder: "f1", day: cur.iso, bytes: Int64(payload.count)))
            cur = try XCTUnwrap(cur.adding(days: 1))
        }

        let db = try BackupSnapshotTests.makePhoneDatabase(at: root.appendingPathComponent("ring.db").path)
        let snap = try db.writeBackup(toPath: root.appendingPathComponent("snap.db.gz").path)

        // If removeOwnBackup throws, the save itself still succeeds cleanly.
        folder.failRemove = true
        let day21 = try XCTUnwrap(start.adding(days: 20))
        let savedNoPrune = try PhoneBackupSave.save(
            snap, day: day21, into: folder, owner: "me", written: written, newFolder: "unused"
        ).get()
        XCTAssertEqual(savedNoPrune.pruned, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(PhoneBackupName(day: day21).fileName).path))

        // Now allow removal and save next day: old own copies outside GFS are pruned; foreign file stays.
        folder.failRemove = false
        try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-22T08:00")!, value: 66)])
        let snap2 = try db.writeBackup(toPath: root.appendingPathComponent("snap2.db.gz").path)
        let day22 = try XCTUnwrap(start.adding(days: 21))
        let saved = try PhoneBackupSave.save(
            snap2, day: day22, into: folder, owner: "me",
            written: written + [savedNoPrune.written], newFolder: "unused"
        ).get()
        XCTAssertFalse(saved.pruned.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folderURL.appendingPathComponent("ring-phone-2026-09-01.db.gz").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(PhoneBackupName(day: day22).fileName).path))
        for removed in saved.pruned {
            XCTAssertFalse(FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(removed).path))
        }
    }
}
