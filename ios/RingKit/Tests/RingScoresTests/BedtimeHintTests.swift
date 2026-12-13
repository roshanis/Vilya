// The bedtime hint the iPhone's "Tonight's bedtime" line takes from the morning note and the Sleep line
// (docs/SCORES.md "Sleep debt and regularity"). Synthetic data only.
import RingTime
import XCTest
@testable import RingScores

final class BedtimeHintTests: XCTestCase {
    private let day = RingDay(iso: "2026-11-17")!

    /// A night that ended `back` days before `day`, going to bed at hour:minute (on the evening before when the
    /// hour is noon or later) and in bed for `inBed` minutes. Its stages run one after another from the start:
    /// half the light sleep, the deep, the REM, the rest of the light, then the awake minutes.
    private func night(_ back: Int, bed hour: Int, _ minute: Int, inBed: Int,
                       light: Int = 260, deep: Int = 80, rem: Int = 100, awake: Int = 20) -> SleepRecord {
        let end = day.adding(days: -back)!
        let start = WallMinute(day: hour < 12 ? end : end.adding(days: -1)!, hour: hour, minute: minute)!
        var t = start
        var stages: [SleepStage] = []
        for (stage, m) in [("light", light / 2), ("deep", deep), ("rem", rem), ("light", light - light / 2),
                           ("awake", awake)] where m > 0 {
            stages.append(SleepStage(start: t, stage: stage, minutes: m))
            t = t.adding(minutes: m)!
        }
        return SleepRecord(start: start, end: start.adding(minutes: inBed)!, stages: stages)
    }

    /// The page for `day`, with these nights by how many days before it each ended.
    private func page(_ nights: [Int: SleepRecord]) -> DashboardDay {
        let byDay = Dictionary(uniqueKeysWithValues: nights.map { (day.adding(days: -$0.key)!, $0.value) })
        return DashboardDay.compute(day: day) { d in
            var m = DayMetrics(date: d)
            m.sleep = byDay[d]
            return m
        }
    }

    /// Last night from 00:45 to 08:45, after 10 nights of going to bed at 00:30 (while personal timing
    /// is still learning its 14-night window and uses the 00:00-04:00 fallback). The note finds bedtime
    /// and length about the same as usual and suggests nothing; the Sleep line is held back by the late
    /// bedtime only (its timing part is 78), with no "Aim for an earlier bedtime tonight.". The hint is
    /// still `.earlier`, so the bedtime line never shows a time later than the 00:45 the Sleep card calls
    /// late.
    func testALateBedtimeOnTheSleepCard() {
        var nights = [0: night(0, bed: 0, 45, inBed: 480)]
        for back in 1...10 { nights[back] = night(back, bed: 0, 30, inBed: 480) }
        let p = page(nights)
        XCTAssertEqual(p.scores.sleep.parts.map(\.name),
                       ["total", "efficiency", "deep", "rem", "restfulness", "timing"])
        XCTAssertEqual(p.scores.sleep.parts.map(\.value), [100, 100, 100, 100, 93, 78])
        XCTAssertEqual(p.insights.sleep, "7h 20m asleep. Held back by late or irregular bedtime.")
        XCTAssertEqual(p.noteSuggestion, "none")
        XCTAssertEqual(p.bedtimeHint, .earlier)
        // The same night from 00:00 has its middle at 04:00, which the timing part counts in full: nothing
        // about bedtime.
        nights[0] = night(0, bed: 0, 0, inBed: 480)
        let early = page(nights)
        XCTAssertEqual(early.insights.sleep, "7h 20m asleep. Solid on every contributor.")
        XCTAssertEqual(early.noteSuggestion, "none")
        XCTAssertEqual(early.bedtimeHint, BedtimeHint.none)
    }

    /// With 34 prior steady nights going to bed at 00:30 (usual midpoint 04:30), personal timing takes over:
    /// a night from 00:45 (midpoint 04:45, 15 min from usual) gets full timing marks and no bedtime hint,
    /// whereas shifting 2 hours later (02:30 -> midpoint 06:30, 75 min past the 45-min grace) lowers timing
    /// to 62 (half-to-even from 62.5) and triggers the note's `.usualTime` hint.
    func testThirtyFourSteadyLateNightsUsePersonalMidpoint() {
        var nights = [0: night(0, bed: 0, 45, inBed: 480)]
        for back in 1...34 { nights[back] = night(back, bed: 0, 30, inBed: 480) }
        let steady = page(nights)
        XCTAssertEqual(steady.scores.sleep.parts.map(\.value), [100, 100, 100, 100, 93, 100])
        XCTAssertEqual(steady.insights.sleep, "7h 20m asleep. Solid on every contributor.")
        XCTAssertEqual(steady.noteSuggestion, "none")
        XCTAssertEqual(steady.bedtimeHint, BedtimeHint.none)

        nights[0] = night(0, bed: 2, 30, inBed: 480)
        let shifted = page(nights)
        XCTAssertEqual(shifted.scores.sleep.part("timing"), 62)
        XCTAssertEqual(shifted.noteSuggestion, NoteFacts.usualBedtime)
        XCTAssertEqual(shifted.bedtimeHint, .usualTime)
    }

    func testTheNoteComesFirst() {
        let record = night(0, bed: 2, 0, inBed: 300)
        let weak = Score(score: 55, parts: [ScorePart(name: "total", value: 50), ScorePart(name: "timing", value: 40)])
        XCTAssertEqual(Scores.bedtimeHint(noteSuggestion: NoteFacts.usualBedtime, sleep: weak, sleepRecord: record),
                       .usualTime)
        XCTAssertEqual(Scores.bedtimeHint(noteSuggestion: NoteFacts.earlierNight, sleep: .empty, sleepRecord: nil),
                       .earlier)
        XCTAssertEqual(Scores.bedtimeHint(noteSuggestion: "none", sleep: weak, sleepRecord: record), .earlier)
        // No record, or no score: the Sleep line says "No sleep recorded", nothing about bedtime.
        XCTAssertEqual(Scores.bedtimeHint(noteSuggestion: "none", sleep: weak, sleepRecord: nil), BedtimeHint.none)
        XCTAssertEqual(Scores.bedtimeHint(noteSuggestion: "none", sleep: .empty, sleepRecord: record), BedtimeHint.none)
        // Only the two weakest parts under 80 count, as the line names them: a low timing part third from the
        // bottom says nothing.
        let third = Score(score: 60, parts: [ScorePart(name: "deep", value: 10),
                                             ScorePart(name: "efficiency", value: 20),
                                             ScorePart(name: "timing", value: 30)])
        XCTAssertEqual(Scores.sleepLowParts(third).map(\.name), ["deep", "efficiency"])
        XCTAssertEqual(Scores.bedtimeHint(noteSuggestion: "none", sleep: third, sleepRecord: record), BedtimeHint.none)
    }

    /// Whatever the night, with no suggestion from the note the hint is `.earlier` exactly when the Sleep line
    /// says "Aim for an earlier bedtime tonight." or names a late or irregular bedtime.
    func testTheHintFollowsTheSleepLinesWords() {
        // Shares of the time in bed: light, deep, REM, awake.
        let mixes: [(Double, Double, Double, Double)] = [(0.55, 0.17, 0.21, 0.04), (0.70, 0.04, 0.21, 0.04),
                                                         (0.70, 0.17, 0.05, 0.04), (0.40, 0.12, 0.13, 0.30),
                                                         (0.60, 0.15, 0.20, 0.00)]
        var earlier = 0, none = 0
        for (hour, minute) in [(20, 30), (22, 0), (23, 30), (0, 45), (2, 0), (3, 30), (5, 0)] {
            for inBed in [240, 400, 480, 560, 700] {
                for (l, d, r, a) in mixes {
                    func share(_ f: Double) -> Int { Int(Double(inBed) * f) }
                    let n = night(0, bed: hour, minute, inBed: inBed, light: share(l), deep: share(d), rem: share(r),
                                  awake: share(a))
                    let daily = Scores.daily(day: day) { d in
                        var m = DayMetrics(date: d)
                        if d == self.day { m.sleep = n }
                        return m
                    }
                    let line = Scores.insights(daily, sleepRecord: n).sleep
                    let says = line.contains(Scores.earlierBedtime) || line.contains(Scores.lateOrIrregularBedtime)
                    let hint = Scores.bedtimeHint(noteSuggestion: "none", sleep: daily.sleep, sleepRecord: n)
                    XCTAssertEqual(hint, says ? .earlier : BedtimeHint.none, line)
                    if says { earlier += 1 } else { none += 1 }
                }
            }
        }
        // Both kinds of night were seen.
        XCTAssertGreaterThan(earlier, 20)
        XCTAssertGreaterThan(none, 20)
    }
}
