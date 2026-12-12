import Foundation
import XCTest
@testable import RingDiaryCore

final class MorningCheckInTests: XCTestCase {
    func testCheckInLogTogglePersistenceAndAgreement() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent(MorningCheckInFile.name)
        var log = MorningCheckInLog()
        log.select(.good, on: "2026-11-10")
        XCTAssertEqual(log.feeling(on: "2026-11-10"), .good)
        // Re-tapping clears the selection
        log.select(.good, on: "2026-11-10")
        XCTAssertNil(log.feeling(on: "2026-11-10"))

        var scores: [String: Int] = [:]
        for d in 10...19 {
            let iso = String(format: "2026-11-%02d", d)
            if d < 18 {
                log.select(.good, on: iso)
                scores[iso] = 84 // aligns (8 of 10)
            } else {
                log.select(.low, on: iso)
                scores[iso] = 86 // disagrees (2 of 10)
            }
        }

        try MorningCheckInFile.save(log, to: file, was: .none)
        XCTAssertEqual(MorningCheckInFile.read(file), .log(log))

        let agreement = try XCTUnwrap(CheckInAgreement.evaluate(log: log, readinessByDay: scores))
        XCTAssertEqual(agreement.matchedDays, 8)
        XCTAssertEqual(agreement.totalPairedDays, 10)
        XCTAssertEqual(agreement.summaryLine, "Your Readiness lined up with how you felt on 8 of 10 mornings.")
        XCTAssertFalse(agreement.summaryLine.lowercased().contains("accura"))
        XCTAssertFalse(agreement.summaryLine.contains("\u{2014}"))

        // Under 7 paired days returns nil
        XCTAssertNil(CheckInAgreement.evaluate(log: log, readinessByDay: ["2026-11-10": 84]))

        // Corrupt file bytes are preserved in .damaged copy on next save
        let bad = Data("corrupt".utf8)
        try bad.write(to: file)
        let damaged = MorningCheckInFile.read(file)
        XCTAssertEqual(damaged, .damaged(bad))
        try MorningCheckInFile.save(MorningCheckInLog(), to: file, was: damaged)
        XCTAssertEqual(try Data(contentsOf: MorningCheckInFile.damagedCopyURL(for: file)), bad)
    }

    func testSupportSanitizerRedactsAllPrivateIdentifiers() {
        let dirty = "Synced " + "R0" + "9_1A2B"
            + " at AA:BB:CC:DD:EE:FF uuid 12345678-1234-1234-1234-1234567890AB"
            + " by user@example.com from " + "/Us" + "ers/alice/ring.db"
        let clean = SupportSanitizer.sanitize(dirty)
        XCTAssertFalse(clean.contains("1A2B"), clean)
        XCTAssertFalse(clean.contains("AA:BB:CC"), clean)
        XCTAssertFalse(clean.contains("12345678-1234"), clean)
        XCTAssertFalse(clean.contains("user@example.com"), clean)
        XCTAssertFalse(clean.contains("alice"), clean)

        let snap = SupportSnapshot(
            appVersion: "1.0",
            hasPairedRing: true,
            loggingConfirmed: true,
            databaseSizeKB: 1240,
            backupsEnabled: false,
            appleHealthEnabled: false,
            daysWithData: 30,
            lastSyncState: dirty
        )
        let report = snap.sanitizedReport
        XCTAssertTrue(report.contains("Vilya Anonymous Support Summary"))
        XCTAssertTrue(report.contains("Database size: 1240 KB"))
        XCTAssertFalse(report.contains("1A2B"))
        XCTAssertFalse(report.contains("alice"))

        let privacy = PrivacyStatusSummary.statement(backupsOn: false, healthOn: false)
        XCTAssertEqual(privacy, "Your data stays on this iPhone. Internet access is off. Phone backups are off. Apple Health export is off.")
    }
}
