// RingScores: exact numerical contributor breakdown and data-confidence indicator for daily scores.
// Source of truth: scores.py (`score_breakdown`, `SCORE_WEIGHTS`, `NEUTRAL_BASELINE`).
// Every contributor's points and signed delta come strictly from the documented weighted mean;
// deterministic largest-remainder rounding guarantees:
//   - sum(contributors.maxPoints) == 100
//   - sum(contributors.points) == score
//   - baseline + sum(contributors.delta) == score
import Foundation

/// Which daily score a breakdown belongs to.
public enum ScoreKind: String, CaseIterable, Sendable {
    case sleep, readiness, activity

    /// Canonical contributor weights matching `scores.SCORE_WEIGHTS`.
    public var weights: [(name: String, weight: Int)] {
        switch self {
        case .sleep:
            return [("total", 35), ("efficiency", 15), ("deep", 15), ("rem", 15), ("restfulness", 10), ("timing", 10)]
        case .readiness:
            return [("resting_hr", 25), ("hrv", 25), ("temperature", 15), ("sleep", 25), ("activity_balance", 10)]
        case .activity:
            return [("steps", 60), ("movement", 40)]
        }
    }
}

/// How much supporting sensor data and baseline history back a score.
public enum ConfidenceLevel: String, Equatable, Sendable {
    case high, moderate, low, learning
}

public struct ScoreConfidence: Equatable, Sendable {
    public let level: ConfidenceLevel
    public let label: String
    /// Plain-language reason when `level != .high` (nil for high confidence).
    public let detail: String?

    public init(level: ConfidenceLevel, label: String, detail: String?) {
        self.level = level
        self.label = label
        self.detail = detail
    }

    /// Single-line caption for UI when confidence is below high ("Limited data · Only part of...").
    public var summaryLine: String {
        if let detail, !detail.isEmpty { return "\(label) \u{00B7} \(detail)" }
        return label
    }
}

/// One contributor's exact numerical contribution to a score.
public struct ScoreContributorBreakdown: Equatable, Sendable {
    public let name: String
    /// Raw contributor score, 0...100.
    public let value: Int
    /// Unnormalized formula weight (from `ScoreKind.weights`).
    public let weight: Int
    /// Normalized maximum points out of 100 across available contributors.
    public let maxPoints: Int
    /// Weighted points contributed toward the 0...100 score (`sum(points) == score`).
    public let points: Int
    /// Signed contribution relative to `ScoreBreakdown.neutralBaseline` (`85 + sum(delta) == score`).
    public let delta: Int

    public init(name: String, value: Int, weight: Int, maxPoints: Int, points: Int, delta: Int) {
        self.name = name
        self.value = value
        self.weight = weight
        self.maxPoints = maxPoints
        self.points = points
        self.delta = delta
    }

    /// Formatted signed delta ("+3", "−5", "0"). Uses Unicode minus (U+2212) for negative numbers.
    public var signedDeltaText: String {
        if delta > 0 { return "+\(delta)" }
        if delta < 0 { return "\u{2212}\(-delta)" }
        return "0"
    }
}

/// Complete numerical breakdown and confidence assessment for one daily score.
public struct ScoreBreakdown: Equatable, Sendable {
    /// Neutral baseline score (85), matching `scores.NEUTRAL_BASELINE` and Readiness's baseline point.
    public static let neutralBaseline = 85

    public let kind: ScoreKind
    public let score: Int
    public let baseline: Int
    /// Percentage of total formula weight backed by available readings (0...100).
    public let coveragePercent: Int
    public let missing: [String]
    public let contributors: [ScoreContributorBreakdown]
    public let confidence: ScoreConfidence

    public func contributor(named name: String) -> ScoreContributorBreakdown? {
        contributors.first { $0.name == name }
    }

    /// Computes the exact breakdown for `kind`, returning nil when `score` is nil or `parts` is empty.
    public static func compute(kind: ScoreKind, score: Int?, parts: [ScorePart],
                               calibrating: Bool = false, nights: Int = 0) -> ScoreBreakdown? {
        guard let score, !parts.isEmpty else { return nil }
        let byName = Dictionary(parts.map { ($0.name, $0.value) }, uniquingKeysWith: { _, last in last })
        let weights = kind.weights
        let totalPossible = weights.reduce(0) { $0 + $1.weight }
        var avail: [(name: String, value: Int, weight: Int)] = []
        var missing: [String] = []
        for (name, w) in weights {
            if let v = byName[name] {
                avail.append((name, v, w))
            } else {
                missing.append(name)
            }
        }
        guard !avail.isEmpty else { return nil }
        let tw = Double(avail.reduce(0) { $0 + $1.weight })
        let coveragePct = Py.roundToInt(tw / Double(totalPossible) * 100.0) ?? 0

        let exactMax = avail.map { Double($0.weight) / tw * 100.0 }
        let exactPts = avail.map { (Double($0.weight) / tw) * Double($0.value) }
        let exactDelta = avail.map { (Double($0.weight) / tw) * Double($0.value - neutralBaseline) }

        let maxPts = apportion(exactMax, targetSum: 100)
        let pts = apportion(exactPts, targetSum: score)
        let deltas = apportion(exactDelta, targetSum: score - neutralBaseline)

        let contributors = avail.indices.map { i in
            ScoreContributorBreakdown(
                name: avail[i].name,
                value: avail[i].value,
                weight: avail[i].weight,
                maxPoints: maxPts[i],
                points: pts[i],
                delta: deltas[i]
            )
        }

        let isCalibrating = kind == .readiness && calibrating
        let missingWords = joinNames(missing.map { plainName($0) })
        let confidence: ScoreConfidence
        if isCalibrating {
            let have = min(nights, Scores.minBaselineNights)
            confidence = ScoreConfidence(
                level: .learning,
                label: "Learning",
                detail: "Calibrating your baseline (\(have) of \(Scores.minBaselineNights) nights so far)."
            )
        } else if coveragePct >= 85 {
            confidence = ScoreConfidence(level: .high, label: "High confidence", detail: nil)
        } else if coveragePct >= 50 {
            let detail = missingWords.isEmpty ? "Some readings were missing." : "Missing \(missingWords)."
            confidence = ScoreConfidence(level: .moderate, label: "Moderate confidence", detail: detail)
        } else {
            let detail = missingWords.isEmpty
                ? "Only part of the data was recorded."
                : "Only part of the data was recorded (missing \(missingWords))."
            confidence = ScoreConfidence(level: .low, label: "Limited data", detail: detail)
        }

        return ScoreBreakdown(
            kind: kind,
            score: score,
            baseline: neutralBaseline,
            coveragePercent: coveragePct,
            missing: missing,
            contributors: contributors,
            confidence: confidence
        )
    }

    /// Deterministic largest-remainder (Hamilton) apportionment matching `scores._apportion`.
    static func apportion(_ exact: [Double], targetSum: Int) -> [Int] {
        guard !exact.isEmpty else { return [] }
        var floors = exact.map { Int(floor($0)) }
        let remainder = targetSum - floors.reduce(0, +)
        if remainder == 0 { return floors }
        let fracs = exact.indices.map { i in (frac: exact[i] - Double(floors[i]), index: i) }
        if remainder > 0 {
            let ordered = fracs.sorted { a, b in
                if a.frac != b.frac { return a.frac > b.frac }
                return a.index < b.index
            }
            for k in 0..<remainder {
                floors[ordered[k % ordered.count].index] += 1
            }
        } else {
            let ordered = fracs.sorted { a, b in
                if a.frac != b.frac { return a.frac < b.frac }
                return a.index > b.index
            }
            for k in 0..<(-remainder) {
                floors[ordered[k % ordered.count].index] -= 1
            }
        }
        return floors
    }

    private static func plainName(_ key: String) -> String {
        switch key {
        case "total": return "sleep duration"
        case "efficiency": return "sleep efficiency"
        case "deep": return "deep sleep"
        case "rem": return "REM sleep"
        case "restfulness": return "restfulness"
        case "timing": return "sleep timing"
        case "resting_hr": return "resting heart rate"
        case "hrv": return "HRV balance"
        case "temperature": return "body temperature"
        case "sleep": return "previous night's sleep"
        case "activity_balance": return "activity balance"
        case "steps": return "steps"
        case "movement": return "active hours"
        default: return key
        }
    }

    private static func joinNames(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }
}
