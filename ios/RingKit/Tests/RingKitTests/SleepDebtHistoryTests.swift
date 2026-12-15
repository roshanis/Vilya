// RingKitTests: end-to-end SQLite test for RingHistory.sleepDebtProfile(for:customNeedMinutes:).
import Foundation
import XCTest
import RingKit
import RingScores
import RingStore
import RingTime

final class SleepDebtHistoryTests: XCTestCase {
    func testSleepDebtProfileReadsFromSQLiteHistoryWithBulkPreload() throws {
        let history = try RingHistory.inMemory()
        let db = history.database
        let endDay = RingDay(iso: "2026-11-30")!

        // Populate 40 days of 8h baseline, followed by 14 days of 7h sleep + HR/HRV/steps.
        try db.connection.transaction {
            for back in (0..<54).reversed() {
                let d = endDay.adding(days: -back)!
                let short = back < 14
                let len = short ? 420 : 480
                let bed = d.midnight.adding(minutes: -60)!
                let wake = bed.adding(minutes: len)!
                _ = try db.upsertSleep([RingStore.SleepSession(start: bed, end: wake, stages: [
                    RingStore.SleepStage(start: bed, stage: "light", minutes: len)
                ])])
                let hrBase = short ? 58.0 : 54.0
                let hrRows = (0..<6).map { h in
                    SeriesPoint(ts: bed.adding(minutes: h * 60 + 30)!, value: hrBase + Double(h == 3 ? 0 : 4))
                }
                let hrvRows = (0..<5).map { h in
                    SeriesPoint(ts: bed.adding(minutes: h * 60 + 20)!, value: short ? 40.0 : 50.0)
                }
                let stepRows = (8..<22).map { h in
                    SeriesPoint(ts: d.midnight.adding(minutes: h * 60)!, value: 600)
                }
                _ = try db.upsertSeries(kind: "hr", rows: hrRows)
                _ = try db.upsertSeries(kind: "hrv", rows: hrvRows)
                _ = try db.upsertSeries(kind: "steps", rows: stepRows)
            }
        }

        let profile = try history.sleepDebtProfile(for: endDay)
        XCTAssertEqual(profile.recordedNights, 14)
        XCTAssertEqual(profile.coverage, .good)
        XCTAssertEqual(profile.need.needMinutes, 480)
        // 7 nights x 60m (1.0x = 420m) + 7 nights x 60m (0.5x = 210m) = 630m total.
        XCTAssertEqual(profile.acuteMinutes, 420)
        XCTAssertEqual(profile.chronicMinutes, 210)
        XCTAssertEqual(profile.totalDebtMinutes, 630)
        XCTAssertEqual(profile.ledger.count, 14)
        XCTAssertNotNil(profile.circadian.l5MidpointMinute)
        XCTAssertNotNil(profile.circadian.hrNadirMidpointMinute)
        XCTAssertNotNil(profile.sleepGate)
        XCTAssertLessThanOrEqual(profile.sleepGate?.advanceMinutes ?? 99, SleepDebtModel.maxSafeAdvanceMinutes)

        // Manual override to 7h clears the debt without touching the automatic estimate.
        let manual = try history.sleepDebtProfile(for: endDay, customNeedMinutes: 420)
        XCTAssertEqual(manual.need.source, .manualOverride)
        XCTAssertEqual(manual.need.automaticNeedMinutes, 480)
        XCTAssertEqual(manual.totalDebtMinutes, 0)
    }

    func testFiveNoonStepDaysWithZeroSleepHRAndHRVStayInsufficientWithoutBodyClock() throws {
        let history = try RingHistory.inMemory()
        let db = history.database
        let endDay = RingDay(iso: "2026-11-30")!

        try db.connection.transaction {
            for back in 0..<5 {
                let d = endDay.adding(days: -back)!
                _ = try db.upsertSeries(kind: "steps", rows: [
                    SeriesPoint(ts: d.midnight.adding(minutes: 12 * 60)!, value: 500)
                ])
            }
        }

        let profile = try history.sleepDebtProfile(for: endDay)
        XCTAssertEqual(profile.recordedNights, 0)
        XCTAssertEqual(profile.coverage, .insufficient)
        XCTAssertNil(profile.totalDebtMinutes)
        XCTAssertNil(profile.circadian.l5MidpointMinute)
        XCTAssertNil(profile.circadian.biologicalMidpointMinute)
        XCTAssertNil(profile.sleepGate)
    }

    func testSleepDebtProfileReusesRobustRHRAndRequiresFourValidSamplesOnUsableNightsForNadir() throws {
        let history = try RingHistory.inMemory()
        let db = history.database
        let endDay = RingDay(iso: "2026-11-30")!

        try db.connection.transaction {
            for back in 0..<6 {
                let d = endDay.adding(days: -back)!
                let bed = d.midnight.adding(minutes: -60)!
                let wake = bed.adding(minutes: 450)!
                _ = try db.upsertSleep([RingStore.SleepSession(start: bed, end: wake, stages: [
                    RingStore.SleepStage(start: bed, stage: "light", minutes: 450)
                ])])
                // Only 3 HR samples (< 4): robustRestingHR still computes median-of-lowest-3 (52 bpm,
                // ignoring a single 22 bpm loose-fit dropout), while hrNadirMinute stays nil because < 4 valid samples.
                _ = try db.upsertSeries(kind: "hr", rows: [
                    SeriesPoint(ts: bed.adding(minutes: 30)!, value: 22),
                    SeriesPoint(ts: bed.adding(minutes: 90)!, value: 52),
                    SeriesPoint(ts: bed.adding(minutes: 150)!, value: 56),
                ])
            }
        }

        let dayMetrics = try history.metrics(for: endDay)
        XCTAssertEqual(dayMetrics.restingHR, 52.0)

        let profile = try history.sleepDebtProfile(for: endDay)
        XCTAssertEqual(profile.recordedNights, 6)
        XCTAssertNil(profile.circadian.hrNadirMidpointMinute)
        XCTAssertEqual(profile.circadian.anchorSource, .sleepMidpoint)
    }
}
