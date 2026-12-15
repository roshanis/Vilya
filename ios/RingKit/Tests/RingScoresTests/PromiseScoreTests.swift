import XCTest
import RingTime
@testable import RingScores

/// The promises in docs/PROMISES.md on the phone, with answers worked out by hand and synthetic
/// histories: no generated answers or files. Adapted from Codex's IPhonePromiseTests (vilya PR 71)
/// to the combined list. Each test name carries the promises it checks.
final class PromiseScoreTests: XCTestCase {
    private let day = RingDay(iso: "2026-11-30")!

    /// A steady history followed by a configurable run. The oldest day can be cut off.
    private func history(_ count: Int, days: Int = 60, hr: Double? = 60, hrv: Double? = 34,
                         temp: Double? = 35) -> (RingDay) -> DayMetrics {
        let start = day.adding(days: -days)!
        let boundary = day.adding(days: -count)!
        return { d in
            if d <= start { return DayMetrics(date: d) }
            return DayMetrics(date: d, restingHR: d > boundary ? hr : 55,
                              hrvNight: d > boundary ? hrv : 40, tempNight: d > boundary ? temp : 35)
        }
    }

    func test_S3_S13_recordedZeroSurvivesTheDashboardAndNote() {
        let read = { (d: RingDay) -> DayMetrics in
            let back = self.day.days(since: d)
            return DayMetrics(date: d, steps: (1...8).contains(back) ? (back - 1) * 1000 : nil)
        }
        let history = DashboardDay.days(through: day, count: 10, metricsFor: read)
        let prior = history.dropLast().compactMap { $0.scores.activity.score }
        XCTAssertEqual(prior.sorted(), [0, 10, 20, 30, 40, 50, 60, 70])
        XCTAssertEqual(Py.median(prior), 35)
        let note = MorningNote.compute(today: day, metricsFor: read)
        XCTAssertEqual(note.facts.stepsYesterday, "recorded")
        XCTAssertEqual(note.values.stepsYesterday, "0 steps")
        XCTAssertNil(history.last?.scores.readiness.part("activity_balance"))
    }

    func test_S4_progressCountsTheMostCompleteSingleSignal() {
        let hrv = DayMetrics(date: day, hrvNight: 40)
        let temp = DayMetrics(date: day, tempNight: 35)
        let hr = DayMetrics(date: day, restingHR: 55)
        for (prior, count) in [([hrv, hrv], 2), ([temp, temp, temp], 3), ([hrv, hr, temp], 1)] {
            let result = Scores.readinessScore(today: hr, baseline: Scores.baseline(prior),
                                               sleep: 70, previousSteps: nil)
            XCTAssertEqual(result.nights, count)
            XCTAssertEqual(result.calibrating, count < 3)
        }
    }

    func test_S1_S2_S3_boundsRepeatabilityAndMissingParts() {
        for steps in [nil, -1, 0, 1000, 10000, 400000] as [Int?] {
            for hours in [nil, 0, 1, 10, 24] as [Int?] {
                let read = { (d: RingDay) in DayMetrics(date: d, steps: steps, activeHours: hours) }
                let a = Scores.daily(day: day, metricsFor: read)
                XCTAssertEqual(a, Scores.daily(day: day, metricsFor: read))
                let noSteps = steps.map { $0 < 0 } ?? true   // below 0 is no reading (S3)
                XCTAssertEqual(a.activity.part("steps") == nil, noSteps)
                XCTAssertEqual(a.activity.part("movement") == nil, hours == nil)
                XCTAssertEqual(a.activity.score == nil, noSteps && hours == nil)
                if hours == nil { XCTAssertEqual(a.activity.score, a.activity.part("steps")) }
                XCTAssertNil(a.sleep.score)
                XCTAssertNil(a.readiness.score)
                for n in a.activity.parts.map(\.value) + [a.activity.score].compactMap({ $0 }) {
                    XCTAssertTrue((0...100).contains(n))
                }
            }
        }
        // Exercise bounds and missing ingredients beyond the fixed examples below.
        for i in 0..<64 {
            let start = day.midnight
            let length = 6 * i + 180
            let night = SleepRecord(start: start, end: start.adding(minutes: length)!,
                                    stages: [SleepStage(start: start, stage: "light", minutes: length)])
            let sleep = Scores.sleepScore(night)
            let r = Scores.readinessScore(today: DayMetrics(date: day, restingHR: Double(i + 30),
                hrvNight: i.isMultiple(of: 2) ? nil : Double(i), tempNight: 35 + Double(i) / 100),
                baseline: Baseline(restingHR: 55, hrvNight: 40, tempNight: 35),
                sleep: sleep.score, previousSteps: nil)
            let values = sleep.parts.map(\.value) + r.parts.map(\.value) + [sleep.score, r.score].compactMap { $0 }
            XCTAssertTrue(values.allSatisfy { (0...100).contains($0) })
            XCTAssertEqual(r.parts.contains { $0.name == "hrv" }, !i.isMultiple(of: 2))
        }
        let read = history(5)
        XCTAssertEqual(BodyDrift.compute(day: day, metricsFor: read), BodyDrift.compute(day: day, metricsFor: read))
    }

    func test_S4_learningActivityAndNormalRange() {
        for count in [2, 3, 4, 6, 7, 8] {
            let r = Scores.daily(day: day) { d in
                guard d >= self.day.adding(days: -count)! else { return DayMetrics(date: d) }
                return DayMetrics(date: d, steps: 8000, restingHR: 55)
            }.readiness
            XCTAssertEqual(r.calibrating, count < 3)
            XCTAssertEqual(r.part("activity_balance") != nil, count >= 7)
        }
        for recent in [2, 3, 4] {
            for base in [20, 21, 22] {
                let values: [Double?] = (0..<35).map { $0 < recent || (7..<(7 + base)).contains($0) ? 50 : nil }
                for kind in NormalRangeKind.allCases {
                    XCTAssertEqual(Scores.normalRange(kind, nights: values).state.isEstablished, recent >= 3 && base >= 21)
                }
            }
        }
    }

    func test_S10_learningHRVUsesTheSamePercentageAtDifferentBaselines() {
        for usual in [25.0, 80.0] {
            for (factor, expected) in [(0.1, 0), (0.8, 61), (0.85, 67), (1.0, 85), (1.125, 100), (1.5, 100)] {
                let result = Scores.daily(day: day) { d in
                    guard d >= self.day.adding(days: -3)! else { return DayMetrics(date: d) }
                    return DayMetrics(date: d, hrvNight: d == self.day ? usual * factor : usual)
                }.readiness
                XCTAssertEqual(result.ranges?.hrv.method, .fourteenDay)
                XCTAssertEqual(result.part("hrv"), expected)
                XCTAssertEqual(result.score, expected)
            }
        }
    }

    func test_S5_handWorkedExamples() {
        // Activity: 50 at 60% plus 80 at 40%. Readiness: only two 25-weight parts,
        // 85 for unchanged heart rate and 70 for HRV down 12.5%. 77.5 rounds to 78.
        let r = Scores.daily(day: day) { d in
            guard d >= self.day.adding(days: -3)! else { return DayMetrics(date: d) }
            return DayMetrics(date: d, steps: d == self.day ? 5000 : nil, activeHours: 8,
                       restingHR: 55, hrvNight: d == self.day ? 35 : 40)
        }
        XCTAssertEqual(r.activity.score, 62)
        XCTAssertEqual(r.readiness.parts, [ScorePart(name: "resting_hr", value: 85), ScorePart(name: "hrv", value: 70)])
        XCTAssertEqual(r.readiness.score, 78)
        let start = day.midnight
        let night = SleepRecord(start: start, end: start.adding(minutes: 480)!,
                                stages: [SleepStage(start: start, stage: "light", minutes: 480)])
        // Full duration, efficiency, restfulness and timing. No deep or REM minutes.
        XCTAssertEqual(Scores.sleepScore(night).score, 70)
    }

    func test_S6_invalidReadingsNeverBecomeEvidence() {
        for bad in [0, -5, Double.nan, .infinity, -.infinity] {
            func invalid(_ d: RingDay) -> DayMetrics {
                DayMetrics(date: d, restingHR: bad, hrvNight: d == day ? 45 : bad, tempNight: bad)
            }
            let r = Scores.daily(day: day, metricsFor: invalid).readiness
            XCTAssertTrue(r.calibrating)
            XCTAssertEqual(r.nights, 0)
            XCTAssertNil(r.score)
            XCTAssertNil(DayBaseline.compute(day: day, metricsFor: invalid).hrvNight)
            XCTAssertEqual(Scores.tempTolerance(Array(repeating: bad, count: 28)), 0.20)
            XCTAssertNil(BodyDrift.compute(day: day, metricsFor: history(3, hrv: bad)))
            XCTAssertNil(BodyDrift.signalsOff(day: day, metricsFor: invalid))
            let allBad = DayMetrics(date: day, restingHR: bad, hrvNight: bad, tempNight: bad)
            let base = Baseline(restingHR: 55, hrvNight: 40, tempNight: 35)
            XCTAssertNil(Scores.readinessScore(today: allBad, baseline: base, sleep: nil, previousSteps: nil).score)
        }
    }

    func test_S7_N9_noFutureReadsOrNudgePenalty() {
        let read = history(5)
        func checked(_ d: RingDay) -> DayMetrics {
            XCTAssertLessThanOrEqual(d, day)
            return read(d)
        }
        let direct = Scores.daily(day: day, metricsFor: checked)
        let shown = DashboardDay.compute(day: day, metricsFor: checked)
        XCTAssertNotNil(shown.drift)
        XCTAssertEqual(shown.scores, direct)
        XCTAssertEqual(Scores.daily(day: day, metricsFor: checked), direct)
    }

    func test_S8_unreadableMinutesStayUnknown() {
        let start = day.midnight
        let unknown = SleepStage(start: start, stage: "unreadable", minutes: 45)
        let light = SleepStage(start: start.adding(minutes: 45)!, stage: "light", minutes: 300)
        let mixed = Scores.stageMinutes([unknown, light])
        XCTAssertEqual(Scores.asleepMinutes(mixed), 300)
        XCTAssertNil(mixed["awake"])
        XCTAssertEqual(mixed["unreadable"], 45)
        let record = SleepRecord(start: start, end: start.adding(minutes: 45)!, stages: [unknown])
        XCTAssertNil(Scores.sleepScore(record).score)
    }

    func test_S8_sleepInsightDistinguishesAnUnreadableSessionFromMissingSleep() {
        let start = day.midnight
        func dashboard(_ record: SleepRecord?) -> DashboardDay {
            DashboardDay.compute(day: day) { d in DayMetrics(date: d, sleep: d == self.day ? record : nil) }
        }
        let unknown = SleepStage(start: start.adding(minutes: 360)!, stage: "0x05", minutes: 120)
        let end = start.adding(minutes: 480)!
        let partial = dashboard(SleepRecord(start: start, end: end, stages: [
            SleepStage(start: start, stage: "light", minutes: 210),
            SleepStage(start: start.adding(minutes: 210)!, stage: "deep", minutes: 75),
            SleepStage(start: start.adding(minutes: 285)!, stage: "rem", minutes: 75), unknown
        ]))
        // 360 / 480 is 75%, a quarter of the way from 70% to 90%.
        XCTAssertEqual(partial.scores.sleep.part("efficiency"), 25)
        XCTAssertTrue(partial.insights.sleep.contains("low sleep efficiency"))
        XCTAssertTrue(partial.insights.sleep.contains("full time in bed, including unreadable minutes"))
        XCTAssertFalse(partial.insights.sleep.contains("awake"))
        let unread = dashboard(SleepRecord(start: unknown.start, end: end, stages: [unknown]))
        XCTAssertNil(unread.scores.sleep.score)
        XCTAssertTrue(unread.insights.sleep.contains("unreadable"))
        XCTAssertTrue(dashboard(nil).insights.sleep.hasPrefix("No sleep recorded."))
    }

    func test_N1_N2_N4_N5_N6_countHistoryBreaksAndWording() {
        for n in 0...20 {
            let drift = BodyDrift.compute(day: day, metricsFor: history(n))
            if n < 3 { XCTAssertNil(drift); continue }
            let count = min(n, 14)
            XCTAssertEqual(drift?.nights, count)
            XCTAssertEqual(drift?.headline, "Your body seems to be working harder than usual for the last \(count) nights. Consider extra rest today.")
            XCTAssertEqual(drift?.doctorLine, n >= 5 ? "If this continues, a chat with your doctor may help." : "")
        }
        let read = history(8)
        for gap in [1, 2, 3, 4] {
            let drift = BodyDrift.compute(day: day) { d in
                d == self.day.adding(days: -gap) ? DayMetrics(date: d) : read(d)
            }
            XCTAssertEqual(drift?.nights, gap < 3 ? nil : gap)
        }
        // 3 qualifying nights, 7 excluded days and 14 baseline nights.
        for days in [23, 24, 25] {
            XCTAssertEqual(BodyDrift.compute(day: day, metricsFor: history(3, days: days)) != nil, days >= 24)
        }
    }

    func test_N3_baselineExcludesTheLatestEightDays() {
        let read = history(8)
        XCTAssertEqual(BodyDrift.usual(.restingHR, day: day, metricsFor: read), 55)
        let requested = Set((8...35).map { day.adding(days: -$0)! })
        var seen = Set<RingDay>()
        _ = BodyDrift.usual(.hrvNight, day: day) { d in seen.insert(d); return read(d) }
        XCTAssertEqual(seen, requested)
    }

    func test_N7_N8_twoSignalsOnEachNightAtInclusiveCutoffs() {
        for (hr, hrv, temp, expected) in [
            // A millionth past a limit is outside it. (One floating-point step past counts as on it: 26 * 0.85
            // and 36.1 + 0.3 are themselves a step off, so the limits allow BodyDrift.edge, 1e-9.)
            (58.0 - 1e-6, 34.0, 35.0, false), (60.0, 34.0 + 1e-6, 35.0, false),
            (60.0, 40.0, 35.30 - 1e-6, false),
            (57.99, 34.0, 35.0, false), (58.0, 34.0, 35.0, true), (58.01, 34.0, 35.0, true),
            (60.0, 34.01, 35.0, false), (60.0, 34.0, 35.0, true), (60.0, 33.99, 35.0, true),
            (60.0, 40.0, 35.29, false), (60.0, 40.0, 35.30, true), (60.0, 40.0, 35.31, true)
        ] {
            let read = history(3, hr: hr, hrv: hrv, temp: temp)
            XCTAssertEqual(BodyDrift.compute(day: day, metricsFor: read) != nil, expected, "\(hr), \(hrv), \(temp)")
        }
        let single = history(6, hr: 100, hrv: 40)
        XCTAssertNil(BodyDrift.compute(day: day, metricsFor: single))
    }

    func test_S6_anImpossibleSampleInsideANightNeverMovesItsAverage() {
        // Codex review of PR 90: one 0 HRV sample next to a 40 made the night's HRV 20.
        let good: [String: [Double]] = ["hrv": [40, 42, 38], "temp": [35.1, 35.3], "spo2": [96, 97]]
        let hours = [1, 3, 5]
        func reader(poison: Double?) -> SeriesReader {
            { kind, start, end in
                var out = (good[kind] ?? []).enumerated().map {
                    Sample(time: self.day.midnight.adding(minutes: hours[$0.offset] * 60)!, value: $0.element)
                }
                if let poison, good[kind] != nil {
                    out += [130, 140].map { Sample(time: self.day.midnight.adding(minutes: $0)!, value: poison) }
                    out.sort { $0.time < $1.time }
                }
                return out.filter { $0.time >= start && $0.time < end }
            }
        }
        let clean = DayMetrics.compute(day: day, sleep: nil, series: reader(poison: nil))
        XCTAssertEqual(clean.hrvNight, 40)
        XCTAssertEqual(clean.spo2Night, 96.5)
        for bad in [0, -5, Double.infinity, Double.nan] {
            let m = DayMetrics.compute(day: day, sleep: nil, series: reader(poison: bad))
            XCTAssertEqual(m.hrvNight, clean.hrvNight, "\(bad)")
            XCTAssertEqual(m.tempNight, clean.tempNight, "\(bad)")
            XCTAssertEqual(m.spo2Night, clean.spo2Night, "\(bad)")
        }
    }

    func test_N8_exactlyOnTheLimitCountsForAnyUsual() {
        // (signal, usual, value, off). Written to 0.01, as the app keeps readings. 26 * 0.85 and 36.1 + 0.3
        // are not exact in binary floating point.
        let cases: [(String, Double, Double, Bool)] = [
            ("hrv", 26, 22.11, false), ("hrv", 26, 22.1, true), ("hrv", 26, 22.09, true),
            ("hrv", 33, 28.06, false), ("hrv", 33, 28.05, true), ("hrv", 47, 39.96, false), ("hrv", 47, 39.95, true),
            ("temp", 36.1, 36.39, false), ("temp", 36.1, 36.4, true), ("temp", 34.7, 34.99, false),
            ("temp", 34.7, 35.0, true), ("temp", 33.3, 33.59, false), ("temp", 33.3, 33.6, true),
            ("hr", 55.5, 58.49, false), ("hr", 55.5, 58.5, true), ("hr", 61.1, 64.09, false), ("hr", 61.1, 64.1, true),
        ]
        for (signal, usual, value, off) in cases {
            let read: (RingDay) -> DayMetrics = { d in
                let i = self.day.days(since: d)
                guard (0..<60).contains(i) else { return DayMetrics(date: d) }
                var hr = 55.0, hrv = 40.0, temp = 35.0
                switch signal {
                case "hr": hr = usual
                case "hrv": hrv = usual
                default: temp = usual
                }
                if i < 3 {
                    switch signal {
                    case "hr": hr = value; temp = 36.0
                    case "hrv": hrv = value; temp = 36.0
                    default: temp = value; hr = 62
                    }
                }
                return DayMetrics(date: d, restingHR: hr, hrvNight: hrv, tempNight: temp)
            }
            XCTAssertEqual(BodyDrift.compute(day: day, metricsFor: read) != nil, off, "\(signal) \(usual) \(value)")
        }
    }

    /// S12 (part 4): the early-warning nudge also says take it easy, so Readiness's line never says
    /// "Good to go." beside it. 18 usual nights (55 bpm, 40 ms, 35.0 C) on days 10 to 27 back, so the
    /// normal range is still learning, then 3 nights at 58 bpm, 40 ms and 35.3 C: Readiness 85 and the
    /// nudge (heart rate and temperature). Same history as the Mac's test_S12_the_nudge_never_sits_beside_good_to_go.
    func test_S12_theNudgeNeverSitsBesideGoodToGo() throws {
        let metrics: (RingDay) -> DayMetrics = { d in
            let back = self.day.days(since: d)
            let v: (Double, Double, Double)?
            if back < 3 { v = (58, 40, 35.3) } else if (10...27).contains(back) { v = (55, 40, 35.0) } else { v = nil }
            return DayMetrics(date: d, steps: 8000, activeHours: 6, restingHR: v?.0, hrvNight: v?.1, tempNight: v?.2)
        }
        let daily = Scores.daily(day: day, metricsFor: metrics)
        XCTAssertEqual(daily.readiness.score, 85)
        XCTAssertNotNil(BodyDrift.compute(day: day, metricsFor: metrics))
        // The clash this fixes: without the nudge, the line says "Good to go."
        XCTAssertTrue(Scores.insights(daily, sleepRecord: nil, bodySignals: false).readiness.hasPrefix("Good to go."))
        let page = DashboardDay.compute(day: day, metricsFor: metrics)
        XCTAssertNotNil(page.drift)
        XCTAssertFalse(page.insights.readiness.hasPrefix("Good to go."), page.insights.readiness)
    }

    /// S3 (part 4): a stage length of 0 or below is left out of the night's minutes, as the Mac does.
    func test_S3_aNegativeStageLengthIsLeftOut() throws {
        let t = try XCTUnwrap(WallMinute(iso: "2026-11-30T00:00"))
        let good = [SleepStage(start: t, stage: "light", minutes: 300), SleepStage(start: t, stage: "deep", minutes: 60)]
        let odd = good + [SleepStage(start: t, stage: "deep", minutes: -45), SleepStage(start: t, stage: "awake", minutes: 0)]
        XCTAssertEqual(Scores.stageMinutes(odd), Scores.stageMinutes(good))
        XCTAssertEqual(Scores.stageMinutes(odd)["deep"], 60)
        // The page's stage totals leave them out too.
        XCTAssertEqual(DashboardDay.stageTotals(odd).map(\.minutes), [300, 60])
    }

    /// S3 (Codex's review of PR 111): a negative step count is no reading on its own day and never counts
    /// towards the steps usual; 0 stays a real count. Same case as the Mac's test.
    func test_S3_aNegativeStepCountIsNoReadingInTheWholeDay() {
        func week(_ seventh: Int?) -> ReadinessScore {
            Scores.daily(day: day) { d in
                guard let back = (1...7).first(where: { self.day.adding(days: -$0) == d }) else {
                    return DayMetrics(date: d, restingHR: d == self.day ? 60 : nil)
                }
                return DayMetrics(date: d, steps: back <= 6 ? 8000 : seventh, restingHR: 55)
            }.readiness
        }
        let missing = week(nil), negative = week(-100), zero = week(0)
        XCTAssertEqual(missing.score, 60)
        XCTAssertFalse(missing.parts.contains { $0.name == "activity_balance" })
        XCTAssertEqual(negative.score, missing.score)
        XCTAssertEqual(negative.parts, missing.parts)
        XCTAssertTrue(zero.parts.contains { $0.name == "activity_balance" })
        func activity(_ steps: Int?) -> Int? {
            Scores.activityScore(DayMetrics(date: day, steps: steps, activeHours: 10)).score
        }
        XCTAssertEqual(activity(nil), 100)
        XCTAssertEqual(activity(-100), 100)
        XCTAssertEqual(activity(0), 40)
    }
}
