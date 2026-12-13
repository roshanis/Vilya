import XCTest
@testable import RingDiaryCore

final class OvernightChangeTests: XCTestCase {
    private typealias R = OvernightChange.Reading
    private let none = OvernightChange.Reading(value: nil, usual: nil)
    private let nights = [400, 410, 420, 420, 420, 430, 440]   // usual 420 = 7 h

    func testLongerSleepAndALowSideRestingHeartRate() {
        let s = OvernightChange.sentence(asleepMinutes: 452, earlierAsleep: nights,
                                         restingHR: R(value: 53.5, usual: 53...57), hrv: R(value: 46, usual: 41...50),
                                         temperature: R(value: 36.5, usual: 36.3...36.7))
        XCTAssertEqual(s, "You slept 32 minutes longer than your usual. "
                          + "Your resting heart rate was on the lower side of your usual range.")
    }

    func testAReadingOutsideItsRangeComesFirst() {
        let s = OvernightChange.sentence(asleepMinutes: 340, earlierAsleep: nights,
                                         restingHR: R(value: 59, usual: 53...57), hrv: R(value: 39, usual: 41...50),
                                         temperature: R(value: 36.5, usual: 36.3...36.7))
        XCTAssertEqual(s, "You slept 1 hour 20 minutes less than your usual. "
                          + "Your resting heart rate was above your usual range.")
        let both = OvernightChange.readingLine(restingHR: R(value: 59, usual: 53...57), hrv: none,
                                               temperature: R(value: 37.1, usual: 36.3...36.7))
        XCTAssertEqual(both, "Your resting heart rate and skin temperature were above your usual range.")
        let hrv = OvernightChange.readingLine(restingHR: R(value: 55, usual: 53...57), hrv: R(value: 39, usual: 41...50),
                                              temperature: none)
        XCTAssertEqual(hrv, "Your HRV was below your usual range.")
    }

    func testEverythingInTheMiddle() {
        let s = OvernightChange.sentence(asleepMinutes: 425, earlierAsleep: nights,
                                         restingHR: R(value: 55, usual: 53...57), hrv: R(value: 45.5, usual: 41...50),
                                         temperature: R(value: 36.69, usual: 36.3...36.7))
        XCTAssertEqual(s, "You slept about as long as your usual. Your overnight readings were in your usual range.")
        XCTAssertEqual(OvernightChange.readingLine(restingHR: R(value: 55, usual: 53...57), hrv: none, temperature: none),
                       "Your resting heart rate was in your usual range.")
    }

    func testTooLittleHistorySaysNothing() {
        XCTAssertNil(OvernightChange.sentence(asleepMinutes: 452, earlierAsleep: Array(nights.prefix(6)),
                                              restingHR: none, hrv: none, temperature: none))
        XCTAssertNil(OvernightChange.sentence(asleepMinutes: nil, earlierAsleep: nights, restingHR: R(value: 55, usual: nil),
                                              hrv: R(value: nil, usual: 41...50), temperature: none))
        // A reading with a range still gets its sentence without a sleep usual.
        XCTAssertEqual(OvernightChange.sentence(asleepMinutes: 452, earlierAsleep: [], restingHR: none,
                                                hrv: R(value: 49.5, usual: 41...50), temperature: none),
                       "Your HRV was on the higher side of your usual range.")
    }

    func testOnlyTheLast28NightsAndRealNightsCount() {
        let old = Array(repeating: 600, count: 40) + Array(repeating: 420, count: 28)
        XCTAssertEqual(OvernightChange.sleepLine(asleepMinutes: 420, earlierAsleep: old), "You slept about as long as your usual.")
        XCTAssertNil(OvernightChange.sleepLine(asleepMinutes: 420, earlierAsleep: [0, 0, 0, 420, 420, 420, 420, 420, 420]))
        XCTAssertEqual(OvernightChange.sleepLine(asleepMinutes: 434, earlierAsleep: nights), "You slept about as long as your usual.")
        XCTAssertEqual(OvernightChange.sleepLine(asleepMinutes: 435, earlierAsleep: nights), "You slept 15 minutes longer than your usual.")
    }

    func testDurations() {
        XCTAssertEqual(OvernightChange.duration(32), "32 minutes")
        XCTAssertEqual(OvernightChange.duration(60), "1 hour")
        XCTAssertEqual(OvernightChange.duration(61), "1 hour 1 minute")
        XCTAssertEqual(OvernightChange.duration(130), "2 hours 10 minutes")
    }

    func testWordingStaysWellness() {
        let places: [R] = [R(value: 50, usual: 53...57), R(value: 53.2, usual: 53...57), R(value: 55, usual: 53...57),
                           R(value: 56.9, usual: 53...57), R(value: 60, usual: 53...57), none]
        for a in places { for b in places { for c in places {
            for asleep in [300, 420, 520] {
                guard let s = OvernightChange.sentence(asleepMinutes: asleep, earlierAsleep: nights, restingHR: a, hrv: b,
                                                       temperature: c) else { continue }
                let lower = s.lowercased()
                for banned in ["normal", "diagnos", "treat", "healthy", "sick", "ill", "fever", "risk", "—"] {
                    XCTAssertFalse(lower.contains(banned), s)
                }
                XCTAssertTrue(s.hasSuffix("."), s)
            }
        } } }
    }
}
