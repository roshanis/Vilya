import Foundation
import XCTest
@testable import RingDiaryCore

final class CircadianMomentTests: XCTestCase {
    func testDefaultScheduleDividesDayIntoFourPersonalMoments() {
        // Default wake 07:30, need 8h -> bedtime 23:30, morning 07:30-10:30, day 10:30-20:30,
        // evening 20:30-23:30, night 23:30-07:30.
        let s = CircadianSchedule(wakeMinute: 7 * 60 + 30, sleepNeedMinutes: 8 * 60)
        XCTAssertEqual(s.wakeMinute, 7 * 60 + 30)
        XCTAssertEqual(s.dayStartMinute, 10 * 60 + 30)
        XCTAssertEqual(s.eveningStartMinute, 20 * 60 + 30)
        XCTAssertEqual(s.bedtimeMinute, 23 * 60 + 30)

        XCTAssertEqual(s.moment(atMinute: 7 * 60 + 30), .morning)
        XCTAssertEqual(s.moment(atMinute: 10 * 60 + 29), .morning)
        XCTAssertEqual(s.moment(atMinute: 10 * 60 + 30), .day)
        XCTAssertEqual(s.moment(atMinute: 20 * 60 + 29), .day)
        XCTAssertEqual(s.moment(atMinute: 20 * 60 + 30), .evening)
        XCTAssertEqual(s.moment(atMinute: 23 * 60 + 29), .evening)
        XCTAssertEqual(s.moment(atMinute: 23 * 60 + 30), .night)
        XCTAssertEqual(s.moment(atMinute: 2 * 60 + 15), .night)
        XCTAssertEqual(s.moment(atMinute: 7 * 60 + 29), .night)
    }

    func testLateSleeperMidnightWrappingWorksCleanly() {
        // Wake 09:00, need 8h -> bedtime 01:00 (after midnight!), evening 22:00-01:00, night 01:00-09:00.
        let s = CircadianSchedule(wakeMinute: 9 * 60, sleepNeedMinutes: 8 * 60)
        XCTAssertEqual(s.bedtimeMinute, 1 * 60)
        XCTAssertEqual(s.eveningStartMinute, 22 * 60)
        XCTAssertEqual(s.moment(atMinute: 21 * 60 + 59), .day)
        XCTAssertEqual(s.moment(atMinute: 22 * 60), .evening)
        XCTAssertEqual(s.moment(atMinute: 0 * 60 + 30), .evening)
        XCTAssertEqual(s.moment(atMinute: 1 * 60), .night)
        XCTAssertEqual(s.moment(atMinute: 8 * 60 + 59), .night)
        XCTAssertEqual(s.moment(atMinute: 9 * 60), .morning)
        XCTAssertTrue(s.isInEveningWindow(0 * 60 + 30))
        XCTAssertFalse(s.isInEveningWindow(2 * 60))
    }

    func testPrioritizedCardKeysContainAllNineCardsForEveryMoment() {
        let allKeys = Set(CardFolding.cards.map(\.key))
        for moment in CircadianMoment.allCases {
            let ordered = moment.prioritizedCardKeys
            XCTAssertEqual(ordered.count, 9)
            XCTAssertEqual(Set(ordered), allKeys)
        }
        XCTAssertEqual(CircadianMoment.morning.prioritizedCardKeys.first, "Readiness")
        XCTAssertEqual(CircadianMoment.day.prioritizedCardKeys.first, "activity")
        XCTAssertEqual(CircadianMoment.evening.prioritizedCardKeys.first, "tags")
    }

    func testNightSanctuaryCopyAndBatteryNotice() {
        let s = CircadianSchedule(wakeMinute: 7 * 60 + 15, sleepNeedMinutes: 8 * 60)
        let normal = s.nightSanctuary(batteryPercent: 68, isCharging: false)
        XCTAssertEqual(normal.title, "Resting for the night")
        XCTAssertTrue(normal.subtitle.contains("07:15"))
        XCTAssertNil(normal.batteryNote)

        let low = s.nightSanctuary(batteryPercent: 18, isCharging: false)
        XCTAssertNotNil(low.batteryNote)
        XCTAssertTrue(low.batteryNote!.contains("18%"))

        let charging = s.nightSanctuary(batteryPercent: 18, isCharging: true)
        XCTAssertTrue(charging.subtitle.contains("charging"))
        XCTAssertNil(charging.batteryNote)
    }

    func testWidgetTransitionDatesProducesFourUpcomingTransitionsIn24Hours() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 8, minute: 0))!
        let s = CircadianSchedule(wakeMinute: 7 * 60 + 30, sleepNeedMinutes: 8 * 60)
        let dates = s.widgetTransitionDates(from: now, calendar: cal)
        XCTAssertEqual(dates.count, 4)
        XCTAssertEqual(dates, dates.sorted())
        XCTAssertTrue(dates.allSatisfy { $0 > now && $0.timeIntervalSince(now) <= 86_400 })
    }

    func testPersonalClockAmbientAndSmartNudgeHonorBedtimeWindow() {
        // Personal evening starts at 20:30 instead of hardcoded 18:00.
        XCTAssertEqual(AmbientLook.mood(look: .ambient, standing: .above, minuteOfDay: 19 * 60, eveningMinute: 20 * 60 + 30), .warm)
        XCTAssertEqual(AmbientLook.mood(look: .ambient, standing: .above, minuteOfDay: 20 * 60 + 30, eveningMinute: 20 * 60 + 30), .evening)

        // With bedtime 00:30 (wake 08:30), 23:00 is inside the personal pre-bed window (21:30-00:30),
        // even though it's past the old hardcoded 22:30 cutoff.
        let nudges = SmartNudgePolicy.evaluate(
            nowMinute: 23 * 60,
            wakeMinute: 8 * 60 + 30,
            batteryPercent: 18,
            bedtimeMinute: 0 * 60 + 30
        )
        XCTAssertEqual(nudges.map(\.kind), [.chargeBeforeBed])
    }

    func testFoldedCardSummariesProduceClearHeadlines() {
        let g = Wording.unitGap
        XCTAssertEqual(CardFolding.nightSummary(asleepMinutes: 389, inBedMinutes: 420), "6\(g)h\(g)29\(g)m asleep")
        XCTAssertEqual(CardFolding.nightSummary(asleepMinutes: nil, inBedMinutes: 435), "7\(g)h\(g)15\(g)m in bed")
        XCTAssertNil(CardFolding.nightSummary(asleepMinutes: nil, inBedMinutes: nil))

        XCTAssertEqual(CardFolding.vitalsSummary(restingHR: 51.4, hrv: 44.2), "51 bpm · 44 ms")
        XCTAssertEqual(CardFolding.vitalsSummary(restingHR: 51.4, hrv: nil), "51 bpm")
        XCTAssertNil(CardFolding.vitalsSummary(restingHR: nil, hrv: nil))

        XCTAssertEqual(CardFolding.throughTheDaySummary(stressCount: 18, hrvCount: 12, tempCount: 6), "36 readings")
        XCTAssertEqual(CardFolding.throughTheDaySummary(stressCount: 1, hrvCount: 0, tempCount: 0), "1 reading")
        XCTAssertNil(CardFolding.throughTheDaySummary(stressCount: 0, hrvCount: 0, tempCount: 0))

        XCTAssertEqual(CardFolding.timelineSummary(hasSleep: true, activeHours: 8), "Sleep · 8 active hours")
        XCTAssertEqual(CardFolding.timelineSummary(hasSleep: true, activeHours: 0), "Sleep recorded")
        XCTAssertNil(CardFolding.timelineSummary(hasSleep: false, activeHours: 0))
    }

    func testSampleTourIsSelfConsistentAndUsesWellnessWording() {
        let s = SampleTour.sample
        XCTAssertEqual(s.days.count, 7)
        // Battery must never contradict "Charge soon" (e.g., 100% + Charge soon).
        XCTAssertFalse(s.battery.chargeSoon)
        XCTAssertGreaterThan(s.battery.percent, 25)
        XCTAssertGreaterThan(s.battery.hoursLeft, 12)
        // Every active day has non-zero cardio load matching its steps.
        for day in s.days {
            if day.steps >= 4_000 {
                XCTAssertGreaterThan(day.cardioLoad, 0, day.iso)
            }
            XCTAssertFalse(day.headline.contains("\u{2014}"), day.iso)
        }
        // Includes at least one shorter night (< 7h) and one lighter day (< 5,000 steps).
        XCTAssertTrue(s.days.contains { $0.asleepMinutes < 420 })
        XCTAssertTrue(s.days.contains { $0.steps < 5_000 })

        let forbidden = ["diagnos", "disease", "illness", "treat", "symptom", "medical", "accura", "\u{2014}"]
        let texts = [s.morningNote, s.battery.statusLine, s.experiment.title,
                     s.experiment.progressLine, s.experiment.summaryLine,
                     SampleTour.tourBanner, SampleTour.privacyDisclosure]
            + CircadianMoment.allCases.map(\.headlinePrompt)
        for text in texts {
            let lower = text.lowercased()
            for word in forbidden {
                XCTAssertFalse(lower.contains(word), "\(text) contained \(word)")
            }
        }
    }
}
