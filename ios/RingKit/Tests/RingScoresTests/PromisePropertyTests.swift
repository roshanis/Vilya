// RingScoresTests: pure-Swift randomized property tests and unit tests for the scoring promises
// (S1-S13), early-warning body drift (N1-N9), normal ranges, and battery statistics.
// Synthetic data only.
import Foundation
import RingTime
import XCTest
@testable import RingScores

private struct SeededRNG {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % span)
    }

    mutating func double(in range: ClosedRange<Double>) -> Double {
        let unit = Double(next() >> 11) / Double(1 << 53)
        return range.lowerBound + unit * (range.upperBound - range.lowerBound)
    }

    mutating func chance(_ p: Double) -> Bool { double(in: 0...1) < p }
}

final class PromisePropertyTests: XCTestCase {
    private func assertInRange(_ score: Int?, _ parts: [ScorePart], _ ctx: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        if let score { XCTAssertTrue((0...100).contains(score), "S1 \(ctx) score=\(score)", file: file, line: line) }
        for p in parts {
            XCTAssertTrue((0...100).contains(p.value), "S1 \(ctx) \(p.name)=\(p.value)", file: file, line: line)
        }
    }

    private func makeSleep(wakeDay: RingDay, startHour: Int, startMin: Int,
                           stages: [(String, Int)]) -> SleepRecord {
        let prev = wakeDay.adding(days: -1)!
        let start = startHour >= 12
            ? WallMinute(day: prev, hour: startHour, minute: startMin)!
            : WallMinute(day: wakeDay, hour: startHour, minute: startMin)!
        var cursor = start
        var out: [SleepStage] = []
        for (name, mins) in stages {
            out.append(SleepStage(start: cursor, stage: name, minutes: mins))
            cursor = cursor.adding(minutes: max(mins, 0))!
        }
        return SleepRecord(start: start, end: cursor, stages: out)
    }

    private func randomMonth(seed: UInt64, length: Int, startDay: RingDay) -> [RingDay: DayMetrics] {
        var rng = SeededRNG(state: seed)
        var days: [RingDay: DayMetrics] = [:]
        let baseRHR = rng.double(in: 45...72)
        let baseHRV = rng.double(in: 25...80)
        let baseTemp = rng.double(in: 35.2...36.6)
        let driftStart = rng.chance(0.4) ? rng.int(in: max(20, length - 12)...max(20, length - 4)) : length + 10

        for i in 0..<length {
            let day = startDay.adding(days: i)!
            let drifting = i >= driftStart
            let rhr: Double? = rng.chance(0.10) ? nil
                : (rng.chance(0.03) ? 0.0 : baseRHR + (drifting ? rng.double(in: 3.2...6.0) : rng.double(in: -2.5...2.5)))
            let hrv: Double? = rng.chance(0.10) ? nil
                : (rng.chance(0.03) ? -5.0 : baseHRV * (drifting ? rng.double(in: 0.70...0.83) : rng.double(in: 0.90...1.12)))
            let temp: Double? = rng.chance(0.10) ? nil
                : (rng.chance(0.03) ? .nan : baseTemp + (drifting ? rng.double(in: 0.35...0.7) : rng.double(in: -0.2...0.2)))
            let steps: Int? = rng.chance(0.12) ? nil : rng.int(in: 0...16000)
            let activeHours: Int? = steps == nil ? nil : rng.int(in: 0...14)

            var sleep: SleepRecord?
            if !rng.chance(0.12) {
                let stagePool = rng.chance(0.05) ? [("unknown_0x99", 200)] : [
                    ("light", rng.int(in: 120...260)),
                    ("deep", rng.int(in: 30...120)),
                    ("rem", rng.int(in: 40...130)),
                    ("awake", rng.int(in: 5...60)),
                ]
                sleep = makeSleep(wakeDay: day, startHour: rng.int(in: 21...23), startMin: rng.int(in: 0...59),
                                  stages: stagePool)
            }
            days[day] = DayMetrics(date: day, steps: steps, distanceM: steps.map { $0 * 7 / 10 },
                                   activeHours: activeHours, restingHR: rhr, hrvNight: hrv, tempNight: temp,
                                   sleep: sleep)
        }
        return days
    }

    // MARK: Randomized promise properties (S1, S2, S7, S12, N1, N2, N6, N9)

    func testSixtyRandomSyntheticMonthsKeepAllPromises() {
        let start = RingDay(iso: "2026-01-01")!
        let bannedWords = ["illness", "sick", "fever", "infection", "disease", "abnormal", "diagnos", "treat", "covid", "flu"]
        var checkedDays = 0
        var sawNudge = 0
        var sawDoctorLine = 0
        var sawLearning = 0

        for monthIndex in 0..<60 {
            let length = monthIndex < 10 ? 12 : 45
            let days = randomMonth(seed: UInt64(monthIndex + 1) &* 0x9E3779B97F4A7C15, length: length, startDay: start)
            let metricsFor: (RingDay) -> DayMetrics = { days[$0] ?? DayMetrics(date: $0) }

            for offset in max(0, length - 10)..<length {
                let day = start.adding(days: offset)!
                let ctx = "m\(monthIndex) \(day.iso)"
                let got = Scores.daily(day: day, metricsFor: metricsFor)
                let again = Scores.daily(day: day, metricsFor: metricsFor)

                // S2: deterministic (compare score outputs, not raw metrics which may intentionally contain .nan for S6)
                XCTAssertEqual(got.sleep, again.sleep, "S2 sleep \(ctx)")
                XCTAssertEqual(got.activity, again.activity, "S2 activity \(ctx)")
                XCTAssertEqual(got.readiness, again.readiness, "S2 readiness \(ctx)")

                // S1: bounds 0...100 or blank
                assertInRange(got.sleep.score, got.sleep.parts, "sleep \(ctx)")
                assertInRange(got.activity.score, got.activity.parts, "activity \(ctx)")
                assertInRange(got.readiness.score, got.readiness.parts, "readiness \(ctx)")
                if got.readiness.calibrating { sawLearning += 1 }

                // N1, N2, N6: early-warning nudge bounds and wellness wording
                let drift = BodyDrift.compute(day: day, metricsFor: metricsFor)
                if let drift {
                    sawNudge += 1
                    XCTAssertTrue((BodyDrift.minNights...BodyDrift.lookBackNights).contains(drift.nights), "N1 \(ctx)")
                    XCTAssertGreaterThanOrEqual(drift.signals.count, BodyDrift.minSignalsOff, "N7 \(ctx)")
                    let text = (drift.headline + " " + drift.doctorLine + " " + drift.signals.map(\.words).joined(separator: " ")).lowercased()
                    for word in bannedWords {
                        XCTAssertFalse(text.contains(word), "N6 banned '\(word)' in \(ctx): \(text)")
                    }
                    if drift.nights >= BodyDrift.doctorLineNights {
                        sawDoctorLine += 1
                        XCTAssertFalse(drift.doctorLine.isEmpty, "N2 \(ctx)")
                    } else {
                        XCTAssertTrue(drift.doctorLine.isEmpty, "N2 before day 5 \(ctx)")
                    }
                    // S12: nudge counts as take-it-easy and never sits beside "Good to go."
                    let ins = Scores.insights(got, sleepRecord: got.metrics.sleep, bodySignals: true)
                    XCTAssertNotEqual(ins.readiness, "Good to go.", "S12 \(ctx)")
                }

                // S7: mutating a future day never changes an earlier day's scores or drift
                if offset + 1 < length {
                    var mutated = days
                    let tomorrow = day.adding(days: 1)!
                    mutated[tomorrow] = DayMetrics(date: tomorrow, steps: 99999, activeHours: 24,
                                                   restingHR: 99, hrvNight: 5, tempNight: 39.5, sleep: nil)
                    let mutatedMetrics: (RingDay) -> DayMetrics = { mutated[$0] ?? DayMetrics(date: $0) }
                    let mutatedGot = Scores.daily(day: day, metricsFor: mutatedMetrics)
                    XCTAssertEqual(mutatedGot.sleep, got.sleep, "S7 sleep \(ctx)")
                    XCTAssertEqual(mutatedGot.activity, got.activity, "S7 activity \(ctx)")
                    XCTAssertEqual(mutatedGot.readiness, got.readiness, "S7 readiness \(ctx)")
                    XCTAssertEqual(BodyDrift.compute(day: day, metricsFor: mutatedMetrics), drift, "S7 drift \(ctx)")
                }
                checkedDays += 1
            }
        }
        XCTAssertGreaterThan(checkedDays, 400)
        XCTAssertGreaterThan(sawNudge, 0)
        XCTAssertGreaterThan(sawDoctorLine, 0)
        XCTAssertGreaterThan(sawLearning, 0)
    }

    // MARK: BodyDrift exact thresholds (N1-N8)

    func testBodyDriftExactThresholdsAndRunReset() {
        let start = RingDay(iso: "2026-03-01")!
        var days: [RingDay: DayMetrics] = [:]
        // 35 steady baseline nights
        for i in 0..<35 {
            let d = start.adding(days: i)!
            days[d] = DayMetrics(date: d, restingHR: 60.0, hrvNight: 50.0, tempNight: 36.0)
        }
        let metricsFor: (RingDay) -> DayMetrics = { days[$0] ?? DayMetrics(date: $0) }

        // N5: fewer than 14 baseline nights -> nil
        XCTAssertNil(BodyDrift.compute(day: start.adding(days: 10)!, metricsFor: metricsFor))

        // N7: single signal wildly off (3 nights) -> nil
        for i in 35..<38 {
            let d = start.adding(days: i)!
            days[d] = DayMetrics(date: d, restingHR: 80.0, hrvNight: 50.0, tempNight: 36.0)
        }
        XCTAssertNil(BodyDrift.compute(day: start.adding(days: 37)!, metricsFor: metricsFor))

        // N8: exactly on limit (+3.0 bpm RHR, -15% HRV = 42.5 ms, +0.3 C temp) for 5 nights
        for i in 38..<43 {
            let d = start.adding(days: i)!
            days[d] = DayMetrics(date: d, restingHR: 63.0, hrvNight: 42.5, tempNight: 36.3)
        }
        // Day 2 of run (index 39): still nil (N1)
        XCTAssertNil(BodyDrift.compute(day: start.adding(days: 39)!, metricsFor: metricsFor))
        // Day 3 of run (index 40): shows with 3 nights, no doctor line (N1, N2)
        let d3 = BodyDrift.compute(day: start.adding(days: 40)!, metricsFor: metricsFor)
        XCTAssertEqual(d3?.nights, 3)
        XCTAssertEqual(Set(d3?.signals ?? []), Set<DriftSignal>([.restingHR, .hrvNight, .tempNight]))
        XCTAssertEqual(d3?.doctorLine, "")
        // Day 5 of run (index 42): doctor line appears (N2)
        let d5 = BodyDrift.compute(day: start.adding(days: 42)!, metricsFor: metricsFor)
        XCTAssertEqual(d5?.nights, 5)
        XCTAssertFalse(d5?.doctorLine.isEmpty ?? true)

        // N4: one steady night breaks the run
        let resetDay = start.adding(days: 43)!
        days[resetDay] = DayMetrics(date: resetDay, restingHR: 60.0, hrvNight: 50.0, tempNight: 36.0)
        XCTAssertNil(BodyDrift.compute(day: resetDay, metricsFor: metricsFor))
    }

    // MARK: NormalRange all 5 states for HRV and RHR

    func testNormalRangeCoversAllStatesForBothMetrics() {
        for kind in [NormalRangeKind.hrv, NormalRangeKind.restingHR] {
            // Missing tonight
            XCTAssertEqual(Scores.normalRange(kind, nights: [nil, 50, 50]).state, .missing)
            // Learning (< 21 baseline nights)
            XCTAssertEqual(Scores.normalRange(kind, nights: Array(repeating: 50.0, count: 15)).state, .learning)
            // Established baseline of 28 nights alternating 48 and 52
            let base: [Double?] = (0..<28).map { $0 % 2 == 0 ? 48.0 : 52.0 }
            let within = Scores.normalRange(kind, nights: Array(repeating: 50.0 as Double?, count: 7) + base)
            XCTAssertEqual(within.state, .within)
            XCTAssertEqual(within.points, 100.0)
            var withinWithMethod = within
            withinWithMethod.method = .normalRange
            XCTAssertNotNil(Scores.rangeText(kind, withinWithMethod))

            let above = Scores.normalRange(kind, nights: Array(repeating: 70.0 as Double?, count: 7) + base)
            XCTAssertEqual(above.state, .above)
            if kind == .restingHR { XCTAssertLessThan(above.points ?? 100, 100) } else { XCTAssertEqual(above.points, 100) }

            let below = Scores.normalRange(kind, nights: Array(repeating: 25.0 as Double?, count: 7) + base)
            XCTAssertEqual(below.state, .below)
            if kind == .hrv { XCTAssertLessThan(below.points ?? 100, 100) }
        }
    }

    // MARK: BatteryStats nights, exclusion reasons, drain rates, and projection

    func testBatteryStatsNightsAndProjection() {
        func br(_ iso: String, _ pct: Int, charging: Bool = false) -> BatteryReading {
            BatteryReading(second: WallSecond(iso: iso)!, percent: pct, charging: charging)
        }
        // Normal overnight discharge + every exclusion reason (charging, rose, after-charge, low, short)
        let readings: [BatteryReading] = [
            // Night 1: clean 80% -> 72% over 10h = 0.8 %/h
            br("2026-05-01T22:00:00", 80),
            br("2026-05-02T08:00:00", 72),
            // Night 2: charging flag -> "charging"
            br("2026-05-02T22:00:00", 70, charging: true),
            br("2026-05-03T08:00:00", 95),
            // Night 3: percent rose -> "rose"
            br("2026-05-03T22:00:00", 60),
            br("2026-05-04T08:00:00", 65),
            // Night 4: short (< 3h, spanning the 04:00 split) -> "short"
            br("2026-05-05T02:00:00", 60),
            br("2026-05-05T04:30:00", 58),
            // Night 5: low (<= 10%) -> "low"
            br("2026-05-05T22:00:00", 15),
            br("2026-05-06T08:00:00", 8),
            // Night 6: right after charge -> "after-charge"
            br("2026-05-06T21:45:00", 100, charging: true),
            br("2026-05-06T22:00:00", 100),
            br("2026-05-07T08:00:00", 92),
        ]
        let nights = BatteryStats.nights(readings)
        XCTAssertEqual(nights.count, 6)
        XCTAssertEqual(nights[0].percentPerHour, 0.8)
        XCTAssertNil(nights[0].reason)
        let reasons = Set(nights.compactMap(\.reason))
        XCTAssertEqual(reasons, ["charging", "rose", "short", "low", "after-charge"])

        let rates = BatteryStats.drainRates([br("2026-05-01T22:00:00", 80), br("2026-05-02T08:00:00", 72)])
        XCTAssertEqual(rates.count, 1)
        XCTAssertEqual(rates[0].percentPerHour, 0.8)

        let proj = BatteryStats.projection(
            [br("2026-05-01T22:00:00", 80), br("2026-05-02T08:00:00", 72)],
            now: WallMinute(iso: "2026-05-02T09:00")!
        )
        XCTAssertEqual(proj.ratePercentPerHour, 0.8)
        XCTAssertEqual(proj.hoursLeft, 90.0)
        XCTAssertEqual(proj.daysLeft, 3.8)
        XCTAssertFalse(proj.warn)

        let lowProj = BatteryStats.projection(
            [br("2026-05-01T22:00:00", 30), br("2026-05-02T08:00:00", 20)],
            now: WallMinute(iso: "2026-05-02T09:00")!
        )
        XCTAssertTrue(lowProj.warn)
    }
}
