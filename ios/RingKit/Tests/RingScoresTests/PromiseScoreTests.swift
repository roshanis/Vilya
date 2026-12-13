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

    func test_S1_S2_S3_boundsRepeatabilityAndMissingParts() {
        for steps in [nil, -1, 0, 1000, 10000, 400000] as [Int?] {
            for hours in [nil, 0, 1, 10, 24] as [Int?] {
                let read = { (d: RingDay) in DayMetrics(date: d, steps: steps, activeHours: hours) }
                let a = Scores.daily(day: day, metricsFor: read)
                XCTAssertEqual(a, Scores.daily(day: day, metricsFor: read))
                XCTAssertEqual(a.activity.part("steps") == nil, steps == nil)
                XCTAssertEqual(a.activity.part("movement") == nil, hours == nil)
                XCTAssertEqual(a.activity.score == nil, steps == nil && hours == nil)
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

    func test_S5_handWorkedExamples() {
        // Activity: 50 at 60% plus 80 at 40%. Readiness: only two 25-weight parts,
        // 85 for unchanged heart rate and 70 for HRV down by five. 77.5 rounds to 78.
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
            (58.0.nextDown, 34.0, 35.0, false), (60.0, 34.0.nextUp, 35.0, false),
            (60.0, 40.0, 35.30.nextDown, false),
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
}
