import Foundation
import XCTest
@testable import RingDiaryCore

final class CircadianMomentTests: XCTestCase {
    func testDefaultScheduleDividesDayIntoFourPersonalMoments() {
        // Default wake 07:30, need 8h -> bedtime 23:30, morning 07:30-10:30, day 10:30-20:30,
        // evening 20:30-23:29, night 23:30-07:29.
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
        // Wake 09:00, need 8h -> bedtime 01:00 (after midnight), evening [22:00, 01:00), night [01:00, 09:00).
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
        XCTAssertFalse(s.isInEveningWindow(1 * 60))
        XCTAssertFalse(s.isInEveningWindow(2 * 60))
    }

    func testNightSanctuaryMutualExclusionPrecedenceAndDayOrBackgroundReset() {
        let s = CircadianSchedule(wakeMinute: 7 * 60 + 30, sleepNeedMinutes: 8 * 60)
        let nightMin = 23 * 60 + 45
        var reveal = NightSanctuaryRevealState()

        // 1. Before reveal: during night on Today, Night Sanctuary replaces Today's details.
        XCTAssertEqual(
            s.todayPresentation(atMinute: nightMin, currentDay: "2026-12-15", isToday: true, revealState: reveal),
            .nightSanctuary
        )
        // Past days and sample/demo mode never hide details behind Night Sanctuary.
        XCTAssertEqual(
            s.todayPresentation(atMinute: nightMin, currentDay: "2026-12-15", isToday: false, revealState: reveal),
            .dayDetails
        )
        XCTAssertEqual(
            s.todayPresentation(atMinute: nightMin, currentDay: "2026-12-15", isToday: true, isDemo: true, revealState: reveal),
            .dayDetails
        )

        // 2. Privacy mode (P2) and Check-in-first (V4) always take precedence ahead of Night Sanctuary.
        XCTAssertEqual(
            s.todayPresentation(atMinute: nightMin, currentDay: "2026-12-15", isToday: true,
                                privacyMode: true, checkInWaiting: true, revealState: reveal),
            .privacyCovered
        )
        XCTAssertEqual(
            s.todayPresentation(atMinute: nightMin, currentDay: "2026-12-15", isToday: true,
                                privacyMode: false, checkInWaiting: true, revealState: reveal),
            .checkInWaiting
        )

        // 3. After reveal ("Show today's details"): reveals Today's scores and cards.
        reveal.reveal(forDay: "2026-12-15")
        XCTAssertTrue(reveal.showNightDetails)
        XCTAssertEqual(
            s.todayPresentation(atMinute: nightMin, currentDay: "2026-12-15", isToday: true, revealState: reveal),
            .dayDetails
        )
        // Privacy mode still covers everything even after Night Sanctuary was revealed.
        XCTAssertEqual(
            s.todayPresentation(atMinute: nightMin, currentDay: "2026-12-15", isToday: true,
                                privacyMode: true, revealState: reveal),
            .privacyCovered
        )

        // 4. Calendar day rollover resets showNightDetails back to false.
        XCTAssertEqual(
            s.todayPresentation(atMinute: 0 * 60 + 15, currentDay: "2026-12-16", isToday: true, revealState: reveal),
            .nightSanctuary
        )
        reveal.resetForCalendarDayChange(currentDay: "2026-12-16")
        XCTAssertFalse(reveal.showNightDetails)
        XCTAssertNil(reveal.revealedDay)

        // 5. Leaving active scenePhase (backgrounding) resets showNightDetails back to false.
        reveal.reveal(forDay: "2026-12-16")
        XCTAssertTrue(reveal.showNightDetails)
        reveal.resetOnLeaveActive()
        XCTAssertFalse(reveal.showNightDetails)
        XCTAssertEqual(
            s.todayPresentation(atMinute: 0 * 60 + 30, currentDay: "2026-12-16", isToday: true, revealState: reveal),
            .nightSanctuary
        )
    }

    func testNightSanctuaryNeutralWordingChargeSoonWarningAndRedactedSpokenSuppression() {
        let s = CircadianSchedule(wakeMinute: 7 * 60 + 15, sleepNeedMinutes: 8 * 60)

        // Unknown live link/charger state: neutral copy, never claiming "charging" or "recording".
        let normal = s.nightSanctuary(batteryPercent: 68)
        XCTAssertEqual(normal.title, "Resting for the night")
        XCTAssertTrue(normal.subtitle.contains("07:15"))
        XCTAssertFalse(normal.subtitle.lowercased().contains("charging"))
        XCTAssertFalse(normal.subtitle.lowercased().contains("recording"))
        XCTAssertNil(normal.batteryNote)

        // Explicit regression test for "Charge soon. At 12%..." and low battery 12%:
        // must NEVER be misread as charging, and must emit the low-battery warnings!
        let chargeSoonText = "Charge soon. At 12%, about 4 hours left."
        XCTAssertTrue(chargeSoonText.lowercased().contains("charg"))
        let lowSanctuary = s.nightSanctuary(batteryPercent: 12)
        XCTAssertFalse(lowSanctuary.subtitle.lowercased().contains("charging"))
        XCTAssertNotNil(lowSanctuary.batteryNote)
        XCTAssertTrue(lowSanctuary.batteryNote!.contains("12%"))

        let eveningNudges = SmartNudgePolicy.evaluate(
            nowMinute: 21 * 60,
            wakeMinute: s.wakeMinute,
            batteryPercent: 12,
            hoursLeft: 4.0,
            schedule: s
        )
        XCTAssertEqual(eveningNudges.map(\.kind), [.chargeBeforeBed])
        XCTAssertTrue(eveningNudges[0].message.contains("12%"))

        // Explicit live charging == true suppresses low-battery warning and states charging.
        let charging = s.nightSanctuary(batteryPercent: 12, isCharging: true)
        XCTAssertTrue(charging.subtitle.contains("charging"))
        XCTAssertNil(charging.batteryNote)

        // Placeholder redaction suppresses wake time and battery details from spoken summary.
        XCTAssertEqual(lowSanctuary.spokenSummary(redacted: true), "Resting for the night")
        XCTAssertFalse(lowSanctuary.spokenSummary(redacted: true).contains("12%"))
        XCTAssertFalse(lowSanctuary.spokenSummary(redacted: true).contains("07:15"))
        XCTAssertTrue(lowSanctuary.spokenSummary(redacted: false).contains("12%"))
    }

    func testHalfOpenEveningWindowAndExactBedtimeBoundaryPreventDuplicateBatteryAlerts() {
        // Wake 07:30, need 8h -> bedtime 23:30, evening window [20:30, 23:30).
        let s = CircadianSchedule(wakeMinute: 7 * 60 + 30, sleepNeedMinutes: 8 * 60)
        XCTAssertEqual(s.bedtimeMinute, 23 * 60 + 30)

        // One minute before bedtime (23:29): strictly in .evening, SmartNudgePolicy fires.
        let oneMinBeforeBed = 23 * 60 + 29
        XCTAssertEqual(s.moment(atMinute: oneMinBeforeBed), .evening)
        XCTAssertTrue(s.isInEveningWindow(oneMinBeforeBed))
        XCTAssertEqual(
            SmartNudgePolicy.evaluate(nowMinute: oneMinBeforeBed, wakeMinute: s.wakeMinute, batteryPercent: 15, schedule: s).map(\.kind),
            [.chargeBeforeBed]
        )

        // Exact bedtimeMinute (23:30): strictly in .night, isInEveningWindow is false, no duplicate SmartNudge!
        let atBedtime = s.bedtimeMinute
        XCTAssertEqual(s.moment(atMinute: atBedtime), .night)
        XCTAssertFalse(s.isInEveningWindow(atBedtime))
        XCTAssertTrue(
            SmartNudgePolicy.evaluate(nowMinute: atBedtime, wakeMinute: s.wakeMinute, batteryPercent: 15, schedule: s).isEmpty
        )

        // Midnight-wrapping schedule: wake 08:30, need 8h -> bedtime 00:30, evening [21:30, 00:30).
        let late = CircadianSchedule(wakeMinute: 8 * 60 + 30, sleepNeedMinutes: 8 * 60)
        XCTAssertEqual(late.bedtimeMinute, 0 * 60 + 30)
        XCTAssertEqual(
            SmartNudgePolicy.evaluate(nowMinute: 23 * 60, wakeMinute: late.wakeMinute, batteryPercent: 18, schedule: late).map(\.kind),
            [.chargeBeforeBed]
        )
        XCTAssertEqual(
            SmartNudgePolicy.evaluate(nowMinute: 0 * 60 + 29, wakeMinute: late.wakeMinute, batteryPercent: 18, schedule: late).map(\.kind),
            [.chargeBeforeBed]
        )
        XCTAssertTrue(
            SmartNudgePolicy.evaluate(nowMinute: 0 * 60 + 30, wakeMinute: late.wakeMinute, batteryPercent: 18, schedule: late).isEmpty
        )
    }

    func testFoldedCardSummariesGuardNonFiniteVitalsAndHonorCounts() {
        let g = Wording.unitGap
        let start = Date(timeIntervalSince1970: 1_765_000_000)
        let end = start.addingTimeInterval(435 * 60 + 20) // rounds to 435 min, matching LastNightCard
        let roundedInBed = Int((end.timeIntervalSince(start) / 60).rounded())
        XCTAssertEqual(CardFolding.nightSummary(asleepMinutes: 389, inBedMinutes: roundedInBed), "6\(g)h\(g)29\(g)m asleep")
        XCTAssertEqual(CardFolding.nightSummary(asleepMinutes: nil, inBedMinutes: roundedInBed), "7\(g)h\(g)15\(g)m in bed")
        XCTAssertNil(CardFolding.nightSummary(asleepMinutes: nil, inBedMinutes: nil))

        XCTAssertEqual(CardFolding.vitalsSummary(restingHR: 51.4, hrv: 44.2), "51 bpm · 44 ms")
        XCTAssertEqual(CardFolding.vitalsSummary(restingHR: 51.4, hrv: nil), "51 bpm")
        XCTAssertNil(CardFolding.vitalsSummary(restingHR: nil, hrv: nil))
        // Non-finite values (.infinity, -.infinity, .nan) must never trap Int(...) rounding.
        XCTAssertNil(CardFolding.vitalsSummary(restingHR: .infinity, hrv: .nan))
        XCTAssertNil(CardFolding.vitalsSummary(restingHR: -.infinity, hrv: .infinity))
        XCTAssertEqual(CardFolding.vitalsSummary(restingHR: .infinity, hrv: 44.2), "44 ms")
        XCTAssertEqual(CardFolding.vitalsSummary(restingHR: 51.4, hrv: .nan), "51 bpm")

        // When Hide stress is on, callers pass 0 for stressCount so hidden readings are not counted.
        XCTAssertEqual(CardFolding.throughTheDaySummary(stressCount: 18, hrvCount: 12, tempCount: 6), "36 readings")
        XCTAssertEqual(CardFolding.throughTheDaySummary(stressCount: 0, hrvCount: 12, tempCount: 6), "18 readings")
        XCTAssertEqual(CardFolding.throughTheDaySummary(stressCount: 1, hrvCount: 0, tempCount: 0), "1 reading")
        XCTAssertNil(CardFolding.throughTheDaySummary(stressCount: 0, hrvCount: 0, tempCount: 0))

        XCTAssertEqual(CardFolding.timelineSummary(hasSleep: true, activeHours: 8), "Sleep · 8 active hours")
        XCTAssertEqual(CardFolding.timelineSummary(hasSleep: true, activeHours: 0), "Sleep recorded")
        XCTAssertNil(CardFolding.timelineSummary(hasSleep: false, activeHours: 0))
    }

    func testSampleTourIsSelfConsistentUsesUnitGapAndWellnessWording() {
        let s = SampleTour.sample
        XCTAssertEqual(s.days.count, 7)
        XCTAssertGreaterThan(s.battery.percent, 25)
        // Includes at least one shorter night (< 7h) and one lighter day (< 5,000 steps).
        XCTAssertTrue(s.days.contains { $0.asleepMinutes < 420 })
        XCTAssertTrue(s.days.contains { $0.steps < 5_000 })

        // Naming & copy checks: Raavu, no open-Bluetooth note on SetupView, unitGap in duration literals.
        XCTAssertTrue(SampleTour.tourBanner.contains("Raavu"))
        XCTAssertFalse(SampleTour.privacyDisclosure.lowercased().contains("bluetooth"))
        let g = Wording.unitGap
        XCTAssertTrue(s.experiment.summaryLine.contains("24\(g)m"))
        XCTAssertTrue(s.experiment.summaryLine.contains("7\(g)h\(g)02\(g)m"))
        XCTAssertTrue(s.experiment.summaryLine.contains("7\(g)h\(g)26\(g)m"))

        let forbidden = ["diagnos", "disease", "illness", "treat", "symptom", "medical", "accura", "\u{2014}"]
        let texts = [s.today.headline, s.battery.statusLine, s.experiment.title,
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
