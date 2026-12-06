// SleepBalance: sleep debt and regularity over 7 nights (docs/SCORES.md "Sleep debt and regularity").
// Expected values worked out by hand and with Python's statistics.pstdev. Synthetic data only.
import RingTime
import XCTest
@testable import RingScores

final class SleepBalanceTests: XCTestCase {
    private let day = RingDay(iso: "2026-11-17")!

    /// A night that ended on `back` days before `day`, going to bed at hour:minute (on the evening before,
    /// or on that day itself when the hour is before noon) and lasting `minutes`.
    private func night(_ back: Int, bed hour: Int, _ minute: Int, minutes: Int) -> (RingDay, SleepRecord) {
        let end = day.adding(days: -back)!
        let bedDay = hour < 12 ? end : end.adding(days: -1)!
        let start = WallMinute(day: bedDay, hour: hour, minute: minute)!
        return (end, SleepRecord(start: start, end: start.adding(minutes: minutes)!, stages: []))
    }

    private func balance(_ nights: [(RingDay, SleepRecord)]) -> SleepBalance {
        let byDay = Dictionary(nights, uniquingKeysWith: { a, _ in a })
        return SleepBalance.compute(day: day) { byDay[$0] }
    }

    func testSevenShortSteadyNightsWithTheDefaultNeed() {
        let b = balance((0..<7).map { night($0, bed: 23, 0, minutes: 420) })
        XCTAssertEqual(b.nights, 7)
        XCTAssertEqual(b.needMinutes, 480)
        XCTAssertFalse(b.needIsPersonal)
        XCTAssertEqual(b.debtMinutes, 420)          // 7 nights x 1 h short of 8 h
        XCTAssertEqual(b.debtBand, .high)       // 7 h is over 5 h
        XCTAssertEqual(b.regularity, 100)
        XCTAssertEqual(b.spreadMinutes, 0)
    }

    func testTooFewNightsGivesNoNumbers() {
        let b = balance((0..<3).map { night($0, bed: 23, 0, minutes: 420) })
        XCTAssertEqual(b.nights, 3)
        XCTAssertNil(b.debtMinutes)
        XCTAssertNil(b.regularity)
        XCTAssertNil(b.spreadMinutes)
        XCTAssertNil(b.debtBand)
    }

    func testPersonalNeedAndMidnightBedtimes() {
        var nights = (7..<17).map { night($0, bed: 23, 0, minutes: 450) }   // 10 earlier nights of 7h 30m
        nights += [night(0, bed: 23, 0, minutes: 450), night(1, bed: 23, 30, minutes: 400),
                   night(2, bed: 0, 30, minutes: 500), night(3, bed: 22, 30, minutes: 390),
                   night(4, bed: 23, 0, minutes: 450)]
        let b = balance(nights)
        XCTAssertEqual(b.nights, 5)
        XCTAssertTrue(b.needIsPersonal)
        XCTAssertEqual(b.needMinutes, 450)
        XCTAssertEqual(b.debtMinutes, 110)          // 50 + 60; the long night does not pay it back
        XCTAssertEqual(b.debtBand, .low)
        // Bedtimes from noon 660, 690, 750, 630, 660 (sd 40.69); wakes from 18:00 750, 730, 890, 660, 750
        // (sd 74.73); spread 57.71; regularity (90 - 57.71) / 75 * 100 = 43.05.
        XCTAssertEqual(b.spreadMinutes, 58)
        XCTAssertEqual(b.regularity, 43)
    }

    func testNeedIsKeptBetweenSevenAndNineHours() {
        var short = (7..<15).map { night($0, bed: 1, 0, minutes: 360) }
        short += (0..<4).map { night($0, bed: 23, 0, minutes: 480) }
        XCTAssertEqual(balance(short).needMinutes, 420)
        XCTAssertEqual(balance(short).debtMinutes, 0)
        XCTAssertEqual(balance(short).debtBand, SleepBalance.DebtBand.none)

        var long = (7..<15).map { night($0, bed: 21, 0, minutes: 600) }
        long += (0..<4).map { night($0, bed: 23, 0, minutes: 480) }
        XCTAssertEqual(balance(long).needMinutes, 540)
        XCTAssertEqual(balance(long).debtMinutes, 240)
    }

    /// The need comes from the nights in the 4 weeks before the last 7 days (7 to 34 days back), as the line
    /// under Sleep debt says: older nights, however many, do not count.
    func testTheNeedComesFromTheFourWeeksBeforeTheLastSevenDays() {
        let recent = (0..<7).map { night($0, bed: 23, 0, minutes: 480) }
        // Back after a break: 40 nights from 40 to 79 days back, none since until this week. The default need.
        let old = balance(recent + (40..<80).map { night($0, bed: 23, 0, minutes: 450) })
        XCTAssertFalse(old.needIsPersonal)
        XCTAssertEqual(old.needMinutes, 480)
        // 7 nights from 28 to 34 days back are enough; 6 of them and one 35 days back are not.
        let edge = balance(recent + (28..<35).map { night($0, bed: 23, 0, minutes: 450) })
        XCTAssertTrue(edge.needIsPersonal)
        XCTAssertEqual(edge.needMinutes, 450)
        XCTAssertFalse(balance(recent + (29..<36).map { night($0, bed: 23, 0, minutes: 450) }).needIsPersonal)
        // 7 nights from 7 to 13 days back are enough too (the last 7 days' own nights never count: see
        // testSevenShortSteadyNightsWithTheDefaultNeed).
        XCTAssertTrue(balance(recent + (7..<14).map { night($0, bed: 23, 0, minutes: 450) }).needIsPersonal)
    }

    func testShortRecordsAreLeftOut() {
        var nights = (0..<4).map { night($0, bed: 23, 0, minutes: 480) }
        nights.append(night(4, bed: 14, 0, minutes: 90))    // a 1h 30m record does not count as a night
        XCTAssertEqual(balance(nights).nights, 4)
    }

    func testHighDebtAndLooseTimes() {
        let nights = [night(0, bed: 21, 0, minutes: 300), night(1, bed: 2, 0, minutes: 300),
                      night(2, bed: 21, 0, minutes: 300), night(3, bed: 2, 0, minutes: 300)]
        let b = balance(nights)
        XCTAssertEqual(b.debtMinutes, 720)
        XCTAssertEqual(b.debtBand, .high)
        XCTAssertEqual(b.spreadMinutes, 150)        // bedtimes and wakes 5 h apart: sd 150 each
        XCTAssertEqual(b.regularity, 0)
    }

    func testClockMinutesWrapAtTheAnchor() {
        XCTAssertEqual(ClockMinutes.since(720, 720), 0)
        XCTAssertEqual(ClockMinutes.since(720, 23 * 60 + 30), 690)
        XCTAssertEqual(ClockMinutes.since(720, 30), 750)
        XCTAssertEqual(ClockMinutes.since(720, 719), 1439)
        XCTAssertEqual(ClockMinutes.since(1080, 7 * 60), 780)
    }
}
