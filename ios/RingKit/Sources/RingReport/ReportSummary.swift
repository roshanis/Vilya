// RingReport: the summary of one measure over a report's days.
// Source of truth: the doctor report plan (docs/IPHONE.md, "Report for your doctor").
import RingTime

/// How the second half of the report compares with the first half.
public enum HalvesChange: Equatable, Sendable {
    /// Fewer than `ReportSummary.minimumDaysPerHalf` days with data in either half.
    case tooFewDays
    case aboutTheSame
    case higher
    case lower

    /// "About the same", "Higher in the second half", "Too few days to compare".
    public func text(_ metric: ReportMetric) -> String {
        switch self {
        case .tooFewDays: return "Too few days to compare"
        case .aboutTheSame: return "About the same"
        case .higher: return metric.changeWords.up + " in the second half"
        case .lower: return metric.changeWords.down + " in the second half"
        }
    }
}

/// One measure over the report's days: how many days have it, its average, lowest and highest, and the
/// two halves of the window compared.
public struct ReportSummary: Equatable, Sendable {
    public let metric: ReportMetric
    public let daysWithData: Int
    public let average: Double?
    public let lowest: Double?
    public let highest: Double?
    /// Averages of the first and the second half of the window (the second half takes the extra day of
    /// an odd window). Nil when that half has no data.
    public let firstHalfAverage: Double?
    public let secondHalfAverage: Double?
    public let change: HalvesChange

    /// Each half needs at least this many days with data before the halves are compared.
    public static let minimumDaysPerHalf = 5

    public init(metric: ReportMetric, days: [ReportDay]) {
        self.metric = metric
        let values = days.compactMap { $0.value(metric) }
        daysWithData = values.count
        average = Self.mean(values)
        lowest = values.min()
        highest = values.max()
        let half = days.count / 2
        let first = days.prefix(half).compactMap { $0.value(metric) }
        let second = days.dropFirst(half).compactMap { $0.value(metric) }
        firstHalfAverage = Self.mean(first)
        secondHalfAverage = Self.mean(second)
        if first.count < Self.minimumDaysPerHalf || second.count < Self.minimumDaysPerHalf {
            change = .tooFewDays
        } else {
            let diff = (secondHalfAverage ?? 0) - (firstHalfAverage ?? 0)
            change = abs(diff) < metric.allowance ? .aboutTheSame : (diff > 0 ? .higher : .lower)
        }
    }

    static func mean(_ xs: [Double]) -> Double? {
        xs.isEmpty ? nil : xs.reduce(0, +) / Double(xs.count)
    }
}

/// The typical bedtime and wake time: the middle (median) of the valid nights' start and end times.
public struct ReportSleepTimes: Equatable, Sendable {
    public let nights: Int
    /// Minutes after midnight (0 to 1439).
    public let bedtime: Int
    public let wakeTime: Int

    /// Nil when no day has a valid night. A bedtime before noon counts as after midnight, so 23:30 and
    /// 00:30 have their middle at 00:00, not at noon.
    public init?(days: [ReportDay]) {
        let nights = days.compactMap(\.night)
        guard !nights.isEmpty else { return nil }
        self.nights = nights.count
        let starts = nights.map { n -> Double in
            let m = n.start.minuteOfDay
            return Double(m < 12 * 60 ? m + 1440 : m)
        }
        bedtime = Int(Self.median(starts).rounded(.toNearestOrAwayFromZero)) % 1440
        wakeTime = Int(Self.median(nights.map { Double($0.end.minuteOfDay) }).rounded(.toNearestOrAwayFromZero)) % 1440
    }

    static func median(_ xs: [Double]) -> Double {
        let s = xs.sorted()
        let n = s.count
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }
}
