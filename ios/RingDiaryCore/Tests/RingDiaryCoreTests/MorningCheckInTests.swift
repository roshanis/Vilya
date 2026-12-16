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
        for d in 10...23 {
            let iso = String(format: "2026-11-%02d", d)
            if d < 18 {
                log.select(.good, on: iso)
                scores[iso] = 88 // aligns (Good >= 85): 8 of 14
            } else if d < 22 {
                log.select(.low, on: iso)
                scores[iso] = 64 // aligns (Poor < 70): 4 of 14 -> total 12 of 14
            } else {
                log.select(.low, on: iso)
                scores[iso] = 88 // disagrees (2 of 14)
            }
        }

        try MorningCheckInFile.save(log, to: file, was: .none)
        XCTAssertEqual(MorningCheckInFile.read(file), .log(log))

        let agreement = try XCTUnwrap(CheckInAgreement.evaluate(log: log, readinessByDay: scores))
        XCTAssertEqual(agreement.matchedDays, 12)
        XCTAssertEqual(agreement.totalPairedDays, 14)
        XCTAssertTrue(agreement.beatsChance)
        XCTAssertLessThan(agreement.expectedByChance, 10.0)
        XCTAssertEqual(agreement.summaryLine, "Readiness lined up with how you felt on 12 of 14 mornings.")
        XCTAssertFalse(agreement.summaryLine.lowercased().contains("accura"))
        XCTAssertFalse(agreement.summaryLine.lowercased().contains("shuffled"))
        XCTAssertFalse(agreement.summaryLine.contains("\u{2014}"))

        // Under 14 paired days returns nil
        XCTAssertNil(CheckInAgreement.evaluate(log: log, readinessByDay: ["2026-11-10": 88]))

        // Corrupt file bytes are preserved in .damaged copy on next save
        let bad = Data("corrupt".utf8)
        try bad.write(to: file)
        let damaged = MorningCheckInFile.read(file)
        XCTAssertEqual(damaged, .damaged(bad))
        try MorningCheckInFile.save(MorningCheckInLog(), to: file, was: damaged)
        XCTAssertEqual(try Data(contentsOf: MorningCheckInFile.damagedCopyURL(for: file)), bad)
    }

    func testBandsAreNonOverlappingAndMatchReadinessCutoffs() {
        // Poor < 70, Okay 70...84, Good/Great >= 85: no Readiness score aligns with two distinct bands.
        for score in 0...100 {
            let matches = [
                MorningFeeling.low.aligns(with: score),
                MorningFeeling.okay.aligns(with: score),
                MorningFeeling.good.aligns(with: score),
            ].filter { $0 }.count
            XCTAssertEqual(matches, 1, "Score \(score) matched \(matches) bands")
            XCTAssertEqual(MorningFeeling.good.aligns(with: score), MorningFeeling.great.aligns(with: score))
        }
        // A Fair score (76) aligns only with Okay, never Good.
        XCTAssertTrue(MorningFeeling.okay.aligns(with: 76))
        XCTAssertFalse(MorningFeeling.good.aligns(with: 76))
        XCTAssertFalse(MorningFeeling.low.aligns(with: 76))
    }

    func testConstantOkayTappingDoesNotBeatChance() throws {
        var log = MorningCheckInLog()
        var scores: [String: Int] = [:]
        for d in 1...14 {
            let iso = String(format: "2026-11-%02d", d)
            log.select(.okay, on: iso)
            scores[iso] = d <= 10 ? 78 : 88
        }
        let agreement = try XCTUnwrap(CheckInAgreement.evaluate(log: log, readinessByDay: scores))
        XCTAssertEqual(agreement.matchedDays, 10)
        XCTAssertEqual(agreement.expectedByChance, 10.0, accuracy: 0.001)
        XCTAssertFalse(agreement.beatsChance)
        XCTAssertTrue(agreement.summaryLine.contains("one band"), agreement.summaryLine)
        XCTAssertFalse(agreement.summaryLine.lowercased().contains("shuffled"))
        XCTAssertFalse(agreement.summaryLine.contains("\u{2014}"))
    }

    func testUncorrelatedAnswersAroundChanceSayCouldBeChance() throws {
        var log = MorningCheckInLog()
        var scores: [String: Int] = [:]
        // 7 Fair scores + 7 Good scores; alternating Okay/Good so matches stay near chance (6 vs 7.0 expected).
        for d in 1...14 {
            let iso = String(format: "2026-11-%02d", d)
            log.select(d % 2 == 0 ? .okay : .good, on: iso)
            scores[iso] = d <= 7 ? 76 : 88
        }
        let agreement = try XCTUnwrap(CheckInAgreement.evaluate(log: log, readinessByDay: scores))
        XCTAssertEqual(agreement.matchedDays, 6)
        XCTAssertEqual(agreement.expectedByChance, 7.0, accuracy: 0.001)
        XCTAssertFalse(agreement.beatsChance)
        XCTAssertTrue(agreement.summaryLine.contains("This could be chance"), agreement.summaryLine)
        XCTAssertFalse(agreement.summaryLine.lowercased().contains("shuffled"), agreement.summaryLine)
        XCTAssertFalse(agreement.summaryLine.contains("\u{2014}"), agreement.summaryLine)
    }

    func testReversedCheckInsAreBelowChanceAndNeverCalledCloseOrSame() throws {
        // Codex reversed case: 7 Low ("Poor") mornings paired with Readiness 90,
        // and 7 Great mornings paired with Readiness 45 -> 0 of 14 matched (expected 7.0).
        var log = MorningCheckInLog()
        var scores: [String: Int] = [:]
        for d in 1...14 {
            let iso = String(format: "2026-11-%02d", d)
            if d <= 7 {
                log.select(.low, on: iso)
                scores[iso] = 90
            } else {
                log.select(.great, on: iso)
                scores[iso] = 45
            }
        }
        let agreement = try XCTUnwrap(CheckInAgreement.evaluate(log: log, readinessByDay: scores))
        XCTAssertEqual(agreement.matchedDays, 0)
        XCTAssertEqual(agreement.totalPairedDays, 14)
        XCTAssertEqual(agreement.expectedByChance, 7.0, accuracy: 0.001)
        XCTAssertFalse(agreement.beatsChance)
        XCTAssertTrue(agreement.summaryLine.contains("0 of 14 mornings"), agreement.summaryLine)
        XCTAssertTrue(agreement.summaryLine.contains("fewer than chance alone"), agreement.summaryLine)
        XCTAssertTrue(agreement.summaryLine.contains("went the other way"), agreement.summaryLine)
        XCTAssertFalse(agreement.summaryLine.lowercased().contains("about the same"), agreement.summaryLine)
        XCTAssertFalse(agreement.summaryLine.lowercased().contains("close"), agreement.summaryLine)
        XCTAssertFalse(agreement.summaryLine.lowercased().contains("shuffled"), agreement.summaryLine)
        XCTAssertFalse(agreement.summaryLine.contains("\u{2014}"), agreement.summaryLine)
    }

    func testPoorIsTheLowestFace() {
        XCTAssertEqual(MorningFeeling.allCases.map(\.label), ["Poor", "Okay", "Good", "Great"])
    }
}
