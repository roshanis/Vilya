import XCTest
@testable import RingDiaryCore

final class TodayMomentTests: XCTestCase {
    private func at(_ h: Int, _ m: Int = 0, wake: Int = 6 * 60 + 30, need: Int? = 8 * 60) -> TodayMoment.Moment? {
        TodayMoment.moment(minuteOfDay: h * 60 + m, wakeMinute: wake, needMinutes: need)
    }

    func testTheFourMomentsThroughOneDay() {
        // Wake-up 06:30, an 8 h need: bed at 22:30, night from 23:00.
        XCTAssertEqual(at(0, 0), .night)
        XCTAssertEqual(at(6, 29), .night)
        XCTAssertEqual(at(6, 30), .morning)
        XCTAssertEqual(at(10, 59), .morning)
        XCTAssertEqual(at(11, 0), .day)
        XCTAssertEqual(at(11, 15), .day)
        XCTAssertEqual(TodayMoment.dayMinute, 11 * 60)
        XCTAssertEqual(at(17, 59), .day)
        XCTAssertEqual(at(18, 0), .evening)
        XCTAssertEqual(at(22, 59), .evening)
        XCTAssertEqual(at(23, 0), .night)
        XCTAssertEqual(at(23, 59), .night)
    }

    func testEveryMinuteOfTheDayHasAMomentForEveryWakeUpChoiceAndNeed() {
        for wake in AutoSyncPolicy.wakeChoices {
            for need in [nil, 420, 480, 540] {
                var seen = Set<TodayMoment.Moment>()
                for minute in 0..<1440 {
                    let m = TodayMoment.moment(minuteOfDay: minute, wakeMinute: wake, needMinutes: need)
                    XCTAssertNotNil(m)
                    seen.insert(m!)
                    // Never night in the middle of the day, never morning before the wake-up time.
                    if (wake..<TodayMoment.dayMinute).contains(minute) { XCTAssertEqual(m, .morning) }
                    if (TodayMoment.dayMinute..<TodayMoment.eveningMinute).contains(minute) { XCTAssertEqual(m, .day) }
                    if minute < wake, minute >= 4 * 60 { XCTAssertEqual(m, .night, "\(wake) \(minute)") }
                }
                XCTAssertEqual(seen, Set(TodayMoment.Moment.allCases), "wake \(wake) need \(String(describing: need))")
            }
        }
    }

    func testALateBedtimeKeepsTheEveningPastMidnight() {
        // Wake-up 10:00 and a 9 h need: bed at 01:00, so 01:29 is still evening.
        XCTAssertEqual(at(1, 29, wake: 600, need: 540), .evening)
        XCTAssertEqual(at(1, 30, wake: 600, need: 540), .night)
        XCTAssertEqual(at(9, 59, wake: 600, need: 540), .night)
        XCTAssertEqual(at(10, 0, wake: 600, need: 540), .morning)
    }

    func testAnEarlyBedtimeNeverCutsIntoTheDay() {
        // Wake-up 05:00 with a 9 h need: bed at 20:00, night from 20:30; the day still ends at 18:00.
        XCTAssertEqual(at(17, 59, wake: 300, need: 540), .day)
        XCTAssertEqual(at(20, 29, wake: 300, need: 540), .evening)
        XCTAssertEqual(at(20, 30, wake: 300, need: 540), .night)
    }

    func testUnknownNeedUsesEightHours() {
        XCTAssertEqual(TodayMoment.bedtimeMinute(wakeMinute: 390, needMinutes: nil), 22 * 60 + 30)
        XCTAssertEqual(TodayMoment.bedtimeMinute(wakeMinute: 390, needMinutes: 0), 22 * 60 + 30)
        XCTAssertEqual(TodayMoment.bedtimeMinute(wakeMinute: 390, needMinutes: 450), 23 * 60)
    }

    func testAPastDayOrTheSwitchKeepsTheFixedOrder() {
        XCTAssertNil(TodayMoment.moment(minuteOfDay: nil, wakeMinute: 390, needMinutes: 480))
        XCTAssertNil(TodayMoment.moment(minuteOfDay: 14 * 60, wakeMinute: 390, needMinutes: 480, sameOrderAllDay: true))
        XCTAssertEqual(TodayMoment.order(nil), TodayMoment.fixedOrder)
        XCTAssertFalse(TodayMoment.heroFolds(nil))
        XCTAssertFalse(TodayMoment.nightOpens(nil))
    }

    func testNoCardIsRemovedInAnyMoment() {
        let fixed = Set(TodayMoment.fixedOrder)
        for moment in TodayMoment.Moment.allCases {
            let order = TodayMoment.order(moment)
            XCTAssertEqual(order.count, Set(order).count, "a card twice in \(moment)")
            XCTAssertTrue(fixed.isSubset(of: Set(order)), "\(moment) drops \(fixed.subtracting(order))")
        }
        // The folding cards are the same set as CardFolding's.
        let folding = Set(CardFolding.cards.map(\.key))
        XCTAssertTrue(folding.isSubset(of: Set(TodayMoment.fixedOrder.map(\.rawValue))))
    }

    func testWhatComesFirst() {
        XCTAssertEqual(TodayMoment.order(.morning).prefix(5), [.hero, .checkin, .nudges, .drift, .night])
        XCTAssertEqual(TodayMoment.order(.day).first, .stepsNow)
        // An early-warning card stays right under the moment's own first card.
        XCTAssertEqual(TodayMoment.order(.day).prefix(3), [.stepsNow, .drift, .hero])
        XCTAssertEqual(TodayMoment.order(.evening).prefix(5), [.yourDay, .drift, .lightsOut, .tags, .battery])
        XCTAssertEqual(TodayMoment.order(.night), TodayMoment.order(.evening))
        XCTAssertTrue(TodayMoment.nightOpens(.morning))
        XCTAssertFalse(TodayMoment.heroFolds(.morning))
        XCTAssertTrue(TodayMoment.heroFolds(.day) && TodayMoment.heroFolds(.evening))
    }

    func testWording() {
        XCTAssertEqual(TodayMoment.morningLine(readiness: 84, sleep: 91), "Readiness 84 · Sleep 91")
        XCTAssertEqual(TodayMoment.morningLine(readiness: nil, sleep: 91), "Sleep 91")
        XCTAssertNil(TodayMoment.morningLine(readiness: nil, sleep: nil))
        XCTAssertEqual(TodayMoment.paceLine(usualByNow: 4_600, throughHour: 13), "Usually 4,600 by 14:00")
        XCTAssertNil(TodayMoment.paceLine(usualByNow: 0, throughHour: 6))
        XCTAssertEqual(TodayMoment.trackLine(projected: 9_100), "At your usual pace, about 9,100 by tonight.")
        XCTAssertEqual(TodayMoment.bedWindow(bedMinute: 23 * 60, wakeMinute: 390), "23:00 – 06:30")
        XCTAssertEqual(TodayMoment.wakeLine(wakeMinute: 390), "06:30")
        XCTAssertEqual(TodayMoment.minutesUntil(390, from: 23 * 60 + 40), 410)
        XCTAssertEqual(TodayMoment.readLine(readMinute: 14 * 60 + 5, now: 14 * 60 + 10), "Steps read at 14:05")
        XCTAssertEqual(TodayMoment.readLine(readMinute: 7 * 60 + 42, now: 14 * 60 + 10),
                       "Steps read at 07:42 · pull down to update")
        // Calm words only: nothing ahead, behind, on track, a deadline or a live recording.
        for text in [TodayMoment.paceLine(usualByNow: 100, throughHour: 9) ?? "", TodayMoment.trackLine(projected: 100),
                     TodayMoment.nightLine, TodayMoment.noStepsYet, TodayMoment.bedWindow(bedMinute: 0, wakeMinute: 1)] {
            for word in ["ahead", "behind", "on track", "Lights out", "recording", "must", "should"] {
                XCTAssertFalse(text.lowercased().contains(word.lowercased()), "\(text) has \(word)")
            }
        }
    }

    func testBatteryLine() {
        XCTAssertEqual(TodayMoment.batteryLine(percent: 58, hoursLeft: 30, minutesSinceReading: 20, minutesToWake: 410),
                       "58% · enough through morning")
        XCTAssertEqual(TodayMoment.batteryLine(percent: 8, hoursLeft: 5, minutesSinceReading: 0, minutesToWake: 410), "8%")
        XCTAssertEqual(TodayMoment.batteryLine(percent: 62, hoursLeft: nil, minutesSinceReading: 0, minutesToWake: 410), "62%")
        XCTAssertNil(TodayMoment.batteryLine(percent: nil, hoursLeft: 30, minutesSinceReading: 0, minutesToWake: 410))
    }

    /// Codex's case on PR 162: 22% at 10:00 with 11 hours left runs out at 21:00. At 22:00, with a 06:30
    /// wake-up (510 minutes away), the old estimate must not promise the morning.
    func testAnOldBatteryEstimateNeverPromisesTheMorning() {
        XCTAssertEqual(TodayMoment.batteryLine(percent: 22, hoursLeft: 11, minutesSinceReading: 12 * 60,
                                               minutesToWake: 510), "22%")
        // The same estimate, fresh, is still short of the morning; a long one, 12 hours old, still covers it.
        XCTAssertEqual(TodayMoment.batteryLine(percent: 22, hoursLeft: 11, minutesSinceReading: 0, minutesToWake: 510)
                       , "22% · enough through morning")
        XCTAssertEqual(TodayMoment.batteryLine(percent: 60, hoursLeft: 30, minutesSinceReading: 12 * 60,
                                               minutesToWake: 510), "60% · enough through morning")
        XCTAssertEqual(TodayMoment.batteryLine(percent: 60, hoursLeft: 20, minutesSinceReading: 12 * 60,
                                               minutesToWake: 510), "60%")
        // The reading's age unknown, or a reading later than "now": the level alone.
        XCTAssertEqual(TodayMoment.batteryLine(percent: 60, hoursLeft: 30, minutesSinceReading: nil, minutesToWake: 60), "60%")
        XCTAssertEqual(TodayMoment.batteryLine(percent: 60, hoursLeft: 30, minutesSinceReading: -5, minutesToWake: 60), "60%")
    }

    func testStepsNeverReadAreADashNotAZero() {
        XCTAssertEqual(TodayMoment.stepsValue(steps: nil, read: false), "–")
        XCTAssertEqual(TodayMoment.stepsValue(steps: 0, read: false), "–")
        XCTAssertEqual(TodayMoment.stepsValue(steps: 4_200, read: false), "–")
        XCTAssertEqual(TodayMoment.stepsValue(steps: 0, read: true), "0")       // a measured zero stays
        XCTAssertEqual(TodayMoment.stepsValue(steps: nil, read: true), "0")
        XCTAssertEqual(TodayMoment.stepsValue(steps: 10_390, read: true), "10,390")
    }

    func testChartPointsSitAtTheEndOfTheirHour() {
        // Steps through 13:59 (throughHour 13) are "by 14:00": the last point is at 14.
        var hourly = Array(repeating: 0, count: 24)
        for h in 7..<14 { hourly[h] = 100 }
        let today = TodayMoment.cumulative(hourly, throughHour: 13)
        let points = TodayMoment.chartPoints(today)
        XCTAssertEqual(points.first?.hour, 6)
        XCTAssertEqual(points.first?.total, 0)
        XCTAssertEqual(points.last?.hour, 14)
        XCTAssertEqual(points.last?.total, 700)
        XCTAssertEqual(TodayMoment.paceLine(usualByNow: 650, throughHour: 13), "Usually 650 by 14:00")
        // A whole day stays on the axis, 06 to 22.
        let whole = TodayMoment.chartPoints(Array(0..<24))
        XCTAssertEqual(whole.map(\.hour), Array(6...22))
        XCTAssertEqual(whole.first?.total, 5)
        XCTAssertTrue(TodayMoment.chartPoints([]).isEmpty)
    }

    func testChartSummaryForVoiceOver() {
        let usual = Array(repeating: 0, count: 8) + Array(repeating: 6_031, count: 16)
        XCTAssertEqual(TodayMoment.chartSummary(today: Array(repeating: 5_072, count: 14), usual: usual),
                       "5,072 steps by 14:00, your usual by then 6,031")
        // A usual of 0 is not read out, as on the pill.
        XCTAssertEqual(TodayMoment.chartSummary(today: Array(repeating: 12, count: 7), usual: usual), "12 steps by 07:00")
        XCTAssertEqual(TodayMoment.chartSummary(today: [], usual: usual), "")
    }

    func testTitlesAndSymbols() {
        XCTAssertEqual(TodayMoment.title(.morning), "Good morning")
        XCTAssertEqual(TodayMoment.title(.day), "This afternoon")
        XCTAssertEqual(TodayMoment.title(.evening), "This evening")
        XCTAssertNil(TodayMoment.title(.night))
        XCTAssertNil(TodayMoment.title(nil))
        XCTAssertEqual([.morning, .day, .evening].map(TodayMoment.symbol), ["sunrise", "sun.max", "sunset"])
        XCTAssertNil(TodayMoment.symbol(.night))
    }

    func testUsualDayAsRunningTotals() {
        // 2026-12-15 is a Tuesday. Three weekdays with 100 steps an hour from 08:00, one weekend day with more.
        var hourly = Array(repeating: 0, count: 24)
        for h in 8..<20 { hourly[h] = 100 }
        let days = ["2026-12-14", "2026-12-11", "2026-12-10"].map { HourlyStepDay(iso: $0, hourly: hourly) }
            + [HourlyStepDay(iso: "2026-12-13", hourly: Array(repeating: 1000, count: 24))]
        let usual = TodayMoment.usualCumulative(todayISO: "2026-12-15", history: days)!
        XCTAssertEqual(usual.count, 24)
        XCTAssertEqual(usual[7], 0)
        XCTAssertEqual(usual[8], 100)
        XCTAssertEqual(usual[23], 1200)   // the weekend day is left out
        XCTAssertNil(TodayMoment.usualCumulative(todayISO: "2026-12-15", history: Array(days.prefix(2))))
        // Today's own row is never part of its usual.
        XCTAssertNil(TodayMoment.usualCumulative(todayISO: "2026-12-14",
                                                 history: Array(days.prefix(3))))
        XCTAssertEqual(TodayMoment.cumulative(hourly, throughHour: 9), [0, 0, 0, 0, 0, 0, 0, 0, 100, 200])
        XCTAssertEqual(TodayMoment.cumulative([1, 2], throughHour: 1), [])
    }
}
