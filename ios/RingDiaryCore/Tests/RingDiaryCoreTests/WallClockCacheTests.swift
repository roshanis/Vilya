// WallClock's formatters are made once per format and time zone (and per locale for the chart's day
// labels): the results stay what a new formatter gives. Fixed instants and explicit time zones only.
import Foundation
import XCTest
@testable import RingDiaryCore

final class WallClockCacheTests: XCTestCase {
    private let london = TimeZone(identifier: "Europe/London")!
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    /// 2026-11-13 23:30 UTC.
    private let instant = Date(timeIntervalSince1970: 1_794_612_600)

    func testTodayIsTheDayInTheZone() {
        XCTAssertEqual(WallClock.today(timeZone: london, now: instant), "2026-11-13")
        XCTAssertEqual(WallClock.today(timeZone: tokyo, now: instant), "2026-11-14")
        XCTAssertEqual(WallClock.today(timeZone: losAngeles, now: instant), "2026-11-13")
        XCTAssertEqual(WallClock.today(timeZone: tokyo, now: instant),
                       String(WallClock.isoMinute(instant, timeZone: tokyo).prefix(10)))
    }

    func testZonesDoNotShareAFormatter() {
        // Alternating zones: each call uses its own zone's formatter.
        for _ in 0..<3 {
            XCTAssertEqual(WallClock.isoMinute(instant, timeZone: london), "2026-11-13T23:30")
            XCTAssertEqual(WallClock.isoMinute(instant, timeZone: tokyo), "2026-11-14T08:30")
            XCTAssertEqual(WallClock.isoMinute(instant, timeZone: TimeZone(secondsFromGMT: 3_600)!), "2026-11-14T00:30")
            XCTAssertEqual(WallClock.isoMinute(instant, timeZone: TimeZone(secondsFromGMT: -3_600)!), "2026-11-13T22:30")
        }
    }

    func testCachedResultsMatchANewFormatter() {
        for zone in [london, tokyo, losAngeles] {
            for text in ["2026-11-13T08:02", "2026-11-13 08:02", "2026-11-13T08:02:09", "2026-11-13", "2026-13-40", "x"] {
                var expected: Date?
                for format in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"] {
                    if let d = WallClock.parser(format, zone).date(from: text) { expected = d; break }
                }
                XCTAssertEqual(WallClock.date(text, timeZone: zone), expected, "\(zone.identifier) \(text)")
                XCTAssertEqual(WallClock.date(text, timeZone: zone), expected, "again: \(zone.identifier) \(text)")
            }
        }
    }

    func testShortDayPerLocale() {
        let en = Locale(identifier: "en_US")
        let gb = Locale(identifier: "en_GB")
        for _ in 0..<2 {
            XCTAssertEqual(WallClock.shortDay("2026-11-13", locale: en), "Fri 13")
            XCTAssertEqual(WallClock.shortDay("2026-11-13", locale: gb), "Fri 13")
            XCTAssertEqual(WallClock.shortDay("2026-11-13T08:02", locale: en), "Fri 13")
            XCTAssertEqual(WallClock.shortDay("nonsense", locale: gb), "nonsense")
        }
        let de = Locale(identifier: "de_DE")
        let fresh = DateFormatter()
        fresh.locale = de
        fresh.calendar = Calendar(identifier: .gregorian)
        fresh.timeZone = TimeZone(identifier: "UTC")!
        fresh.setLocalizedDateFormatFromTemplate("EEE d")
        let day = WallClock.parser("yyyy-MM-dd", TimeZone(identifier: "UTC")!).date(from: "2026-11-13")!
        XCTAssertEqual(WallClock.shortDay("2026-11-13", locale: de), fresh.string(from: day))
    }

    func testWidgetDaysStillRight() {
        XCTAssertEqual(WidgetDays.dayBefore("2026-03-01"), "2026-02-28")
        XCTAssertEqual(WidgetDays.dayBefore("2026-01-01"), "2025-12-31")
        XCTAssertEqual(WidgetDays.dayBefore("2026-02-30"), "2026-02-30")
        XCTAssertTrue(WidgetDays.isDay("2028-02-29"))
        XCTAssertFalse(WidgetDays.isDay("2026-02-29"))
        XCTAssertFalse(WidgetDays.isDay("2026-1-01"))
    }

    func testSafeFromManyThreads() {
        let zones = [london, tokyo, losAngeles]
        let expected = zones.map { zone -> String in
            WallClock.parser("yyyy-MM-dd'T'HH:mm", zone).string(from: instant)
        }
        let results = Results(count: 200)
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            let k = i % zones.count
            let ok = WallClock.isoMinute(instant, timeZone: zones[k]) == expected[k]
                && WallClock.shortDay("2026-11-13", locale: Locale(identifier: "en_US")) == "Fri 13"
                && WidgetDays.isDay("2026-11-13")
            results.set(i, ok)
        }
        XCTAssertTrue(results.all)
    }

    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Bool]
        init(count: Int) { values = Array(repeating: false, count: count) }
        func set(_ i: Int, _ v: Bool) { lock.lock(); values[i] = v; lock.unlock() }
        var all: Bool { lock.lock(); defer { lock.unlock() }; return values.allSatisfy { $0 } }
    }
}
