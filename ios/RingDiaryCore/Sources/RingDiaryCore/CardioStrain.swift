import Foundation

// CardioStrain: a cardiovascular load estimate on a 0.0 to 21.0 scale from the day's heart rate readings
// (each counted as `CardioHRSample.durationMinutes`, 5 by default), paired with a daily step and load
// target that follows the morning's Readiness. This project's own rough numbers (docs/SCORES.md "Cardio
// load and daily target"). Pure wellness arithmetic; no network, no Bluetooth, no medical claims.

public enum HeartRateZone: Int, CaseIterable, Codable, Equatable, Sendable {
    case zone1Light = 1       // 50% to <60% HR reserve
    case zone2Aerobic = 2     // 60% to <70% HR reserve
    case zone3Tempo = 3       // 70% to <80% HR reserve
    case zone4Threshold = 4   // 80% to <90% HR reserve
    case zone5Peak = 5        // >=90% HR reserve

    public var label: String {
        switch self {
        case .zone1Light: return "Light"
        case .zone2Aerobic: return "Aerobic"
        case .zone3Tempo: return "Tempo"
        case .zone4Threshold: return "Threshold"
        case .zone5Peak: return "Peak"
        }
    }

    var weightPerMinute: Double {
        switch self {
        case .zone1Light: return 0.35
        case .zone2Aerobic: return 1.0
        case .zone3Tempo: return 2.1
        case .zone4Threshold: return 3.6
        case .zone5Peak: return 5.5
        }
    }
}

public struct CardioHRSample: Equatable, Sendable {
    public var minuteOfDay: Int
    public var bpm: Double
    public var durationMinutes: Double

    public init(minuteOfDay: Int, bpm: Double, durationMinutes: Double = 5.0) {
        self.minuteOfDay = minuteOfDay
        self.bpm = bpm
        self.durationMinutes = max(0, durationMinutes)
    }
}

public struct CardioStrainSummary: Equatable, Sendable {
    /// Logarithmic cardiovascular load on a 0.0 to 21.0 scale.
    public var score: Double
    /// Total minutes spent in Zone 1 through Zone 5.
    public var zoneMinutes: [HeartRateZone: Int]
    /// Total minutes in Zone 2 or above (moderate to vigorous effort).
    public var cardioMinutes: Int
    /// Highest valid daytime HR observed.
    public var peakBPM: Int?
    /// Plain-English intensity band: "Rest", "Light", "Moderate", "High" or "Peak".
    public var band: String

    public init(
        score: Double,
        zoneMinutes: [HeartRateZone: Int],
        cardioMinutes: Int,
        peakBPM: Int?,
        band: String
    ) {
        self.score = score
        self.zoneMinutes = zoneMinutes
        self.cardioMinutes = cardioMinutes
        self.peakBPM = peakBPM
        self.band = band
    }
}

public enum CardioStrain {
    /// Classifies a heart-rate sample into a Karvonen heart-rate reserve zone, or nil when below 50% HRR.
    public static func zone(bpm: Double, restingHR: Double, maxHR: Double) -> HeartRateZone? {
        guard bpm.isFinite, restingHR.isFinite, maxHR.isFinite else { return nil }
        let reserve = max(30.0, maxHR - restingHR)
        let frac = (bpm - restingHR) / reserve
        switch frac {
        case ..<0.50: return nil
        case 0.50..<0.60: return .zone1Light
        case 0.60..<0.70: return .zone2Aerobic
        case 0.70..<0.80: return .zone3Tempo
        case 0.80..<0.90: return .zone4Threshold
        case 0.90...: return .zone5Peak
        default: return nil
        }
    }

    /// Computes daily cardiovascular strain (0.0 to 21.0) from daytime HR samples.
    public static func compute(
        samples: [CardioHRSample],
        restingHR: Double = 60.0,
        maxHR: Double = 185.0
    ) -> CardioStrainSummary {
        guard restingHR.isFinite, maxHR.isFinite else {
            return CardioStrainSummary(score: 0.0, zoneMinutes: [:], cardioMinutes: 0, peakBPM: nil, band: "Rest")
        }
        let valid = samples.filter {
            $0.bpm.isFinite && $0.bpm >= 35 && $0.bpm <= 220 && $0.durationMinutes.isFinite && $0.durationMinutes > 0
        }
        guard !valid.isEmpty else {
            return CardioStrainSummary(score: 0.0, zoneMinutes: [:], cardioMinutes: 0, peakBPM: nil, band: "Rest")
        }

        var rawImpulse = 0.0
        var zoneMinsRaw: [HeartRateZone: Double] = [:]
        var peak: Double = 0

        for s in valid {
            if s.bpm > peak { peak = s.bpm }
            if let z = zone(bpm: s.bpm, restingHR: restingHR, maxHR: maxHR) {
                rawImpulse += s.durationMinutes * z.weightPerMinute
                zoneMinsRaw[z, default: 0] += s.durationMinutes
            } else {
                // Gentle baseline load when awake and moving below Zone 1 (30% to 50% HRR).
                let reserve = max(30.0, maxHR - restingHR)
                let frac = (s.bpm - restingHR) / reserve
                if frac >= 0.30 {
                    rawImpulse += s.durationMinutes * 0.12
                }
            }
        }

        // Logarithmic saturation curve: 0 -> 0.0, ~60 impulse -> ~9.8, ~180 -> ~17.8, caps at 21.0.
        let rawScore = 21.0 * (1.0 - exp(-rawImpulse / 95.0))
        let rounded = (min(21.0, max(0.0, rawScore)) * 10.0).rounded() / 10.0

        var zoneMinutes: [HeartRateZone: Int] = [:]
        var cardio = 0
        for (z, mins) in zoneMinsRaw {
            let whole = Int(mins.rounded())
            zoneMinutes[z] = whole
            if z.rawValue >= HeartRateZone.zone2Aerobic.rawValue {
                cardio += whole
            }
        }

        let band: String
        switch rounded {
        case ..<4.0: band = "Rest"
        case 4.0..<10.0: band = "Light"
        case 10.0..<14.0: band = "Moderate"
        case 14.0..<18.0: band = "High"
        default: band = "Peak"
        }

        return CardioStrainSummary(
            score: rounded,
            zoneMinutes: zoneMinutes,
            cardioMinutes: cardio,
            peakBPM: peak > 0 ? Int(peak.rounded()) : nil,
            band: band
        )
    }
}

/// Readiness-adjusted daily step & cardiovascular strain target.
public struct DynamicDailyTarget: Equatable, Sendable {
    public enum Tier: String, Equatable, Sendable {
        case push
        case steady
        case recovery
    }

    public var tier: Tier
    public var stepGoal: Int
    public var strainLow: Double
    public var strainHigh: Double
    public var title: String

    public init(tier: Tier, stepGoal: Int, strainLow: Double, strainHigh: Double, title: String) {
        self.tier = tier
        self.stepGoal = stepGoal
        self.strainLow = strainLow
        self.strainHigh = strainHigh
        self.title = title
    }

    /// Computes today's dynamic goal from morning Readiness (0 to 100), whether Readiness had a
    /// normal-range or body-signal flag, and optional 14-day step baseline.
    public static func forDay(
        readiness: Int?,
        flagged: Bool = false,
        baselineSteps: Int? = nil
    ) -> DynamicDailyTarget {
        let baseSteps = max(6_000, min(12_000, baselineSteps ?? 9_000))
        func round500(_ n: Double) -> Int {
            Int((n / 500.0).rounded()) * 500
        }

        guard let r = readiness else {
            return DynamicDailyTarget(
                tier: .steady,
                stepGoal: round500(Double(baseSteps)),
                strainLow: 9.0,
                strainHigh: 13.0,
                title: "Steady day"
            )
        }

        if r < 70 {
            return DynamicDailyTarget(
                tier: .recovery,
                stepGoal: max(4_500, round500(Double(baseSteps) * 0.65)),
                strainLow: 4.0,
                strainHigh: 8.5,
                title: "Recovery day"
            )
        }
        if flagged || r < 85 {
            return DynamicDailyTarget(
                tier: .steady,
                stepGoal: round500(Double(baseSteps) * 1.0),
                strainLow: 10.0,
                strainHigh: 13.5,
                title: "Steady day"
            )
        }
        return DynamicDailyTarget(
            tier: .push,
            stepGoal: min(14_000, round500(Double(baseSteps) * 1.2)),
            strainLow: 14.0,
            strainHigh: 17.5,
            title: "Push day"
        )
    }
}

public enum CardioStrainWording {
    private static func formatBound(_ value: Double) -> String {
        DashboardWording.number(value, decimals: value.rounded() == value ? 0 : 1)
    }

    public static func summaryLine(strain: CardioStrainSummary, target: DynamicDailyTarget) -> String {
        let scoreText = DashboardWording.number(strain.score, decimals: 1)
        let targetRange = "\(formatBound(target.strainLow)) to \(formatBound(target.strainHigh))"
        let stepText = Wording.steps(target.stepGoal) ?? "\(target.stepGoal)"
        if strain.cardioMinutes > 0 {
            return "Cardio load \(scoreText) / 21 (\(strain.band), \(strain.cardioMinutes)\(Wording.unitGap)m aerobic+). \(target.title) target: \(stepText) steps, load \(targetRange)."
        }
        return "Cardio load \(scoreText) / 21 (\(strain.band)). \(target.title) target: \(stepText) steps, load \(targetRange)."
    }
}
