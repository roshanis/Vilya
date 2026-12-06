// RingKitTests: RingHistory.healthRows reads the steps slots of every day in the window, and each day's
// longest night, and nothing outside the window.
// Source of truth: RingHistory.healthRows (RingHistory.swift) over RingStore's series and sleepForDay.
// Synthetic rows only.
import XCTest
import RingKit

final class HealthRowsTests: XCTestCase {
    private func m(_ text: String) -> WallMinute { WallMinute(iso: text)! }
    private func day(_ text: String) -> RingDay { RingDay(iso: text)! }

    private func session(_ start: String, _ end: String) -> RingStore.SleepSession {
        RingStore.SleepSession(start: m(start), end: m(end), stages: [
            RingStore.SleepStage(start: m(start), stage: "light", minutes: m(end).minutes(since: m(start))),
        ])
    }

    func testWindowEdges() throws {
        let history = try RingHistory.inMemory()
        try history.database.upsertSteps([
            StepRow(start: m("2026-11-01T23:45"), steps: 11, calories: 1, distance: 1),   // the day before
            StepRow(start: m("2026-11-02T00:00"), steps: 22, calories: 2, distance: 2),   // first slot of the first day
            StepRow(start: m("2026-11-03T12:30"), steps: 33, calories: 3, distance: 3),
            StepRow(start: m("2026-11-04T23:45"), steps: 44, calories: 4, distance: 4),   // last slot of the last day
            StepRow(start: m("2026-11-05T00:00"), steps: 55, calories: 5, distance: 5),   // the day after
        ])
        try history.database.upsertSeries(kind: "heart", rows: [SeriesPoint(ts: m("2026-11-03T12:30"), value: 60)])
        try history.database.upsertSleep([
            session("2026-10-31T23:00", "2026-11-01T07:00"),   // wake day before the window
            session("2026-11-01T23:00", "2026-11-02T07:00"),   // the first day's night
            session("2026-11-02T13:00", "2026-11-02T14:00"),   // a shorter one the same day
            session("2026-11-03T23:00", "2026-11-04T06:30"),   // the last day's night
            session("2026-11-04T23:30", "2026-11-05T07:00"),   // wake day after the window
        ])
        let rows = try history.healthRows(window: day("2026-11-02")...day("2026-11-04"))
        XCTAssertEqual(rows.steps, [SeriesPoint(ts: m("2026-11-02T00:00"), value: 22),
                                    SeriesPoint(ts: m("2026-11-03T12:30"), value: 33),
                                    SeriesPoint(ts: m("2026-11-04T23:45"), value: 44)])
        XCTAssertEqual(Set(rows.nights.keys), [day("2026-11-02"), day("2026-11-04")])
        XCTAssertEqual(rows.nights[day("2026-11-02")]?.start, m("2026-11-01T23:00"))
        XCTAssertEqual(rows.nights[day("2026-11-02")], try history.database.sleepForDay(day("2026-11-02")))
        XCTAssertEqual(rows.nights[day("2026-11-04")]?.end, m("2026-11-04T06:30"))
        // One day.
        let one = try history.healthRows(window: day("2026-11-05")...day("2026-11-05"))
        XCTAssertEqual(one.steps.map(\.value), [55])
        XCTAssertEqual(Set(one.nights.keys), [day("2026-11-05")])
        // Nothing stored in the window.
        let empty = try history.healthRows(window: day("2026-12-01")...day("2026-12-30"))
        XCTAssertEqual(empty.steps, [])
        XCTAssertEqual(empty.nights, [:])
    }
}
