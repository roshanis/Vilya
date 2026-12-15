import Foundation
import XCTest
@testable import RingDiaryCore

final class PersonalExperimentsTests: XCTestCase {
    private func makeDay(_ offset: Int) -> String {
        // 2026-10-01 is day 0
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
        // Reproduces a 28-day weekend confounding scenario:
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
        XCTAssertTrue(outcome.detailNote.contains("Comparing similar days"), outcome.detailNote)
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
}
