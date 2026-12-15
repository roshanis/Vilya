// RingScores: the early-warning nudge (#109), several nights in a row with the body's overnight numbers
// off your own usual. Source of truth: body_drift.py (its docstring has the rule); both are checked
// against Tests/Golden/body_drift.json (tools/make_drift_golden.py).
//
// Wellness only: it names no condition, never calls a value abnormal, changes no score, and every number
// stays on the device.
import Foundation
import RingTime

/// One of the three overnight signals the nudge watches.
public enum DriftSignal: String, CaseIterable, Equatable, Sendable {
    case restingHR = "resting_hr"
    case hrvNight = "hrv_night"
    case tempNight = "temp_night"

    /// The line the card shows for a signal that is off (`body_drift.SIGNAL_WORDS`).
    public var words: String {
        switch self {
        case .restingHR: return "Resting heart rate higher than usual"
        case .hrvNight: return "HRV lower than usual"
        case .tempNight: return "Skin temperature higher than usual"
        }
    }

    func value(_ m: DayMetrics) -> Double? {
        switch self {
        case .restingHR: return Scores.bodyValue(m.restingHR)
        case .hrvNight: return Scores.bodyValue(m.hrvNight)
        case .tempNight: return Scores.bodyValue(m.tempNight)
        }
    }
}

/// The nudge for one wake day (`body_drift.compute`).
public struct BodyDrift: Equatable, Sendable {
    /// Nights in a row with at least `minSignalsOff` signals off, ending with the day's own night.
    public var nights: Int
    /// The signals off on the day's own night, in `DriftSignal.allCases` order.
    public var signals: [DriftSignal]

    public init(nights: Int, signals: [DriftSignal]) {
        self.nights = nights
        self.signals = signals
    }

    /// "Your body seems to be working harder than usual for the last 3 nights. Consider extra rest today."
    public var headline: String {
        "Your body seems to be working harder than usual for the last \(nights) nights. Consider extra rest today."
    }

    /// The once-off line from `doctorLineNights` nights in a row, or "".
    public var doctorLine: String {
        nights >= Self.doctorLineNights ? "If this continues, a chat with your doctor may help." : ""
    }

    public static let rhrUpBpm = 3.0
    public static let hrvDownFraction = 0.15
    public static let tempUpC = 0.3
    /// How much each limit comparison allows, so a value exactly on a limit counts (body_drift.EDGE).
    public static let edge = 1e-9
    public static let usualDays = 28
    public static let usualGapDays = 7
    public static let minUsualNights = 14
    public static let minSignalsOff = 2
    public static let minNights = 3
    public static let doctorLineNights = 5
    public static let lookBackNights = 14

    /// The median of the signal over the `usualDays` wake days ending `usualGapDays` before `day`, or nil
    /// with fewer than `minUsualNights` values.
    static func usual(_ signal: DriftSignal, day: RingDay, metricsFor: (RingDay) -> DayMetrics) -> Double? {
        let values = (1...usualDays).compactMap { day.adding(days: -(usualGapDays + $0)) }
            .compactMap { signal.value(metricsFor($0)) }
        return values.count >= minUsualNights ? ScoreMath.median(values) : nil
    }

    /// The signals off on `day`, or nil when fewer than `minSignalsOff` signals have a value and a usual.
    public static func signalsOff(day: RingDay, metricsFor: (RingDay) -> DayMetrics) -> [DriftSignal]? {
        let m = metricsFor(day)
        var judged = 0
        var off: [DriftSignal] = []
        for signal in DriftSignal.allCases {
            guard let v = signal.value(m), let u = usual(signal, day: day, metricsFor: metricsFor) else { continue }
            judged += 1
            let hit: Bool
            // A value exactly on a limit counts (promise N8). Sums like 26 * 0.85 or 36.1 + 0.3 are not
            // exact in binary floating point, so each comparison allows `edge` (body_drift.EDGE).
            switch signal {
            case .restingHR: hit = v >= (u + rhrUpBpm) - edge
            case .hrvNight: hit = v <= (u * (1 - hrvDownFraction)) + edge
            case .tempNight: hit = v >= (u + tempUpC) - edge
            }
            if hit { off.append(signal) }
        }
        return judged >= minSignalsOff ? off : nil
    }

    /// The nudge for wake day `day`, or nil when there is none.
    public static func compute(day: RingDay, metricsFor: (RingDay) -> DayMetrics) -> BodyDrift? {
        var nights = 0
        var first: [DriftSignal]?
        for i in 0..<lookBackNights {
            guard let d = day.adding(days: -i),
                  let off = signalsOff(day: d, metricsFor: metricsFor), off.count >= minSignalsOff else { break }
            if first == nil { first = off }
            nights += 1
        }
        guard nights >= minNights, let first else { return nil }
        return BodyDrift(nights: nights, signals: first)
    }
}
