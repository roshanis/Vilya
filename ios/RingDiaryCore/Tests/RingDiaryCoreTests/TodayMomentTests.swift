import XCTest
@testable import RingDiaryCore

final class TodayMomentTests: XCTestCase {
    private func at(_ h: Int, _ m: Int = 0, wake: Int = 6 * 60 + 30, need: Int? = 8 * 60) -> TodayMoment.Moment? {
        TodayMoment.moment(minuteOfDay: h * 60 + m, wakeMinute: wake, needMinutes: need)
    }

    func testTheFourMomentsThroughOneDay() {
        // Wake-up 06:30, an 8 h need: bed at 22:30.
        XCTAssertEqual(at(0, 0), .night)
        XCTAssertEqual(at(6, 29), .night)
        XCTAssertEqual(at(6, 30), .morning)
        XCTAssertEqual(at(10, 59), .morning)
        XCTAssertEqual(at(11, 0), .day)
        XCTAssertEqual(at(12, 0), .day)
        XCTAssertEqual(at(17, 59), .day)
        XCTAssertEqual(at(18, 0), .evening)
        XCTAssertEqual(at(22, 29), .evening)
        XCTAssertEqual(at(22, 30), .night)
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
                    if minute < wake, minute >= 3 * 60 { XCTAssertEqual(m, .night, "\(wake) \(minute)") }
                }
                XCTAssertEqual(seen, Set(TodayMoment.Moment.allCases), "wake \(wake) need \(String(describing: need))")
            }
        }
    }

    func testALateBedtimeKeepsTheEveningPastMidnight() {
        // Wake-up 10:00 and a 9 h need: bed at 01:00, so 00:30 is still evening.
        XCTAssertEqual(at(0, 30, wake: 600, need: 540), .evening)
        XCTAssertEqual(at(1, 0, wake: 600, need: 540), .night)
        XCTAssertEqual(at(9, 59, wake: 600, need: 540), .night)
        XCTAssertEqual(at(10, 0, wake: 600, need: 540), .morning)
    }

    func testAnEarlyBedtimeNeverCutsIntoTheDay() {
        // Wake-up 05:00 with a 9 h need: bed at 20:00; the day still ends at 18:00.
        XCTAssertEqual(at(17, 59, wake: 300, need: 540), .day)
        XCTAssertEqual(at(19, 59, wake: 300, need: 540), .evening)
        XCTAssertEqual(at(20, 0, wake: 300, need: 540), .night)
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
        XCTAssertEqual(TodayMoment.order(.day)[TodayMoment.order(.day).firstIndex(of: .drift)! + 1], .day)
        XCTAssertEqual(TodayMoment.order(.evening).prefix(4), [.yourDay, .lightsOut, .tags, .battery])
        XCTAssertEqual(TodayMoment.order(.night), TodayMoment.order(.evening))
        XCTAssertTrue(TodayMoment.nightOpens(.morning))
        XCTAssertFalse(TodayMoment.heroFolds(.morning))
        XCTAssertTrue(TodayMoment.heroFolds(.day) && TodayMoment.heroFolds(.evening))
    }

    func testWording() {
        XCTAssertEqual(TodayMoment.morningLine(readiness: 84, sleep: 91), "Readiness 84 · Sleep 91")
        XCTAssertEqual(TodayMoment.morningLine(readiness: nil, sleep: 91), "Sleep 91")
        XCTAssertNil(TodayMoment.morningLine(readiness: nil, sleep: nil))
        XCTAssertEqual(TodayMoment.paceLine(delta: 600, throughHour: 13),
                       "Compared with you: 600 ahead of your usual by 14:00")
        XCTAssertEqual(TodayMoment.paceLine(delta: -1_250, throughHour: 9),
                       "Compared with you: 1,250 behind your usual by 10:00")
        XCTAssertEqual(TodayMoment.paceLine(delta: 100, throughHour: 9),
                       "Compared with you: right on your usual pace by 10:00")
        XCTAssertEqual(TodayMoment.trackLine(projected: 9_100), "On track for about 9,100 today.")
        XCTAssertEqual(TodayMoment.lightsOut("23:00"), "Lights out by 23:00")
        XCTAssertEqual(TodayMoment.until(23 * 60, from: 20 * 60 + 30), "in " + DashboardWording.shortDuration(150))
        XCTAssertNil(TodayMoment.until(20 * 60, from: 20 * 60))
        XCTAssertNil(TodayMoment.until(20 * 60, from: 21 * 60))   // just past: not "in 23 h"
        XCTAssertEqual(TodayMoment.wakeLine(wakeMinute: 390, now: 23 * 60 + 40),
                       "06:30 · in " + DashboardWording.shortDuration(410))
        XCTAssertEqual(TodayMoment.minutesUntil(390, from: 23 * 60 + 40), 410)
    }

    func testBatteryLine() {
        XCTAssertEqual(TodayMoment.batteryLine(percent: 58, hoursLeft: 30, minutesToWake: 410), "58%, enough until morning")
        XCTAssertEqual(TodayMoment.batteryLine(percent: 8, hoursLeft: 5, minutesToWake: 410),
                       "8%, may run low before morning")
        XCTAssertEqual(TodayMoment.batteryLine(percent: 62, hoursLeft: nil, minutesToWake: 410), "62%")
        XCTAssertNil(TodayMoment.batteryLine(percent: nil, hoursLeft: 30, minutesToWake: 410))
    }

    func testTitles() {
        XCTAssertEqual(TodayMoment.title(.morning, minuteOfDay: 400), "Good morning")
        XCTAssertEqual(TodayMoment.title(.day, minuteOfDay: 11 * 60 + 30), "Late morning")
        XCTAssertEqual(TodayMoment.title(.day, minuteOfDay: 14 * 60), "This afternoon")
        XCTAssertEqual(TodayMoment.title(.evening, minuteOfDay: 20 * 60), "This evening")
        XCTAssertNil(TodayMoment.title(.night, minuteOfDay: 60))
        XCTAssertNil(TodayMoment.title(nil, minuteOfDay: 600))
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
