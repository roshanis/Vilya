// RingReport: everything one report for the doctor holds, worked out from the app's day metrics.
// Source of truth: the doctor report plan (docs/IPHONE.md, "Report for your doctor").
import Foundation
import RingScores
import RingTime

/// One report: its window, the optional name typed for it, each day's readings and the summaries.
/// A plain value: the FHIR and PDF writers read only this.
public struct DoctorReport: Equatable, Sendable {
    public let window: ReportWindow
    /// When the report was made, on the phone's wall clock.
    public let made: WallMinute
    /// The name typed on the report page for this report, trimmed; nil when none. Never saved.
    public let name: String?
    /// Every day of the window, oldest first, with or without data.
    public let days: [ReportDay]
    /// One summary per measure, in `ReportMetric.allCases` order.
    public let summaries: [ReportSummary]
    public let sleepTimes: ReportSleepTimes?

    public init(window: ReportWindow, made: WallMinute, name: String?, days: [ReportDay]) {
        self.window = window
        self.made = made
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.name = trimmed.isEmpty ? nil : String(trimmed.prefix(Self.maxNameLength))
        // One entry per window day, in order, whatever the caller passed.
        let byDate = Dictionary(days.map { ($0.date, $0) }, uniquingKeysWith: { first, _ in first })
        let filled = window.days.map { byDate[$0] ?? ReportDay(date: $0) }
        self.days = filled
        summaries = ReportMetric.allCases.map { ReportSummary(metric: $0, days: filled) }
        sleepTimes = ReportSleepTimes(days: filled)
    }

    /// The report from the app's day metrics: `metricsFor` is called once for each day of the window.
    public static func build(window: ReportWindow, made: WallMinute, name: String?,
                             metricsFor: (RingDay) throws -> DayMetrics) rethrows -> DoctorReport {
        let days = try window.days.map { ReportDay(try metricsFor($0)) }
        return DoctorReport(window: window, made: made, name: name, days: days)
    }

    /// The longest name the report keeps.
    public static let maxNameLength = 80

    /// Days with any reading the report uses.
    public var daysWithData: Int { days.filter(\.hasData).count }

    /// Whether there is anything to report.
    public var isEmpty: Bool { daysWithData == 0 }

    public func summary(_ metric: ReportMetric) -> ReportSummary {
        summaries.first { $0.metric == metric } ?? ReportSummary(metric: metric, days: [])
    }

    /// "Ring report 2026-10-21 to 2026-11-19": the start of both file names.
    public var fileStem: String { "Ring report \(window.firstDay.iso) to \(window.lastDay.iso)" }
}
