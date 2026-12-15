// RingScores: how much of a Readiness score rests on readings, shown as one line on its card.
// Rules in docs/SCORES.md "How much data a Readiness score rests on". Phone only; the Mac's dashboard
// does not show it. No score changes because of it.
import Foundation

/// One line under the Readiness score when part of its weight had no reading. Nil when 85 % or more
/// of the weight had readings, while Readiness is calibrating (the calibrating pill says that), or with
/// no score.
public struct ScoreConfidence: Equatable, Sendable {
    public enum Level: String, Equatable, Sendable {
        case moderate, limited
    }

    public let level: Level
    /// Share of Readiness's weight (resting heart rate 25, HRV 25, temperature 15, sleep 25, activity
    /// balance 10) that had a reading, 0 to 100.
    public let coveragePercent: Int
    /// The contributors without a reading, in plain words, in Readiness's order.
    public let missing: [String]

    /// Share of Readiness's weight that was missing (0 to 100).
    public var missingWeightPercent: Int { max(0, 100 - coveragePercent) }

    /// Plain-English note explaining that Readiness redistributes missing contributor weights across
    /// the remaining signals, so an incomplete morning is not directly comparable to a full morning.
    public var redistributionNote: String {
        let names = ScoreConfidence.joined(missing)
        return "Based on \(coveragePercent)% of Readiness inputs (\(names) left out). "
            + "Missing inputs are left out and the remaining signals carry full weight, "
            + "so this score is not directly comparable with complete mornings."
    }

    /// True when two mornings rest on the same Readiness evidence coverage (both full, or the same
    /// reduced coverage percentage), preventing an apples-to-oranges comparison when a missing input
    /// redistributes weight.
    public static func comparableEvidence(_ a: ScoreConfidence?, _ b: ScoreConfidence?) -> Bool {
        (a?.coveragePercent ?? 100) == (b?.coveragePercent ?? 100)
    }

    /// "Moderate data · Missing HRV and temperature." or "Limited data · Only part of the data was
    /// recorded (missing resting heart rate, HRV and temperature)."
    public var line: String {
        let names = ScoreConfidence.joined(missing)
        switch level {
        case .moderate: return "Moderate data \u{00B7} Missing \(names)."
        case .limited: return "Limited data \u{00B7} Only part of the data was recorded (missing \(names))."
        }
    }

    /// Readiness's weights, as in `Scores.readinessScore`.
    public static let readinessWeights: [(name: String, weight: Int)] = [
        ("resting_hr", 25), ("hrv", 25), ("temperature", 15), ("sleep", 25), ("activity_balance", 10),
    ]

    public static func readiness(score: Int?, parts: [ScorePart], calibrating: Bool) -> ScoreConfidence? {
        guard score != nil, !parts.isEmpty, !calibrating else { return nil }
        let have = Set(parts.map(\.name))
        let total = readinessWeights.reduce(0) { $0 + $1.weight }
        let covered = readinessWeights.filter { have.contains($0.name) }.reduce(0) { $0 + $1.weight }
        let pct = covered * 100 / total
        guard pct < 85 else { return nil }
        let missing = readinessWeights.filter { !have.contains($0.name) }.map { plainName($0.name) }
        return ScoreConfidence(level: pct >= 50 ? .moderate : .limited, coveragePercent: pct, missing: missing)
    }

    static func plainName(_ key: String) -> String {
        switch key {
        case "resting_hr": return "resting heart rate"
        case "hrv": return "HRV"
        case "temperature": return "temperature"
        case "sleep": return "last night's sleep"
        case "activity_balance": return "activity balance"
        default: return key
        }
    }

    static func joined(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }
}
