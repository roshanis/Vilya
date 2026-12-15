// RingKitTests: extended 90-day and 365-day dashboardDays queries used by Trends (90d / 1y).
// Synthetic rows in an in-memory database only.
import Foundation
import XCTest
import RingScores
import RingStore
import RingTime
@testable import RingKit

final class ExtendedTrendsTests: XCTestCase {
    private let today = RingDay(iso: "2026-12-15")!

    private func populateSyntheticHistory(calendarSpan: Int, skipEvery: Int?) throws -> RingHistory {
        let history = try RingHistory.inMemory()
        let db = history.database
        var sleeps: [RingStore.SleepSession] = []
        var hrRows: [SeriesPoint] = []
        var hrvRows: [SeriesPoint] = []
        var tempRows: [SeriesPoint] = []
        var spo2Rows: [SeriesPoint] = []
        var stepRows: [SeriesPoint] = []

        for offset in stride(from: calendarSpan - 1, through: 0, by: -1) {
            if let skipEvery, offset > 0, offset % skipEvery == 0 {
                continue
            }
            let wakeDay = today.adding(days: -offset)!
            let midnight = wakeDay.midnight
            let bed = midnight.adding(minutes: -45)!
            let wake = midnight.adding(minutes: 420)!
            sleeps.append(RingStore.SleepSession(start: bed, end: wake, stages: [
                RingStore.SleepStage(start: bed, stage: "light", minutes: 255),
                RingStore.SleepStage(start: bed.adding(minutes: 255)!, stage: "deep", minutes: 95),
                RingStore.SleepStage(start: bed.adding(minutes: 350)!, stage: "rem", minutes: 100),
                RingStore.SleepStage(start: nil, stage: "awake", minutes: 15),
            ]))
            hrRows.append(SeriesPoint(ts: midnight.adding(minutes: 120)!, value: Double(52 + offset % 9)))
            hrRows.append(SeriesPoint(ts: midnight.adding(minutes: 240)!, value: Double(50 + offset % 7)))
            hrvRows.append(SeriesPoint(ts: midnight.adding(minutes: 180)!, value: Double(38 + offset % 11)))
            tempRows.append(SeriesPoint(ts: midnight.adding(minutes: 195)!, value: 36.3 + Double(offset % 4) * 0.1))
            spo2Rows.append(SeriesPoint(ts: midnight.adding(minutes: 210)!, value: Double(96 + offset % 3)))
            stepRows.append(SeriesPoint(ts: midnight.adding(minutes: 600)!, value: Double(4500 + (offset % 15) * 300)))
        }

        try db.upsertSleep(sleeps)
        try db.upsertSeries(kind: "hr", rows: hrRows)
        try db.upsertSeries(kind: "hrv", rows: hrvRows)
        try db.upsertSeries(kind: "temp", rows: tempRows)
        try db.upsertSeries(kind: "spo2", rows: spo2Rows)
        try db.upsertSeries(kind: "steps", rows: stepRows)
        return history
    }

    func testFullYearAndNinetyDayTrendsMatchSingleDayReads() throws {
        let history = try populateSyntheticHistory(calendarSpan: 410, skipEvery: nil)

        let defaultThirty = try history.dashboardDays(through: today)
        let ninety = try history.dashboardDays(through: today, count: 90)
        let year = try history.dashboardDays(through: today, count: 365)

        XCTAssertEqual(defaultThirty.count, 30)
        XCTAssertEqual(ninety.count, 90)
        XCTAssertEqual(year.count, 365)

        XCTAssertEqual(year.first?.date.iso, "2025-12-16")
        XCTAssertEqual(year.last?.date, today)
        XCTAssertEqual(Array(year.suffix(30)), defaultThirty)
        XCTAssertEqual(Array(year.suffix(90)), ninety)

        let isos = year.map(\.date.iso)
        XCTAssertEqual(isos, isos.sorted())
        XCTAssertEqual(Set(isos).count, 365)

        // Spot-check start, midpoint, and end against single-day dashboardDay(for:).
        for sample in [year[0], year[182], year[364]] {
            XCTAssertEqual(try history.dashboardDay(for: sample.date), sample, sample.date.iso)
        }
    }

    func testNinetyAndYearTrendsOmitMissingCalendarDaysInsideWindow() throws {
        // Skipping 1 day every 10 offsets leaves 28 of 30, 82 of 90, and 329 of 365 calendar days with data.
        let history = try populateSyntheticHistory(calendarSpan: 410, skipEvery: 10)

        let defaultThirty = try history.dashboardDays(through: today)
        let ninety = try history.dashboardDays(through: today, count: 90)
        let year = try history.dashboardDays(through: today, count: 365)

        XCTAssertEqual(defaultThirty.count, 28)
        XCTAssertEqual(ninety.count, 82)
        XCTAssertEqual(year.count, 329)

        XCTAssertEqual(Array(year.suffix(defaultThirty.count)), defaultThirty)
        XCTAssertEqual(Array(year.suffix(ninety.count)), ninety)
        XCTAssertFalse(year.map(\.date.iso).contains(today.adding(days: -10)!.iso))
    }

    func testExtendedTrendsWithFewerThanThirtyDaysReturnsOnlyRecordedDays() throws {
        let history = try populateSyntheticHistory(calendarSpan: 12, skipEvery: nil)
        let ninety = try history.dashboardDays(through: today, count: 90)
        let year = try history.dashboardDays(through: today, count: 365)

        XCTAssertEqual(ninety.count, 12)
        XCTAssertEqual(year.count, 12)
        XCTAssertEqual(ninety, year)
    }
}
