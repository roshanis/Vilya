import Foundation

// SampleTour: a self-consistent, 100% synthetic sample preview dataset for the "Look around with
// sample data" tour on first launch (available on real phones, not only in Simulator builds).
// Every number is internally consistent: realistic week mix (a strong morning, a short night, a
// lighter movement day), coherent battery projection, consistent cardio load, and an active sample
// experiment. Pure Foundation; no network, no personal identifiers, no medical claims.

public enum SampleTour {
    public struct PreviewDay: Equatable, Identifiable, Sendable {
        public var id: String { iso }
        public let iso: String
        public let label: String
        public let readiness: Int
        public let sleep: Int
        public let activity: Int
        public let asleepMinutes: Int
        public let restingHR: Int
        public let hrv: Int
        public let steps: Int
        public let activeHours: Int
        public let cardioLoad: Double
        public let cardioTarget: Int
        public let headline: String
    }

    public struct BatterySample: Equatable, Sendable {
        public let percent: Int
        public let hoursLeft: Int
        public let statusLine: String
        public let chargeSoon: Bool
    }

    public struct ExperimentSample: Equatable, Sendable {
        public let title: String
        public let progressLine: String
        public let summaryLine: String
    }

    public struct Snapshot: Equatable, Sendable {
        public let wakeMinute: Int
        public let bedtimeMinute: Int
        public let days: [PreviewDay]
        public let battery: BatterySample
        public let experiment: ExperimentSample
        public let morningNote: String

        public var today: PreviewDay { days[0] }
    }

    /// A realistic, internally consistent 7-day sample week (newest first):
    /// - Today: solid morning (Readiness 86, Sleep 84, 7 h 25 m asleep, RHR 51 bpm, HRV 52 ms).
    /// - Yesterday: active day (10,420 steps, 11 active hours, Cardio load 14.8 / 21 Steady).
    /// - Two days ago: realistic short night (6 h 05 m asleep, Sleep 71, Readiness 76).
    /// - Three days ago: quieter recovery day (4,620 steps, Activity 68).
    /// - Battery: 68% with ~48 hours left (not low, never contradicts "Charge soon").
    public static let sample = Snapshot(
        wakeMinute: 7 * 60 + 30,
        bedtimeMinute: 23 * 60 + 30,
        days: [
            PreviewDay(
                iso: "2026-12-15",
                label: "Today",
                readiness: 86,
                sleep: 84,
                activity: 78,
                asleepMinutes: 445,
                restingHR: 51,
                hrv: 52,
                steps: 6_840,
                activeHours: 8,
                cardioLoad: 11.4,
                cardioTarget: 21,
                headline: "You slept 15 minutes longer than your usual. Your overnight readings were in your usual range."
            ),
            PreviewDay(
                iso: "2026-12-14",
                label: "Yesterday",
                readiness: 88,
                sleep: 87,
                activity: 94,
                asleepMinutes: 462,
                restingHR: 50,
                hrv: 55,
                steps: 10_420,
                activeHours: 11,
                cardioLoad: 14.8,
                cardioTarget: 21,
                headline: "You slept 32 minutes longer than your usual. Your HRV was on the higher side of your usual range."
            ),
            PreviewDay(
                iso: "2026-12-13",
                label: "2 days ago",
                readiness: 76,
                sleep: 71,
                activity: 81,
                asleepMinutes: 365,
                restingHR: 55,
                hrv: 43,
                steps: 8_190,
                activeHours: 9,
                cardioLoad: 10.6,
                cardioTarget: 21,
                headline: "You slept 1 hour 5 minutes less than your usual. Your resting heart rate was above your usual range. Your 7-night average stays in range."
            ),
            PreviewDay(
                iso: "2026-12-12",
                label: "3 days ago",
                readiness: 82,
                sleep: 81,
                activity: 68,
                asleepMinutes: 432,
                restingHR: 52,
                hrv: 49,
                steps: 4_620,
                activeHours: 6,
                cardioLoad: 6.2,
                cardioTarget: 21,
                headline: "You slept about as long as your usual. Your overnight readings were in your usual range."
            ),
            PreviewDay(
                iso: "2026-12-11",
                label: "4 days ago",
                readiness: 85,
                sleep: 83,
                activity: 86,
                asleepMinutes: 440,
                restingHR: 51,
                hrv: 51,
                steps: 9_150,
                activeHours: 10,
                cardioLoad: 12.9,
                cardioTarget: 21,
                headline: "You slept about as long as your usual. Your overnight readings were in your usual range."
            ),
            PreviewDay(
                iso: "2026-12-10",
                label: "5 days ago",
                readiness: 84,
                sleep: 85,
                activity: 89,
                asleepMinutes: 450,
                restingHR: 51,
                hrv: 50,
                steps: 9_840,
                activeHours: 10,
                cardioLoad: 13.5,
                cardioTarget: 21,
                headline: "You slept 20 minutes longer than your usual. Your overnight readings were in your usual range."
            ),
            PreviewDay(
                iso: "2026-12-09",
                label: "6 days ago",
                readiness: 81,
                sleep: 79,
                activity: 77,
                asleepMinutes: 421,
                restingHR: 52,
                hrv: 48,
                steps: 7_310,
                activeHours: 8,
                cardioLoad: 9.8,
                cardioTarget: 21,
                headline: "You slept about as long as your usual. Your overnight readings were in your usual range."
            ),
        ],
        battery: BatterySample(
            percent: 68,
            hoursLeft: 48,
            statusLine: "68% · About 2 days left",
            chargeSoon: false
        ),
        experiment: ExperimentSample(
            title: "Late meal & sleep",
            progressLine: "Day 9 of 14 · 4 nights with Late meal, 5 without",
            summaryLine: "Over 9 nights, time in bed was 24 m shorter after Late meal (7 h 02 m vs 7 h 26 m), within your usual night-to-night variation."
        ),
        morningNote: "Steady overnight recovery with 7 h 25 m asleep and resting heart rate right in your usual range."
    )

    /// Example clock minute for previewing each `CircadianMoment` in the interactive tour.
    public static func sampleMinute(for moment: CircadianMoment) -> Int {
        switch moment {
        case .morning: return 8 * 60 + 15
        case .day: return 14 * 60 + 10
        case .evening: return 21 * 60 + 15
        case .night: return 23 * 60 + 45
        }
    }

    public static let tourBanner = "Sample data · Explore how Roshi Ring adapts through your day."
    public static let privacyDisclosure = "Your history stays on this iPhone with no account or server. Note: the ring itself uses open Bluetooth while unconnected."
}
