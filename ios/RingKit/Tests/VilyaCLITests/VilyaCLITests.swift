// VilyaCLITests: end-to-end tests for the local Swift CLI (demo, summary, nights, backup,
// reparse, import, report, and read-only folder discovery). Synthetic data only.
import Foundation
import RingKit
import RingStore
import RingTime
import VilyaCLICore
import XCTest

final class VilyaCLITests: XCTestCase {
    private var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vilya-cli-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testHelpAndVersionAndUnknownCommand() {
        let help = VilyaCLIApp.run(arguments: ["vilya-cli", "help"])
        XCTAssertEqual(help.exitCode, 0)
        XCTAssertTrue(help.stdout.contains("vilya-cli"))

        let ver = VilyaCLIApp.run(arguments: ["vilya-cli", "--version"])
        XCTAssertEqual(ver.exitCode, 0)
        XCTAssertTrue(ver.stdout.contains(VilyaCLIApp.version))

        let bad = VilyaCLIApp.run(arguments: ["vilya-cli", "bogus"])
        XCTAssertEqual(bad.exitCode, 2)
        XCTAssertTrue(bad.stderr.contains("Unknown command"))
    }

    func testDemoTextJSONAndDrift() throws {
        let text = VilyaCLIApp.run(arguments: ["vilya-cli", "demo", "--days", "35"])
        XCTAssertEqual(text.exitCode, 0)
        XCTAssertTrue(text.stdout.contains("Readiness"))
        XCTAssertTrue(text.stdout.contains("Sleep"))
        XCTAssertTrue(text.stdout.contains("Activity"))

        let jsonRes = VilyaCLIApp.run(arguments: ["vilya-cli", "demo", "--days", "35", "--drift", "--json"])
        XCTAssertEqual(jsonRes.exitCode, 0)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(jsonRes.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(obj["date"] as? String, "2026-12-14")
        XCTAssertNotNil(obj["readiness"] as? Int)
        XCTAssertNotNil(obj["sleep"] as? Int)
        XCTAssertNotNil(obj["activity"] as? Int)
        XCTAssertEqual(obj["driftNights"] as? Int, 3)
    }

    func testWriteDBSummaryNightsBackupImportAndFolderDiscovery() throws {
        let dbPath = tmpDir.appendingPathComponent("ring.db").path
        let writeRes = VilyaCLIApp.run(arguments: ["vilya-cli", "demo", "--days", "35", "--write-db", dbPath])
        XCTAssertEqual(writeRes.exitCode, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbPath))

        // Summary from --db
        let sumRes = VilyaCLIApp.run(arguments: ["vilya-cli", "summary", "--db", dbPath])
        XCTAssertEqual(sumRes.exitCode, 0)
        XCTAssertTrue(sumRes.stdout.contains("2026-12-14"))

        // Nights table
        let nightsRes = VilyaCLIApp.run(arguments: ["vilya-cli", "nights", "--db", dbPath, "--days", "7"])
        XCTAssertEqual(nightsRes.exitCode, 0)
        XCTAssertEqual(nightsRes.stdout.split(separator: "\n").count, 8) // header + 7 nights

        // Verified gzipped backup + folder auto-discovery
        let backupsDir = tmpDir.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: backupsDir, withIntermediateDirectories: true)
        let bakPath = backupsDir.appendingPathComponent("ring-phone-2026-12-14.db.gz").path
        let bakRes = VilyaCLIApp.run(arguments: ["vilya-cli", "backup", "--db", dbPath, "--out", bakPath])
        XCTAssertEqual(bakRes.exitCode, 0, bakRes.stderr)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bakPath))

        // Summary reading gzipped backup directly via --backups folder
        let fromFolder = VilyaCLIApp.run(arguments: ["vilya-cli", "summary", "--backups", backupsDir.path, "--json"])
        XCTAssertEqual(fromFolder.exitCode, 0, fromFolder.stderr)
        XCTAssertTrue(fromFolder.stdout.contains("ring-phone-2026-12-14.db.gz"))

        // Add-only import into a fresh DB + idempotency on second import
        let dstPath = tmpDir.appendingPathComponent("imported.db").path
        let imp1 = VilyaCLIApp.run(arguments: ["vilya-cli", "import", "--db", dstPath, "--from", bakPath])
        XCTAssertEqual(imp1.exitCode, 0, imp1.stderr)
        XCTAssertTrue(imp1.stdout.contains("Imported"))
        let imp2 = VilyaCLIApp.run(arguments: ["vilya-cli", "import", "--db", dstPath, "--from", bakPath])
        XCTAssertEqual(imp2.exitCode, 0, imp2.stderr)
        XCTAssertTrue(imp2.stdout.contains("already imported"))

        // Doctor report PDF + FHIR + CSV + JSON
        let reportDir = tmpDir.appendingPathComponent("report", isDirectory: true)
        let repRes = VilyaCLIApp.run(arguments: [
            "vilya-cli", "report", "--backups", backupsDir.path, "--out-dir", reportDir.path, "--days", "30",
        ])
        XCTAssertEqual(repRes.exitCode, 0, repRes.stderr)
        let files = try FileManager.default.contentsOfDirectory(atPath: reportDir.path)
        XCTAssertTrue(files.contains { $0.hasSuffix(".pdf") })
        XCTAssertTrue(files.contains { $0.hasSuffix(".fhir.json") })
        XCTAssertTrue(files.contains { $0.hasSuffix(".csv") })
        XCTAssertTrue(files.contains { $0.hasSuffix(".json") && !$0.hasSuffix(".fhir.json") })

        // Reparse succeeds cleanly
        let rep = VilyaCLIApp.run(arguments: ["vilya-cli", "reparse", "--db", dbPath])
        XCTAssertEqual(rep.exitCode, 0, rep.stderr)
    }
}
