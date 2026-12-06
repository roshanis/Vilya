// RingKitTests: the bulk reads behind the dashboard, a day's page and the Today summary
// (`MetricsReader.preload` and `RingDatabase.sleepSessions`) give exactly what the one-day reads give.
// Synthetic rows in an in-memory database only.
import Foundation
import XCTest
import RingScores
import RingStore
import RingTime
@testable import RingKit

final class BulkReadTests: XCTestCase {
    private let today = RingDay(iso: "2026-11-20")!

    private func day(_ iso: String) -> RingDay { RingDay(iso: iso)! }
    private func minute(_ iso: String) -> WallMinute { WallMinute(iso: iso)! }

    /// Twelve nights (2026-11-09 to 11-20), each ending later and starting earlier than the one after it,
    /// with heart rate every 30 minutes, night-time HRV, temperature and SpO2, and hourly steps; plus the
    /// cases where a bulk read could differ from the one-day reads:
    /// - 11-11 has no night, only two naps of equal length, stored in the opposite order to their times;
    /// - 11-15's longest session has times that do not read as minutes (so that day has no night);
    /// - readings with seconds just after midnight and at the last second of a day;
    /// - readings on a window's end, which the one-day reads leave out of that window and a slice that
    ///   took its end in would count: a heart rate below every other and an HRV reading at 11-20's wake
    ///   time (07:00), a heart rate with seconds just after it, and steps at 11-18 00:00 (the end of
    ///   11-17's day).
    private func makeHistory() throws -> RingHistory {
        let history = try RingHistory.inMemory()
        let db = history.database
        for offset in 0..<12 {
            let wakeDay = today.adding(days: -offset)!
            let midnight = wakeDay.midnight
            if wakeDay != day("2026-11-11") {
                let bed = midnight.adding(minutes: -60 - 7 * offset)!
                let wake = midnight.adding(minutes: 7 * 60 + 3 * offset)!
                try db.upsertSleep([RingStore.SleepSession(start: bed, end: wake, stages: [
                    RingStore.SleepStage(start: bed, stage: "light", minutes: 240),
                    RingStore.SleepStage(start: bed.adding(minutes: 240)!, stage: "deep", minutes: 90),
                    RingStore.SleepStage(start: bed.adding(minutes: 330)!, stage: "rem", minutes: 60),
                    RingStore.SleepStage(start: nil, stage: "awake", minutes: 10),
                ])])
            }
            try db.upsertSeries(kind: "hr", rows: (0..<48).map {
                SeriesPoint(ts: midnight.adding(minutes: 30 * $0)!, value: Double(52 + ($0 * 7 + offset) % 31))
            })
            try db.upsertSeries(kind: "hrv", rows: (0..<6).map {
                SeriesPoint(ts: midnight.adding(minutes: 60 * $0)!, value: Double(35 + ($0 + offset) % 12))
            })
            try db.upsertSeries(kind: "temp", rows: (0..<6).map {
                SeriesPoint(ts: midnight.adding(minutes: 60 * $0 + 15)!, value: 36.2 + Double(($0 + offset) % 5) / 10)
            })
            try db.upsertSeries(kind: "spo2", rows: (0..<6).map {
                SeriesPoint(ts: midnight.adding(minutes: 60 * $0 + 20)!, value: Double(94 + ($0 + offset) % 5))
            })
            try db.upsertSeries(kind: "steps", rows: (7..<22).map {
                SeriesPoint(ts: midnight.adding(minutes: 60 * $0)!, value: Double(200 + 37 * (($0 + offset) % 9)))
            })
            for (ts, value) in [("\(wakeDay.iso)T00:00:30", 61.0), ("\(wakeDay.iso)T23:59:59", 64.0)] {
                try db.connection.execute("INSERT OR REPLACE INTO samples VALUES (?,?,?)",
                                          [.text("hr"), .text(ts), .real(value)])
            }
        }
        // 11-11: two 30-minute naps, the later one stored first.
        for (start, end) in [("2026-11-11T15:00", "2026-11-11T15:30"), ("2026-11-11T13:00", "2026-11-11T13:30")] {
            try db.upsertSleep([RingStore.SleepSession(start: minute(start), end: minute(end), stages: [
                RingStore.SleepStage(start: minute(start), stage: "light", minutes: 30),
            ])])
        }
        // 11-15: the longest session's times are not minutes (a space for the "T").
        try db.connection.execute("INSERT INTO sleep_sessions (start, end, wake_day) VALUES (?,?,?)",
                                  [.text("2026-11-14 20:00"), .text("2026-11-15 09:30"), .text("2026-11-15")])
        // On a window's end.
        try db.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: minute("2026-11-20T07:00"), value: 40)])
        try db.upsertSeries(kind: "hrv", rows: [SeriesPoint(ts: minute("2026-11-20T07:00"), value: 90)])
        try db.upsertSeries(kind: "steps", rows: [SeriesPoint(ts: minute("2026-11-18T00:00"), value: 5000)])
        try db.connection.execute("INSERT OR REPLACE INTO samples VALUES (?,?,?)",
                                  [.text("hr"), .text("2026-11-20T07:00:30"), .real(41)])
        return history
    }

    private func days(_ first: String, through last: String) -> [RingDay] {
        var out: [RingDay] = []
        var d = day(first)
        while d <= day(last) {
            out.append(d)
            d = d.adding(days: 1)!
        }
        return out
    }

    func testTheFixtureHasTheCasesItPromises() throws {
        let db = try makeHistory().database
        let naps = try XCTUnwrap(db.sleepForDay(day("2026-11-11")))
        XCTAssertEqual(naps.start, minute("2026-11-11T15:00"), "of equal lengths, the one stored first")
        XCTAssertNil(try db.sleepForDay(day("2026-11-15")), "the longest session's times do not read")
        XCTAssertNotNil(try db.sleepForDay(day("2026-11-14")))
        // The readings on a window's end are stored, and the one-day reads leave them out of the window
        // that ends there.
        let night = try XCTUnwrap(db.sleepForDay(day("2026-11-20")))
        XCTAssertEqual(night.end, minute("2026-11-20T07:00"))
        XCTAssertEqual(try db.series(kind: "hr", start: minute("2026-11-20T07:00"), end: minute("2026-11-20T07:01"))
            .map(\.value), [40, 41])
        XCTAssertEqual(try db.series(kind: "hr", start: night.start, end: night.end).map(\.value).min(), 52)
        XCTAssertFalse(try db.series(kind: "hrv", start: night.start, end: night.end).contains { $0.value == 90 })
        XCTAssertFalse(try db.series(kind: "steps", start: minute("2026-11-17T00:00"), end: minute("2026-11-18T00:00"))
            .contains { $0.value == 5000 })
    }

    func testSleepSessionsGiveWhatSleepForDayGives() throws {
        let db = try makeHistory().database
        let bulk = try db.sleepSessions(from: day("2026-11-01"), to: day("2026-11-20"))
        for d in days("2026-11-01", through: "2026-11-20") {
            XCTAssertEqual(bulk[d], try db.sleepForDay(d), d.iso)
        }
        XCTAssertNil(bulk[day("2026-11-15")])
        XCTAssertEqual(bulk[day("2026-11-11")]?.start, minute("2026-11-11T15:00"))
    }

    func testThePreloadReadsEveryKindTheMetricsAskFor() throws {
        // Otherwise a kind the preload did not read would be read one day at a time again. With a night
        // and without one.
        var asked = Set<String>()
        let ask: RingScores.SeriesReader = { kind, _, _ in
            asked.insert(kind)
            return []
        }
        let night = RingHistory.night(try XCTUnwrap(makeHistory().database.sleepForDay(today)))
        _ = RingScores.DayMetrics.compute(day: today, sleep: nil, series: ask)
        _ = RingScores.DayMetrics.compute(day: today, sleep: night, series: ask)
        XCTAssertEqual(asked, Set(MetricsReader.preloadedKinds))
        XCTAssertEqual(MetricsReader.preloadedKinds.count, asked.count)
    }

    func testPreloadedMetricsAreTheOneDayMetrics() throws {
        let db = try makeHistory().database
        let everyDay = days("2026-10-01", through: "2026-11-21")
        let plain = MetricsReader(database: db)
        // A preload over all the days, and one over a few days only: days outside it read one by one.
        let wide = MetricsReader(database: db)
        wide.preload(from: day("2026-10-01"), to: day("2026-11-21"))
        let narrow = MetricsReader(database: db)
        narrow.preload(from: day("2026-11-14"), to: day("2026-11-17"))
        for d in everyDay {
            let expected = plain.metrics(d)
            XCTAssertEqual(wide.metrics(d), expected, d.iso)
            XCTAssertEqual(narrow.metrics(d), expected, d.iso)
        }
        XCTAssertNil(plain.error)
        XCTAssertNil(wide.error)
        XCTAssertNil(narrow.error)
    }

    func testReportsAreTheOneDayReports() throws {
        let history = try makeHistory()
        let batch = try history.reports(through: today, count: 12)
        let reportDays = days("2026-11-09", through: "2026-11-20")
        XCTAssertEqual(batch.count, reportDays.count)
        for (report, d) in zip(batch, reportDays) {
            XCTAssertEqual(report.scores.date, d)
            let unloaded = RingHistory.buildReport(for: d, reader: MetricsReader(database: history.database))
            XCTAssertEqual(report, unloaded, d.iso)
            XCTAssertEqual(try history.report(for: d), unloaded, d.iso)
        }
        XCTAssertEqual(try history.reports(through: today, count: 0), [])
    }

    func testDashboardDaysAreTheOneDayDays() throws {
        let history = try makeHistory()
        let unloaded = DashboardDay.days(through: today, count: 14,
                                         metricsFor: MetricsReader(database: history.database).metrics)
        XCTAssertEqual(try history.dashboardDays(through: today, count: 14), unloaded)
        for d in days("2026-11-08", through: "2026-11-20") {
            let one = DashboardDay.compute(day: d, metricsFor: MetricsReader(database: history.database).metrics)
            XCTAssertEqual(try history.dashboardDay(for: d), one, d.iso)
        }
    }

    func testSleepBalanceIsTheOneNightAtATimeBalance() throws {
        let history = try makeHistory()
        let db = history.database
        for d in [today, day("2026-11-15"), day("2026-11-11"), day("2026-11-09"), day("2026-12-10")] {
            let unloaded = RingScores.SleepBalance.compute(day: d) { n in
                (try? db.sleepForDay(n)).map { RingHistory.night($0) }
            }
            XCTAssertEqual(try history.sleepBalance(for: d), unloaded, d.iso)
        }
    }
}
