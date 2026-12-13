// RingReport: the days a report for the doctor covers.
// Source of truth: the doctor report plan (docs/IPHONE.md, "Report for your doctor").
import RingTime

/// How many days a report covers: the person picks one on the report page.
public enum ReportLength: Int, CaseIterable, Sendable {
    case days30 = 30
    case days60 = 60
    case days90 = 90

    /// "30 days".
    public var label: String { "\(rawValue) days" }
}

/// The calendar days of one report: `length` days ending on `lastDay` (normally today), oldest first.
public struct ReportWindow: Equatable, Sendable {
    public let firstDay: RingDay
    public let lastDay: RingDay

    public init(lastDay: RingDay, length: ReportLength) {
        self.lastDay = lastDay
        firstDay = lastDay.adding(days: -(length.rawValue - 1)) ?? lastDay
    }

    /// Every day from the first to the last, oldest first.
    public var days: [RingDay] {
        (firstDay.daysSince1970...lastDay.daysSince1970).compactMap { RingDay(daysSince1970: $0) }
    }

    public var count: Int { lastDay.days(since: firstDay) + 1 }
}
