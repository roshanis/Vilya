// The night charts' time axis: which hours get a dashed line and which also get a clock label.
// Synthetic dates only.
import Foundation
import XCTest
@testable import RingDiaryCore

final class NightAxisLinesTests: XCTestCase {
    private func calendar(_ zone: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }
    private var utc: Calendar { calendar("UTC") }
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    func testEveryTwoHoursAcrossMidnight() {
        // 22:59 to 05:35: the even hours inside are 00:00, 02:00 and 04:00 (not 22:00, before the start).
        let night = date("2026-11-15T22:59:00Z")...date("2026-11-16T05:35:00Z")
        XCTAssertEqual(NightAxis.lines(every: 2, domain: night, calendar: utc),
                       [date("2026-11-16T00:00:00Z"), date("2026-11-16T02:00:00Z"), date("2026-11-16T04:00:00Z")])
        // Every hour: 23:00 to 05:00, 7 lines.
        XCTAssertEqual(NightAxis.lines(every: 1, domain: night, calendar: utc).count, 7)
    }

    func testBothEndsAreIncluded() {
        let night = date("2026-11-15T22:00:00Z")...date("2026-11-16T06:00:00Z")
        XCTAssertEqual(NightAxis.lines(every: 2, domain: night, calendar: utc),
                       [date("2026-11-15T22:00:00Z"), date("2026-11-16T00:00:00Z"), date("2026-11-16T02:00:00Z"),
                        date("2026-11-16T04:00:00Z"), date("2026-11-16T06:00:00Z")])
    }

    func testADomainShorterThanAnHour() {
        // 01:10 to 01:50 holds no whole hour; 01:50 to 02:20 holds 02:00.
        XCTAssertEqual(NightAxis.lines(every: 1, domain: date("2026-11-16T01:10:00Z")...date("2026-11-16T01:50:00Z"),
                                       calendar: utc), [])
        XCTAssertEqual(NightAxis.lines(every: 2, domain: date("2026-11-16T01:50:00Z")...date("2026-11-16T02:20:00Z"),
                                       calendar: utc), [date("2026-11-16T02:00:00Z")])
    }

    func testHoursThatAreNotPositive() {
        let night = date("2026-11-15T22:00:00Z")...date("2026-11-16T06:00:00Z")
        XCTAssertEqual(NightAxis.lines(every: 0, domain: night, calendar: utc), [])
        XCTAssertEqual(NightAxis.lines(every: -2, domain: night, calendar: utc), [])
    }

    func testADomainWithNoLength() {
        // A ClosedRange cannot run backwards, so a domain with no length is the only empty one. Even one
        // that sits exactly on an even hour gives no line.
        let t = date("2026-11-16T02:00:00Z")
        XCTAssertEqual(NightAxis.lines(every: 2, domain: t...t, calendar: utc), [])
        let u = date("2026-11-16T02:30:00Z")
        XCTAssertEqual(NightAxis.lines(every: 1, domain: u...u, calendar: utc), [])
    }

    func testAnotherTimeZoneGivesOtherHours() {
        // The same instants on Kolkata's clock (UTC+05:30) are 04:29 to 11:05: its even hours 06:00, 08:00
        // and 10:00 are 00:30, 02:30 and 04:30 UTC.
        let night = date("2026-11-15T22:59:00Z")...date("2026-11-16T05:35:00Z")
        XCTAssertEqual(NightAxis.lines(every: 2, domain: night, calendar: calendar("Asia/Kolkata")),
                       [date("2026-11-16T00:30:00Z"), date("2026-11-16T02:30:00Z"), date("2026-11-16T04:30:00Z")])
    }

    func testANightAcrossTheSpringClockChange() {
        // Chicago, 14 Mar 2027: 02:00 CST (UTC-6) becomes 03:00 CDT (UTC-5), so there is no 02:00.
        // 22:00 CST is 04:00Z, 00:00 CST 06:00Z, 04:00 CDT 09:00Z, 06:00 CDT 11:00Z.
        let night = date("2027-03-14T04:00:00Z")...date("2027-03-14T11:00:00Z")
        XCTAssertEqual(NightAxis.lines(every: 2, domain: night, calendar: calendar("America/Chicago")),
                       [date("2027-03-14T04:00:00Z"), date("2027-03-14T06:00:00Z"), date("2027-03-14T09:00:00Z"),
                        date("2027-03-14T11:00:00Z")])
    }

    func testANightAcrossTheAutumnClockChange() {
        // Chicago, 1 Nov 2026: 02:00 CDT (UTC-5) becomes 01:00 CST (UTC-6), so 01:00 comes twice.
        // 22:00 CDT is 03:00Z, 00:00 CDT 05:00Z, 02:00 CST 08:00Z, 04:00 CST 10:00Z, 06:00 CST 12:00Z.
        let night = date("2026-11-01T03:00:00Z")...date("2026-11-01T12:00:00Z")
        let chicago = calendar("America/Chicago")
        XCTAssertEqual(NightAxis.lines(every: 2, domain: night, calendar: chicago),
                       [date("2026-11-01T03:00:00Z"), date("2026-11-01T05:00:00Z"), date("2026-11-01T08:00:00Z"),
                        date("2026-11-01T10:00:00Z"), date("2026-11-01T12:00:00Z")])
        // Every hour: each of the 10 whole hours from 03:00Z to 12:00Z, 01:00 twice.
        XCTAssertEqual(NightAxis.lines(every: 1, domain: night, calendar: chicago).count, 10)
    }

    func testAClockChangeOfHalfAnHour() {
        // Lord Howe Island, 4 Oct 2026: 02:00 (UTC+10:30) becomes 02:30 (UTC+11). 00:00 is 13:30Z the day
        // before, 01:00 is 14:30Z, then 03:00 is 16:00Z and 04:00 is 17:00Z. A walk of whole hours from
        // 00:00 would land on 02:30, 03:30 and miss 03:00 and 04:00.
        let night = date("2026-10-03T13:00:00Z")...date("2026-10-03T17:10:00Z")
        XCTAssertEqual(NightAxis.lines(every: 1, domain: night, calendar: calendar("Australia/Lord_Howe")),
                       [date("2026-10-03T13:30:00Z"), date("2026-10-03T14:30:00Z"), date("2026-10-03T16:00:00Z"),
                        date("2026-10-03T17:00:00Z")])
    }
}

final class NightAxisLabelsTests: XCTestCase {
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    private func at(_ hhmm: String, nextDay: Bool = true) -> Date {
        date((nextDay ? "2026-11-16T" : "2026-11-15T") + hhmm + ":00Z")
    }
    /// A 30-point label and an 8-point gap on a 314-point plot: 38 / 314 = 0.1210 of the night.
    private let room = NightAxis.labelRoom(labelWidth: 30, gap: 8, plotWidth: 314)

    func testAWakeUpAt0630LeavesNoRoomFor0600() {
        // 23:00 to 06:30 is 450 minutes; a label needs 0.1210 x 450 = 54.5 of them before the end.
        // 06:00 has 30 (a line, no label); 04:00 has 150 (labelled).
        let night = at("23:00", nextDay: false)...at("06:30")
        XCTAssertEqual(NightAxis.lines(every: 2, domain: night, calendar: utc),
                       [at("00:00"), at("02:00"), at("04:00"), at("06:00")])
        XCTAssertEqual(NightAxis.labels(every: 2, domain: night, calendar: utc, labelRoom: room),
                       [at("00:00"), at("02:00"), at("04:00")])
    }

    func testAWakeUpAt0710Labels0600() {
        // 23:00 to 07:10 is 490 minutes; 0.1210 x 490 = 59.3. 06:00 has 70, so it keeps its label.
        let night = at("23:00", nextDay: false)...at("07:10")
        XCTAssertEqual(NightAxis.labels(every: 2, domain: night, calendar: utc, labelRoom: room),
                       [at("00:00"), at("02:00"), at("04:00"), at("06:00")])
    }

    func testTheRoomIsAShareOfThisNightsLength() {
        // A long night on a narrower plot: 20:00 to 10:00 is 840 minutes, and 38 / 259 = 0.1467 of it is
        // 123.2 minutes. 08:00 has 120 (a line, no label); 06:00 has 240 (labelled). Counted on an
        // 8-hour night instead, the room would be 70.4 minutes and 08:00 would wrongly keep its label.
        let night = at("20:00", nextDay: false)...at("10:00")
        let narrow = NightAxis.labelRoom(labelWidth: 30, gap: 8, plotWidth: 259)
        XCTAssertEqual(NightAxis.lines(every: 2, domain: night, calendar: utc).last, at("10:00"))
        XCTAssertEqual(NightAxis.labels(every: 2, domain: night, calendar: utc, labelRoom: narrow).last, at("06:00"))
        XCTAssertEqual(NightAxis.labels(every: 2, domain: night, calendar: utc, labelRoom: narrow).count, 6)
    }

    func testAnHourAtTheStartKeepsItsLabel() {
        // 22:00 to 06:00: 22:00 is the first instant and is labelled (no room is asked at the start);
        // 06:00 is the last and has no room.
        let night = at("22:00", nextDay: false)...at("06:00")
        XCTAssertEqual(NightAxis.labels(every: 2, domain: night, calendar: utc, labelRoom: room),
                       [at("22:00", nextDay: false), at("00:00"), at("02:00"), at("04:00")])
    }

    func testTheBoundary() {
        // 22:00 to 06:00 is 28,800 seconds. With 0.125 a label needs exactly 3,600: 05:00 has exactly that
        // and is kept. With 3,601 / 28,800 it needs one second more than 05:00 has, so 05:00 is not kept.
        let night = at("22:00", nextDay: false)...at("06:00")
        let exact = NightAxis.labels(every: 1, domain: night, calendar: utc, labelRoom: 0.125)
        XCTAssertEqual(exact.last, at("05:00"))
        XCTAssertEqual(exact.count, 8)   // 22:00 to 05:00
        let short = NightAxis.labels(every: 1, domain: night, calendar: utc, labelRoom: 3_601.0 / 28_800.0)
        XCTAssertEqual(short.last, at("04:00"))
        XCTAssertEqual(short.count, 7)
    }

    func testNoRoomAskedLabelsEveryLine() {
        let night = at("22:00", nextDay: false)...at("06:00")
        XCTAssertEqual(NightAxis.labels(every: 2, domain: night, calendar: utc, labelRoom: 0),
                       NightAxis.lines(every: 2, domain: night, calendar: utc))
        XCTAssertEqual(NightAxis.labels(every: 2, domain: night, calendar: utc, labelRoom: 0).count, 5)
    }

    func testRoomOfTheWholeNightAndMore() {
        let night = at("22:00", nextDay: false)...at("06:00")
        // 1: only a line exactly at the start has the whole night before the end.
        XCTAssertEqual(NightAxis.labels(every: 2, domain: night, calendar: utc, labelRoom: 1),
                       [at("22:00", nextDay: false)])
        // Above 1 no line has the room.
        XCTAssertEqual(NightAxis.labels(every: 2, domain: night, calendar: utc, labelRoom: 1.0001), [])
        XCTAssertEqual(NightAxis.labels(every: 2, domain: night, calendar: utc, labelRoom: .infinity), [])
    }

    func testANegativeOrUnknownRoomLabelsNothing() {
        let night = at("22:00", nextDay: false)...at("06:00")
        XCTAssertEqual(NightAxis.labels(every: 2, domain: night, calendar: utc, labelRoom: -0.1), [])
        XCTAssertEqual(NightAxis.labels(every: 2, domain: night, calendar: utc, labelRoom: .nan), [])
        // The lines are still all there.
        XCTAssertEqual(NightAxis.lines(every: 2, domain: night, calendar: utc).count, 5)
    }
}

final class NightAxisRoomTests: XCTestCase {
    func testRoomIsTheLabelAndGapOverThePlot() {
        // 30 + 5 = 35 of 324 points: 0.10802.
        XCTAssertEqual(NightAxis.labelRoom(labelWidth: 30, gap: 5, plotWidth: 324), 0.108_024_69, accuracy: 1e-8)
        // A wider label (a larger text size), 45 + 8 = 53 of 324: 0.16358.
        XCTAssertEqual(NightAxis.labelRoom(labelWidth: 45, gap: 8, plotWidth: 324), 0.163_580_25, accuracy: 1e-8)
    }

    func testAnUnknownPlotLeavesNoRoom() {
        XCTAssertEqual(NightAxis.labelRoom(labelWidth: 30, gap: 8, plotWidth: 0), .infinity)
        XCTAssertEqual(NightAxis.labelRoom(labelWidth: 30, gap: 8, plotWidth: -10), .infinity)
        XCTAssertEqual(NightAxis.labelRoom(labelWidth: 30, gap: 8, plotWidth: .nan), .infinity)
        XCTAssertEqual(NightAxis.labelRoom(labelWidth: 30, gap: 8, plotWidth: .infinity), .infinity)
        XCTAssertEqual(NightAxis.labelRoom(labelWidth: .nan, gap: 8, plotWidth: 324), .infinity)
        XCTAssertEqual(NightAxis.labelRoom(labelWidth: 30, gap: .nan, plotWidth: 324), .infinity)
        XCTAssertEqual(NightAxis.labelRoom(labelWidth: -30, gap: 8, plotWidth: 324), .infinity)
        XCTAssertEqual(NightAxis.labelRoom(labelWidth: 30, gap: -1, plotWidth: 324), .infinity)
        // And such a room labels nothing.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let night = Date(timeIntervalSince1970: 0)...Date(timeIntervalSince1970: 8 * 3600)
        XCTAssertEqual(NightAxis.labels(every: 2, domain: night, calendar: utc,
                                        labelRoom: NightAxis.labelRoom(labelWidth: 30, gap: 8, plotWidth: 0)), [])
    }

    func testTheAppsFigures() {
        // The measured figures the app uses (see NightAxis.swift).
        XCTAssertEqual(NightAxis.labelWidth, 30)
        XCTAssertEqual(NightAxis.labelGap, 8)
        XCTAssertEqual(NightAxis.plotInset, 46)
    }
}
