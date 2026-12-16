import Foundation

// SampleTour: a self-consistent, 100% synthetic sample preview dataset for the "Look around with
// sample data" tour on first launch (available on real phones, not only in Simulator builds).
// Every number is internally consistent: realistic week mix (a strong morning, a short night, a
// lighter movement day), coherent battery status, and an active sample experiment. Pure Foundation;
// no network, no personal identifiers, no medical claims.

public enum SampleTour {
    public struct TodayPreview: Equatable, Sendable {
        public let readiness: Int
        public let sleep: Int
        public let activity: Int
        public let asleepMinutes: Int
        public let inBedMinutes: Int
        public let restingHR: Int
        public let hrv: Int
        public let steps: Int
        public let activeHours: Int
        public let stressCount: Int
        public let hrvCount: Int
        public let tempCount: Int
        public let headline: String
    }

    public struct PreviewDay: Equatable, Identifiable, Sendable {
        public var id: String { iso }
        public let iso: String
        public let label: String
        public let readiness: Int
        public let sleep: Int
        public let asleepMinutes: Int
        public let steps: Int
    }

    public struct BatterySample: Equatable, Sendable {
        public let percent: Int
        public let statusLine: String
    }

    public struct ExperimentSample: Equatable, Sendable {
        public let title: String
        public let progressLine: String
        public let summaryLine: String
    }

    public struct Snapshot: Equatable, Sendable {
        public let wakeMinute: Int
        public let today: TodayPreview
        public let days: [PreviewDay]
        public let battery: BatterySample
        public let experiment: ExperimentSample
    }

    /// A realistic, internally consistent 7-day sample week (newest first):
    /// - Today: solid morning (Readiness 86, Sleep 84, 7 h 25 m asleep, RHR 51 bpm, HRV 52 ms).
    /// - Yesterday: active day (10,420 steps, Sleep 87, Readiness 88).
    /// - Two days ago: realistic short night (6 h 05 m asleep, Sleep 71, Readiness 76).
    /// - Three days ago: quieter recovery day (4,620 steps).
    /// - Battery: 68% with about 2 days left.
    public static let sample = Snapshot(
        wakeMinute: 7 * 60 + 30,
        today: TodayPreview(
            readiness: 86,
            sleep: 84,
            activity: 78,
            asleepMinutes: 445,
            inBedMinutes: 470,
            restingHR: 51,
            hrv: 52,
            steps: 6_840,
            activeHours: 8,
            stressCount: 24,
            hrvCount: 16,
            tempCount: 12,
            headline: "You slept 15 minutes longer than your usual. Your overnight readings were in your usual range."
        ),
        days: [
            PreviewDay(iso: "2026-12-15", label: "Today", readiness: 86, sleep: 84, asleepMinutes: 445, steps: 6_840),
            PreviewDay(iso: "2026-12-14", label: "Yesterday", readiness: 88, sleep: 87, asleepMinutes: 462, steps: 10_420),
            PreviewDay(iso: "2026-12-13", label: "2 days ago", readiness: 76, sleep: 71, asleepMinutes: 365, steps: 8_190),
            PreviewDay(iso: "2026-12-12", label: "3 days ago", readiness: 82, sleep: 81, asleepMinutes: 432, steps: 4_620),
            PreviewDay(iso: "2026-12-11", label: "4 days ago", readiness: 85, sleep: 83, asleepMinutes: 440, steps: 9_150),
            PreviewDay(iso: "2026-12-10", label: "5 days ago", readiness: 84, sleep: 85, asleepMinutes: 450, steps: 9_840),
            PreviewDay(iso: "2026-12-09", label: "6 days ago", readiness: 81, sleep: 79, asleepMinutes: 421, steps: 7_310),
        ],
        battery: BatterySample(
            percent: 68,
            statusLine: "68% · About 2 days left"
        ),
        experiment: ExperimentSample(
            title: "Late meal & sleep",
            progressLine: "Day 9 of 14 · 4 nights with Late meal, 5 without",
            summaryLine: "Over 9 nights, time in bed was 24\(Wording.unitGap)m shorter after Late meal (7\(Wording.unitGap)h\(Wording.unitGap)02\(Wording.unitGap)m vs 7\(Wording.unitGap)h\(Wording.unitGap)26\(Wording.unitGap)m), within your usual night-to-night variation."
        )
    )

    /// Example clock minute for previewing each `TodayMoment.Moment` in the interactive tour.
    public static func sampleMinute(for moment: TodayMoment.Moment) -> Int {
        switch moment {
        case .morning: return 8 * 60 + 15
        case .day: return 14 * 60 + 10
        case .evening: return 20 * 60 + 30
        case .night: return 3 * 60
        }
    }

    /// Short segmented-picker label for each moment in the tour.
    public static func pickerLabel(for moment: TodayMoment.Moment) -> String {
        switch moment {
        case .morning: return "Morning"
        case .day: return "Afternoon"
        case .evening: return "Evening"
        case .night: return "Night"
        }
    }

    /// Heading matching `TodayMoment` ("Good morning", "This afternoon", "This evening", "Good night").
    public static func heading(for moment: TodayMoment.Moment) -> String {
        TodayMoment.title(moment) ?? TodayMoment.nightTitle
    }

    /// One-line explanation of what leads on Today during `moment`.
    public static func leadSummary(for moment: TodayMoment.Moment) -> String {
        switch moment {
        case .morning:
            return "Last night and Readiness come first when you wake up."
        case .day:
            return "Steps so far against your own usual pace come first in the afternoon."
        case .evening:
            return "Your day's recap, tonight's bedtime window, and daily tags come first."
        case .night:
            return TodayMoment.nightLine
        }
    }

    public static let tourBanner = "Sample data · Explore how Raavu adapts through your day."
    public static let privacyDisclosure = "Your history stays on this iPhone with no account or server."
}
