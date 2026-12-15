// RingScores: the 14-day range behind the vitals tiles and the trend-chart bands (tiles and chart
// bands only: Readiness's HRV and resting heart rate use the normal range, `Scores.normalRange`).
// Source of truth: build_dashboard.day_baseline (docs/SCORES.md, Readiness section).
import Foundation
import RingTime

/// Mean, population standard deviation and number of days with a value.
public struct BaselineStat: Equatable, Sendable {
    public var mean: Double
    public var sd: Double
    public var count: Int

    public init(mean: Double, sd: Double, count: Int) {
        self.mean = mean
        self.sd = sd
        self.count = count
    }
}

/// `build_dashboard.day_baseline`: each vital over the 14 calendar days before a day, or nil when
/// fewer than `Scores.minBaselineNights` of those days have a value.
public struct DayBaseline: Equatable, Sendable {
    public var restingHR: BaselineStat?
    public var hrvNight: BaselineStat?
    public var tempNight: BaselineStat?
    public var spo2Night: BaselineStat?
    public var stressDay: BaselineStat?

    public init(restingHR: BaselineStat? = nil, hrvNight: BaselineStat? = nil, tempNight: BaselineStat? = nil,
                spo2Night: BaselineStat? = nil, stressDay: BaselineStat? = nil) {
        self.restingHR = restingHR
        self.hrvNight = hrvNight
        self.tempNight = tempNight
        self.spo2Night = spo2Night
        self.stressDay = stressDay
    }

    /// Days before the day that the baseline uses.
    public static let days = 14

    public static func compute(day: RingDay, metricsFor: (RingDay) -> DayMetrics) -> DayBaseline {
        let hist = (1...days).compactMap { day.adding(days: -$0) }.map(metricsFor)
        return DayBaseline(
            restingHR: stat(hist.compactMap { Scores.bodyValue($0.restingHR) }),
            hrvNight: stat(hist.compactMap { Scores.bodyValue($0.hrvNight) }),
            tempNight: stat(hist.compactMap { Scores.bodyValue($0.tempNight) }),
            spo2Night: stat(hist.compactMap(\.spo2Night)),
            stressDay: stat(hist.compactMap(\.stressDay)))
    }

    /// m = sum(xs) / len(xs); sd = math.sqrt(sum((x - m) * (x - m) for x in xs) / len(xs)).
    /// Multiplication and squareRoot, never pow(): IEEE 754 rounds them correctly on every platform,
    /// while the C library's pow() may be off in the last bit (Apple's is), and these values are
    /// compared with golden files made on Linux.
    static func stat(_ xs: [Double]) -> BaselineStat? {
        guard xs.count >= Scores.minBaselineNights, let m = ScoreMath.mean(xs) else { return nil }
        let squares = xs.map { ($0 - m) * ($0 - m) }
        let sd = (ScoreMath.sum(squares) / Double(xs.count)).squareRoot()
        return BaselineStat(mean: m, sd: sd, count: xs.count)
    }
}
