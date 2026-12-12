// RingScoresTests: PR 912 smooth activity balance, overnight Readiness guard, and 0-asleep Sleep guard.
import Foundation
import RingStore
import RingTime
import XCTest
@testable import RingScores

final class ScoringContinuityTests: XCTestCase {
    func testActivityBalanceIsContinuousAtBothEdges() throws {
        let day = try XCTUnwrap(RingDay(year: 2026, month: 11, day: 13))
        let emptyMetrics = DayMetrics(date: day)
        let base = Baseline(steps: 10_000)

        let justUnderLow = Scores.readinessScore(today: emptyMetrics, baseline: base, sleep: 90, previousSteps: 5_999)
        let atLow = Scores.readinessScore(today: emptyMetrics, baseline: base, sleep: 90, previousSteps: 6_000)
        XCTAssertEqual(atLow.part("activity_balance"), 100)
        XCTAssertEqual(justUnderLow.part("activity_balance"), 100)

        let atHigh = Scores.readinessScore(today: emptyMetrics, baseline: base, sleep: 90, previousSteps: 15_000)
        let justOverHigh = Scores.readinessScore(today: emptyMetrics, baseline: base, sleep: 90, previousSteps: 15_001)
        XCTAssertEqual(atHigh.part("activity_balance"), 100)
        XCTAssertEqual(justOverHigh.part("activity_balance"), 100)

        let lowHalf = Scores.readinessScore(today: emptyMetrics, baseline: base, sleep: 90, previousSteps: 3_000)
        let hiDouble = Scores.readinessScore(today: emptyMetrics, baseline: base, sleep: 90, previousSteps: 20_000)
        let hiTriple = Scores.readinessScore(today: emptyMetrics, baseline: base, sleep: 90, previousSteps: 35_000)
        XCTAssertEqual(lowHalf.part("activity_balance"), 82)
        XCTAssertEqual(hiDouble.part("activity_balance"), 70)
        XCTAssertEqual(hiTriple.part("activity_balance"), 0)
    }

    func testReadinessWithheldWhenOnlyActivityBalanceIsAvailable() throws {
        let day = try XCTUnwrap(RingDay(year: 2026, month: 11, day: 13))
        let emptyMetrics = DayMetrics(date: day)
        let base = Baseline(restingHR: 55, hrvNight: 50, tempNight: 36.2, steps: 10_000, nights: 14)

        let onlySteps = Scores.readinessScore(today: emptyMetrics, baseline: base, sleep: nil, previousSteps: 15_001)
        XCTAssertNil(onlySteps.score)
        XCTAssertTrue(onlySteps.parts.isEmpty)

        let withSleep = Scores.readinessScore(today: emptyMetrics, baseline: base, sleep: 84, previousSteps: 15_001)
        XCTAssertNotNil(withSleep.score)
        XCTAssertNotNil(withSleep.part("sleep"))
        XCTAssertNotNil(withSleep.part("activity_balance"))
    }

    func testSleepScoreReturnsEmptyWhenAsleepMinutesIsZero() throws {
        let start = try XCTUnwrap(WallMinute(iso: "2026-11-12T23:00"))
        let end = try XCTUnwrap(WallMinute(iso: "2026-11-13T07:00"))
        let unknownOnly = SleepRecord(start: start, end: end, stages: [
            SleepStage(start: start, stage: "stage_9", minutes: 480)
        ])
        XCTAssertEqual(Scores.sleepScore(unknownOnly), .empty)

        let awakeOnly = SleepRecord(start: start, end: end, stages: [
            SleepStage(start: start, stage: "awake", minutes: 480)
        ])
        XCTAssertEqual(Scores.sleepScore(awakeOnly), .empty)
    }
}
