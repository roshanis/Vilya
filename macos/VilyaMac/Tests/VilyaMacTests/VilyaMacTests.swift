// VilyaMacTests: tests for the native macOS companion core (demo mode, read-only iPhone backup
// folder loading, live folder watching, Daily Tags persistence, Weekly Review, Doctor Report export,
// and zero-network / zero-Bluetooth invariants). Synthetic data only.
import Foundation
import RingDiaryCore
import RingKit
import RingReport
import RingTime
import VilyaCLICore
import VilyaMacCore
import XCTest

@MainActor
final class VilyaMacTests: XCTestCase {
    private var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vilya-mac-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testDemoModeLoadsScoresWeeklyReviewBatteryAndDrift() {
        let store = MacDashboardStore(tagsDirectory: tmpDir)
        XCTAssertEqual(store.days.count, 35)
        XCTAssertNotNil(store.latestDay?.dashboard.scores.readiness.score)
        XCTAssertNotEqual(store.menuBarScoreText, "–")
        XCTAssertNotNil(store.battery?.projection.ratePercentPerHour)
        XCTAssertNotNil(store.weekReview)
        XCTAssertTrue(store.weekReview?.enoughDays ?? false)
        XCTAssertNil(store.latestDay?.dashboard.drift)

        store.loadDemo(includeDrift: true)
        XCTAssertEqual(store.latestDay?.dashboard.drift?.nights, 3)
    }

    func testDailyTagsTogglePersistsAcrossStoreReopen() {
        let store1 = MacDashboardStore(tagsDirectory: tmpDir)
        let day = store1.days.last!.id
        store1.toggleTag(.lateMeal, on: day)
        store1.toggleTag(.lateCaffeine, on: day)
        XCTAssertEqual(store1.tagLog.tags(on: day), [.lateMeal, .lateCaffeine])

        // Re-open a fresh store pointing at the same tags folder: tags persist cleanly
        let store2 = MacDashboardStore(tagsDirectory: tmpDir)
        XCTAssertEqual(store2.tagLog.tags(on: day), [.lateMeal, .lateCaffeine])
    }

    func testLoadsGzippedIPhoneBackupFolderAndExportsDoctorReport() throws {
        let backupsDir = tmpDir.appendingPathComponent("iphone-backups", isDirectory: true)
        try FileManager.default.createDirectory(at: backupsDir, withIntermediateDirectories: true)

        let rawDB = tmpDir.appendingPathComponent("source.db").path
        try SyntheticRingData.writeDatabase(toPath: rawDB, days: 35, endDay: RingDay(iso: "2026-12-14")!)
        let history = try RingHistory(path: rawDB)
        let bakPath = backupsDir.appendingPathComponent("ring-phone-2026-12-14.db.gz").path
        _ = try history.writeBackup(toPath: bakPath)

        let store = MacDashboardStore(tagsDirectory: tmpDir)
        store.loadPath(backupsDir)
        XCTAssertNil(store.statusError)
        XCTAssertEqual(store.resolvedFileName, "ring-phone-2026-12-14.db.gz")
        XCTAssertEqual(store.days.count, 35)

        let exportDir = tmpDir.appendingPathComponent("exports", isDirectory: true)
        let files = try store.exportDoctorReport(to: exportDir, length: .days30, label: nil)
        XCTAssertEqual(files.count, 4)
        for f in files {
            XCTAssertTrue(FileManager.default.fileExists(atPath: f.path), f.lastPathComponent)
        }
    }

    func testFolderWatcherDetectsNewFile() throws {
        let watchDir = tmpDir.appendingPathComponent("watched", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)

        let watcher = FolderWatcher(debounceSeconds: 0.05)
        let exp = expectation(description: "folder change detected")
        watcher.watch(watchDir) {
            exp.fulfill()
        }
        try Data("new-backup".utf8).write(to: watchDir.appendingPathComponent("ring-phone-2026-12-15.db.gz"))
        wait(for: [exp], timeout: 2.0)
        watcher.stop()
    }

    func testVilyaMacHasNoNetworkOrBluetoothImports() throws {
        let pkgRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sources = pkgRoot.appendingPathComponent("Sources")
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        let banned = ["URLSession", "import CoreBluetooth", "import Network", "RingSync"]
        var checked = 0
        for case let file as URL in enumerator where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for token in banned {
                XCTAssertFalse(text.contains(token), "\(file.lastPathComponent) contains forbidden token \(token)")
            }
            checked += 1
        }
        XCTAssertGreaterThanOrEqual(checked, 4)
    }
}
