import Foundation
import XCTest
@testable import RingDiaryCore

final class PersonalExperimentsTests: XCTestCase {
    private func makeDay(_ offset: Int) -> String {
        // 2026-10-01 is Thursday (IsoDay.weekday == 3: Mon=0...Sun=6)
        let base = IsoDay.days("2026-10-01")!
        return IsoDay.iso(base + offset)!
    }

    func testLateMealExperimentFindsClearDifferenceOver28Nights() {
        let start = makeDay(0)
        let exp = PersonalExperiment(tag: .lateMeal, startDay: start, targetDays: 28)

        var days: [String: [String]] = [:]
        var nights: [TagComparison.Night] = []
        // 12 nights with lateMeal (~415 min, RHR 61), 16 nights without (~460 min, RHR 57)
        for i in 0..<28 {
            let day = makeDay(i)
            let wakeDay = makeDay(i + 1)
            let isLate = i < 12
            days[day] = isLate ? [TagKind.lateMeal.rawValue] : [DayTagLog.nothing]
            let jitter = (i % 3) - 1 // -1, 0, +1 -> small natural spread
            let mins = (isLate ? 415 : 460) + jitter * 5
            let rhr = Double(isLate ? 61 : 57) + Double(jitter) * 0.5
            nights.append(TagComparison.Night(day: wakeDay, inBedMinutes: mins, restingHR: rhr))
        }

        let outcome = ExperimentEvaluator.evaluate(
            exp,
            log: DayTagLog(days: days),
            nights: nights,
            today: makeDay(28),
            lastNightIn: true
        )
        XCTAssertTrue(outcome.isComplete)
        XCTAssertEqual(outcome.daysElapsed, 28)
        XCTAssertEqual(outcome.taggedNights, 12)
        XCTAssertEqual(outcome.otherNights, 16)
        XCTAssertEqual(outcome.confidence, .clear)
        XCTAssertEqual(outcome.inBed?.direction, .lower)
        XCTAssertEqual(outcome.inBed?.difference, -45)
        XCTAssertEqual(outcome.restingHR?.direction, .higher)
        XCTAssertEqual(outcome.restingHR?.difference, 4)
        XCTAssertTrue(outcome.summaryLine.contains("Over 28 nights"), outcome.summaryLine)
        XCTAssertTrue(outcome.summaryLine.contains("less time in bed"), outcome.summaryLine)
        XCTAssertTrue(outcome.detailNote.contains("Resting heart rate averaged 4 bpm higher"), outcome.detailNote)
        XCTAssertTrue(outcome.detailNote.contains(ExperimentEvaluator.caveat), outcome.detailNote)
        XCTAssertFalse(outcome.summaryLine.contains("\u{2014}"))
        XCTAssertFalse(outcome.detailNote.contains("\u{2014}"))
    }

    func testEarlyExperimentRequestsMoreNightsAndRespectsLastNightIn() {
        let start = makeDay(0)
        let exp = PersonalExperiment(tag: .morningWalk, startDay: start, targetDays: 14)

        var days: [String: [String]] = [:]
        var nights: [TagComparison.Night] = []
        for i in 0..<8 {
            let day = makeDay(i)
            let wakeDay = makeDay(i + 1)
            days[day] = i < 4 ? [TagKind.morningWalk.rawValue] : [DayTagLog.nothing]
            nights.append(TagComparison.Night(day: wakeDay, inBedMinutes: 450, restingHR: 56))
        }
        // On day 8 (today), if lastNightIn is false, the night waking on day 8 (paired with day 7) does not count yet!
        let beforePull = ExperimentEvaluator.evaluate(
            exp,
            log: DayTagLog(days: days),
            nights: nights,
            today: makeDay(8),
            lastNightIn: false
        )
        XCTAssertEqual(beforePull.taggedNights, 4)
        XCTAssertEqual(beforePull.otherNights, 3)
        XCTAssertEqual(beforePull.confidence, .early)
        XCTAssertNil(beforePull.inBed)
        XCTAssertFalse(beforePull.isComplete)

        let afterPull = ExperimentEvaluator.evaluate(
            exp,
            log: DayTagLog(days: days),
            nights: nights,
            today: makeDay(8),
            lastNightIn: true
        )
        XCTAssertEqual(afterPull.taggedNights, 4)
        XCTAssertEqual(afterPull.otherNights, 4)
        XCTAssertEqual(afterPull.confidence, .moderate)
        XCTAssertEqual(afterPull.inBed?.direction, .aboutTheSame)
    }

    func testExperimentIgnoresNightsOutsideWindowAndInvalidLengths() {
        let exp = PersonalExperiment(tag: .alcohol, startDay: makeDay(10), targetDays: 14)
        let log = DayTagLog(days: [
            makeDay(5): [TagKind.alcohol.rawValue],     // before startDay -> ignored
            makeDay(10): [TagKind.alcohol.rawValue],    // valid
            makeDay(11): [TagKind.alcohol.rawValue],    // short nap (120m) -> ignored
            makeDay(12): [DayTagLog.nothing],           // valid
        ])
        let nights = [
            TagComparison.Night(day: makeDay(6), inBedMinutes: 420, restingHR: 60),
            TagComparison.Night(day: makeDay(11), inBedMinutes: 420, restingHR: 60),
            TagComparison.Night(day: makeDay(12), inBedMinutes: 120, restingHR: 60),
            TagComparison.Night(day: makeDay(13), inBedMinutes: 450, restingHR: 55),
        ]
        let out = ExperimentEvaluator.evaluate(exp, log: log, nights: nights, today: makeDay(15), lastNightIn: true)
        XCTAssertEqual(out.taggedNights, 1)
        XCTAssertEqual(out.otherNights, 1)
    }

    func testExperimentFileRoundTripAndDamagedPreservation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent(ExperimentFile.name)
        XCTAssertEqual(ExperimentFile.read(file), .none)

        var log = ExperimentLog()
        let started = log.start(tag: .lateCaffeine, startDay: "2026-11-01", targetDays: 14)
        XCTAssertEqual(log.experiments.count, 1)

        try ExperimentFile.save(log, to: file, was: .none)
        let loaded = ExperimentFile.read(file)
        XCTAssertEqual(loaded, .log(log))

        // Finish and save again
        log.finish(id: started.id, on: "2026-11-10")
        try ExperimentFile.save(log, to: file, was: loaded)
        XCTAssertEqual(ExperimentFile.read(file), .log(log))

        // Corrupt bytes -> read as .damaged, next save preserves original bytes in .damaged copy
        let bad = Data("not json".utf8)
        try bad.write(to: file)
        let damaged = ExperimentFile.read(file)
        XCTAssertEqual(damaged, .damaged(bad))
        try ExperimentFile.save(ExperimentLog(), to: file, was: damaged)
        XCTAssertEqual(try Data(contentsOf: ExperimentFile.damagedCopyURL(for: file)), bad)

        // Unreadable refuses to overwrite
        XCTAssertThrowsError(try ExperimentFile.save(log, to: file, was: .unreadable)) { err in
            XCTAssertEqual(err as? ExperimentFile.SaveError, .unreadableAtLoad)
        }
    }

    func testAllTemplatesAndWordingContainNoMedicalWordsOrEmDashes() {
        let forbidden = ["diagnos", "disease", "illness", "treat", "symptom", "medical", "doctor", "accura", "\u{2014}"]
        for t in ExperimentTemplate.curated {
            let joined = (t.title + " " + t.prompt).lowercased()
            for word in forbidden {
                XCTAssertFalse(joined.contains(word), "\(t.title) contained \(word)")
            }
        }
        let notices = [ExperimentEvaluator.caveat, ExperimentEvaluator.damagedNotice,
                       ExperimentEvaluator.unreadableNotice, ExperimentEvaluator.saveFailedNotice]
        for line in notices {
            for word in forbidden {
                XCTAssertFalse(line.lowercased().contains(word), "\(line) contained \(word)")
            }
        }
    }

    func testWeekendSkewSimpsonsParadoxIsFlaggedAndNeverCalledClear() {
        // Reproduces a 28-day weekend confounding scenario with overlap:
        // Within weekdays: 7h 00m (420 min) with or without morning walk (0 difference).
        // Within weekends: 8h 20m (500 min) with or without morning walk (0 difference).
        // Walks are clustered on weekends (7 of 8 weekend nights + 3 of 20 weekday nights = 10 tagged, 18 other),
        // creating a +52 min raw illusion despite zero within-day-type difference.
        let start = makeDay(0)
        let exp = PersonalExperiment(tag: .morningWalk, startDay: start, targetDays: 28)

        var days: [String: [String]] = [:]
        var nights: [TagComparison.Night] = []
        var weekendWalks = 0
        var weekdayWalks = 0
        for i in 0..<28 {
            let day = makeDay(i)
            let wakeDay = makeDay(i + 1)
            let isWeekend = StepPaceComparison.isWeekend(wakeDay)
            let hasWalk: Bool
            if isWeekend {
                hasWalk = weekendWalks < 7
                if hasWalk { weekendWalks += 1 }
            } else {
                hasWalk = weekdayWalks < 3
                if hasWalk { weekdayWalks += 1 }
            }
            days[day] = hasWalk ? [TagKind.morningWalk.rawValue] : [DayTagLog.nothing]
            let mins = isWeekend ? 500 : 420
            nights.append(TagComparison.Night(day: wakeDay, inBedMinutes: mins, restingHR: 56))
        }

        let outcome = ExperimentEvaluator.evaluate(
            exp,
            log: DayTagLog(days: days),
            nights: nights,
            today: makeDay(28),
            lastNightIn: true
        )
        XCTAssertEqual(outcome.taggedNights, 10)
        XCTAssertEqual(outcome.otherNights, 18)
        XCTAssertTrue(outcome.dayTypeConfounded)
        XCTAssertNotEqual(outcome.confidence, .clear)
        XCTAssertEqual(outcome.confidence, .moderate)
        XCTAssertEqual(outcome.inBed?.dayTypeConfounded, true)
        XCTAssertEqual(outcome.inBed?.matchedDifference, 0)
        XCTAssertEqual(outcome.inBed?.direction, .notClear)
        XCTAssertTrue(outcome.summaryLine.contains("mostly on weekends"), outcome.summaryLine)
        XCTAssertTrue(outcome.detailNote.contains("Most morning walk days fell on weekends."), outcome.detailNote)
        XCTAssertTrue(outcome.detailNote.contains("Comparing similar days shows little difference"), outcome.detailNote)
        XCTAssertFalse(outcome.summaryLine.contains("\u{2014}"))
        XCTAssertFalse(outcome.detailNote.contains("\u{2014}"))
    }

    func testGenuineEffectPresentOnBothWeekdaysAndWeekendsIsNotFlaggedAsConfounded() {
        // Walks still mostly happen on weekends, BUT morning walks genuinely add +45 min on BOTH
        // weekdays (465 vs 420) and weekends (545 vs 500). Matched difference is +45, so it is real.
        let start = makeDay(0)
        let exp = PersonalExperiment(tag: .morningWalk, startDay: start, targetDays: 28)

        var days: [String: [String]] = [:]
        var nights: [TagComparison.Night] = []
        var weekendWalks = 0
        var weekdayWalks = 0
        for i in 0..<28 {
            let day = makeDay(i)
            let wakeDay = makeDay(i + 1)
            let isWeekend = StepPaceComparison.isWeekend(wakeDay)
            let hasWalk: Bool
            if isWeekend {
                hasWalk = weekendWalks < 6
                if hasWalk { weekendWalks += 1 }
            } else {
                hasWalk = weekdayWalks < 4
                if hasWalk { weekdayWalks += 1 }
            }
            days[day] = hasWalk ? [TagKind.morningWalk.rawValue] : [DayTagLog.nothing]
            let base = isWeekend ? 500 : 420
            let mins = base + (hasWalk ? 45 : 0)
            nights.append(TagComparison.Night(day: wakeDay, inBedMinutes: mins, restingHR: 56))
        }

        let outcome = ExperimentEvaluator.evaluate(
            exp,
            log: DayTagLog(days: days),
            nights: nights,
            today: makeDay(28),
            lastNightIn: true
        )
        XCTAssertFalse(outcome.dayTypeConfounded)
        XCTAssertEqual(outcome.confidence, .clear)
        XCTAssertEqual(outcome.inBed?.direction, .higher)
        XCTAssertEqual(outcome.inBed?.matchedDifference, 45)
    }

    func testWakeDayStratificationPreservesMorningWalkPlus30mCounterexample() {
        // Antigravity #1 counterexample: 28-day morningWalk experiment with a genuine +30m effect.
        // Case A: Walks tagged on 3 Saturdays, 4 Sundays, and 3 Wednesdays (70% weekend tag-days,
        // but wake days are 3 Sun, 4 Mon, 3 Thu -> 30% weekend wake-days vs 27.8% in other nights).
        // Old tagDayIsWeekend check falsely saw a negative tag-weekend difference and marked it confounded.
        let start = makeDay(0)
        let exp = PersonalExperiment(tag: .morningWalk, startDay: start, targetDays: 28)

        var tagDays: [String: [String]] = [:]
        var tagNights: [TagComparison.Night] = []
        var satTags = 0, sunTags = 0, wedTags = 0
        for i in 0..<28 {
            let day = makeDay(i)
            let wakeDay = makeDay(i + 1)
            let tagWD = IsoDay.weekday(day)! // Mon=0 ... Fri=4, Sat=5, Sun=6
            let hasWalk: Bool
            if tagWD == 5 && satTags < 3 {
                hasWalk = true; satTags += 1
            } else if tagWD == 6 && sunTags < 4 {
                hasWalk = true; sunTags += 1
            } else if tagWD == 2 && wedTags < 3 {
                hasWalk = true; wedTags += 1
            } else {
                hasWalk = false
            }
            tagDays[day] = hasWalk ? [TagKind.morningWalk.rawValue] : [DayTagLog.nothing]
            let wakeIsWeekend = StepPaceComparison.isWeekend(wakeDay)
            let base = wakeIsWeekend ? 500 : 420
            tagNights.append(TagComparison.Night(day: wakeDay, inBedMinutes: base + (hasWalk ? 30 : 0), restingHR: 56))
        }

        let tagOutcome = ExperimentEvaluator.evaluate(
            exp,
            log: DayTagLog(days: tagDays),
            nights: tagNights,
            today: makeDay(28),
            lastNightIn: true
        )
        XCTAssertEqual(tagOutcome.taggedNights, 10)
        XCTAssertEqual(tagOutcome.otherNights, 18)
        XCTAssertFalse(tagOutcome.dayTypeConfounded)
        XCTAssertEqual(tagOutcome.confidence, .clear)
        XCTAssertEqual(tagOutcome.inBed?.direction, .higher)
        XCTAssertEqual(tagOutcome.inBed?.matchedDifference, 30)

        // Case B: Wake days themselves are 3 Saturdays, 4 Sundays, and 3 Wednesdays (70% weekend wake-days)
        // with the same genuine +30m effect on every walk night (even against a +120m weekend sleep-in).
        var wakeDaysMap: [String: [String]] = [:]
        var wakeNights: [TagComparison.Night] = []
        var satWake = 0, sunWake = 0, wedWake = 0
        for i in 0..<28 {
            let day = makeDay(i)
            let wakeDay = makeDay(i + 1)
            let wakeWD = IsoDay.weekday(wakeDay)!
            let hasWalk: Bool
            if wakeWD == 5 && satWake < 3 {
                hasWalk = true; satWake += 1
            } else if wakeWD == 6 && sunWake < 4 {
                hasWalk = true; sunWake += 1
            } else if wakeWD == 2 && wedWake < 3 {
                hasWalk = true; wedWake += 1
            } else {
                hasWalk = false
            }
            wakeDaysMap[day] = hasWalk ? [TagKind.morningWalk.rawValue] : [DayTagLog.nothing]
            let wakeIsWeekend = StepPaceComparison.isWeekend(wakeDay)
            let base = wakeIsWeekend ? 540 : 420
            wakeNights.append(TagComparison.Night(day: wakeDay, inBedMinutes: base + (hasWalk ? 30 : 0), restingHR: 56))
        }

        let wakeOutcome = ExperimentEvaluator.evaluate(
            exp,
            log: DayTagLog(days: wakeDaysMap),
            nights: wakeNights,
            today: makeDay(28),
            lastNightIn: true
        )
        XCTAssertEqual(wakeOutcome.taggedNights, 10)
        XCTAssertEqual(wakeOutcome.otherNights, 18)
        XCTAssertFalse(wakeOutcome.dayTypeConfounded)
        XCTAssertEqual(wakeOutcome.confidence, .clear)
        XCTAssertEqual(wakeOutcome.inBed?.direction, .higher)
        XCTAssertEqual(wakeOutcome.inBed?.matchedDifference, 30)
    }

    func testDisjointWeekdayWeekendGroupsSayTooFewSimilarDaysAndNeverAttributeToDayOfWeek() {
        // Codex #2: All 8 weekend wake nights have alcohol (500m, RHR 60) and all 20 weekday wake nights
        // do not (420m, RHR 56) -> zero within-stratum overlap (matchedDifference == nil).
        let start = makeDay(0)
        let exp = PersonalExperiment(tag: .alcohol, startDay: start, targetDays: 28)

        var days: [String: [String]] = [:]
        var nights: [TagComparison.Night] = []
        for i in 0..<28 {
            let day = makeDay(i)
            let wakeDay = makeDay(i + 1)
            let isWeekend = StepPaceComparison.isWeekend(wakeDay)
            days[day] = isWeekend ? [TagKind.alcohol.rawValue] : [DayTagLog.nothing]
            nights.append(TagComparison.Night(
                day: wakeDay,
                inBedMinutes: isWeekend ? 500 : 420,
                restingHR: isWeekend ? 60 : 56
            ))
        }

        let outcome = ExperimentEvaluator.evaluate(
            exp,
            log: DayTagLog(days: days),
            nights: nights,
            today: makeDay(28),
            lastNightIn: true
        )
        XCTAssertEqual(outcome.taggedNights, 8)
        XCTAssertEqual(outcome.otherNights, 20)
        XCTAssertTrue(outcome.dayTypeConfounded)
        XCTAssertEqual(outcome.confidence, .moderate)
        XCTAssertNil(outcome.inBed?.matchedDifference)
        XCTAssertNil(outcome.restingHR?.matchedDifference)
        XCTAssertTrue(outcome.detailNote.contains("different parts of the week"), outcome.detailNote)
        XCTAssertTrue(outcome.detailNote.contains("too few similar days to compare yet"), outcome.detailNote)
        XCTAssertFalse(outcome.detailNote.lowercased().contains("comparing similar days shows"), outcome.detailNote)
        XCTAssertFalse(outcome.detailNote.lowercased().contains("mostly explained by day of week"), outcome.detailNote)
        XCTAssertFalse(outcome.summaryLine.contains("\u{2014}"))
        XCTAssertFalse(outcome.detailNote.contains("\u{2014}"))
    }

    func testMinorityWeekendSkewNeverClaimsMostlyOnWeekends() {
        // pTagged = 4/10 = 0.40 <= 0.5 (only 4 weekend wake nights out of 10 tagged nights),
        // while all 14 logged untagged nights are weekdays (pOther = 0.0, skew = 0.40 >= 0.25;
        // the remaining 4 weekend days were left unlogged).
        let start = makeDay(0)
        let exp = PersonalExperiment(tag: .morningWalk, startDay: start, targetDays: 28)

        var days: [String: [String]] = [:]
        var nights: [TagComparison.Night] = []
        var weekendTagged = 0
        var weekdayTagged = 0
        for i in 0..<28 {
            let day = makeDay(i)
            let wakeDay = makeDay(i + 1)
            let isWeekend = StepPaceComparison.isWeekend(wakeDay)
            if isWeekend {
                if weekendTagged < 4 {
                    weekendTagged += 1
                    days[day] = [TagKind.morningWalk.rawValue]
                }
                // remaining 4 weekend days left unlogged so pOther == 0
            } else {
                if weekdayTagged < 6 {
                    weekdayTagged += 1
                    days[day] = [TagKind.morningWalk.rawValue]
                } else {
                    days[day] = [DayTagLog.nothing]
                }
            }
            nights.append(TagComparison.Night(day: wakeDay, inBedMinutes: isWeekend ? 520 : 420, restingHR: 56))
        }

        let outcome = ExperimentEvaluator.evaluate(
            exp,
            log: DayTagLog(days: days),
            nights: nights,
            today: makeDay(28),
            lastNightIn: true
        )
        XCTAssertEqual(outcome.taggedNights, 10)
        XCTAssertEqual(outcome.otherNights, 14)
        XCTAssertTrue(outcome.dayTypeConfounded)
        XCTAssertEqual(outcome.inBed?.matchedDifference, 0)
        XCTAssertTrue(outcome.summaryLine.contains("more often on weekends than your other days"), outcome.summaryLine)
        XCTAssertFalse(outcome.summaryLine.lowercased().contains("mostly on weekends"), outcome.summaryLine)
        XCTAssertTrue(outcome.detailNote.contains("Morning walk fell more often on weekends than your other days."), outcome.detailNote)
        XCTAssertFalse(outcome.detailNote.contains("Most "), outcome.detailNote)
    }

    func testRestingHROnlyConfoundingScopesNoteToRestingHRWithoutContradictingInBed() {
        // Time in bed has a genuine +45m effect on both weekdays and weekends (unconfounded),
        // while resting heart rate differs only by weekday (58 bpm) vs weekend (54 bpm) with 0 matched effect.
        let start = makeDay(0)
        let exp = PersonalExperiment(tag: .morningWalk, startDay: start, targetDays: 28)

        var days: [String: [String]] = [:]
        var nights: [TagComparison.Night] = []
        var weekendWalks = 0
        var weekdayWalks = 0
        for i in 0..<28 {
            let day = makeDay(i)
            let wakeDay = makeDay(i + 1)
            let isWeekend = StepPaceComparison.isWeekend(wakeDay)
            let hasWalk: Bool
            if isWeekend {
                hasWalk = weekendWalks < 7
                if hasWalk { weekendWalks += 1 }
            } else {
                hasWalk = weekdayWalks < 3
                if hasWalk { weekdayWalks += 1 }
            }
            days[day] = hasWalk ? [TagKind.morningWalk.rawValue] : [DayTagLog.nothing]
            let baseSleep = isWeekend ? 500 : 420
            let rhr: Double = isWeekend ? 54 : 58
            nights.append(TagComparison.Night(day: wakeDay, inBedMinutes: baseSleep + (hasWalk ? 45 : 0), restingHR: rhr))
        }

        let outcome = ExperimentEvaluator.evaluate(
            exp,
            log: DayTagLog(days: days),
            nights: nights,
            today: makeDay(28),
            lastNightIn: true
        )
        XCTAssertEqual(outcome.inBed?.dayTypeConfounded, false)
        XCTAssertEqual(outcome.inBed?.direction, .higher)
        XCTAssertEqual(outcome.restingHR?.dayTypeConfounded, true)
        XCTAssertEqual(outcome.restingHR?.matchedDifference, 0)
        XCTAssertTrue(outcome.dayTypeConfounded)
        XCTAssertEqual(outcome.confidence, .moderate)
        XCTAssertTrue(outcome.summaryLine.contains("more time in bed"), outcome.summaryLine)
        XCTAssertTrue(outcome.detailNote.contains("Comparing similar days shows little difference in resting heart rate"), outcome.detailNote)
        XCTAssertTrue(outcome.detailNote.contains("smaller when similar days are compared"), outcome.detailNote)
        XCTAssertFalse(outcome.detailNote.lowercased().contains("explained by day of week"), outcome.detailNote)
        XCTAssertFalse(outcome.summaryLine.contains("\u{2014}"))
        XCTAssertFalse(outcome.detailNote.contains("\u{2014}"))
    }
}
