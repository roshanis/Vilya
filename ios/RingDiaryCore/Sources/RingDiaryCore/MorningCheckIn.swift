import Foundation

// MorningCheckIn: a 5-second morning check-in ("How do you feel this morning?") stored locally in
// morning-checkins.json beside ring.db (atomic writes + .damaged preservation), paired with a simple
// local count of how often morning Readiness lined up with how the person felt (docs/SCORES.md
// "Morning check-in"). Never part of a score and never sent with the morning note.
// Pure local wellness logic; no network, no Bluetooth, no score changes, no medical claims.

public enum MorningFeeling: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case low
    case okay
    case good
    case great

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .low: return "Poor"
        case .okay: return "Okay"
        case .good: return "Good"
        case .great: return "Great"
        }
    }

    public var symbol: String {
        switch self {
        case .low: return "battery.25percent"
        case .okay: return "battery.50percent"
        case .good: return "battery.75percent"
        case .great: return "battery.100percent"
        }
    }

    /// Readiness's own non-overlapping band (`Low` < 70, `Fair` 70...84, `Good` >= 85).
    /// Using the same cutoffs as Readiness removes band overlap where a Fair morning could
    /// count as matching both Okay and Good.
    public func aligns(with readiness: Int) -> Bool {
        switch self {
        case .low: return readiness < 70
        case .okay: return (70...84).contains(readiness)
        case .good, .great: return readiness >= 85
        }
    }

    var bandIndex: Int {
        switch self {
        case .low: return 0
        case .okay: return 1
        case .good, .great: return 2
        }
    }

    static func readinessBandIndex(_ readiness: Int) -> Int {
        if readiness < 70 { return 0 }
        if readiness < 85 { return 1 }
        return 2
    }
}

public struct MorningCheckInLog: Equatable, Sendable {
    public private(set) var days: [String: MorningFeeling]

    public init(days: [String: MorningFeeling] = [:]) {
        self.days = days.filter { IsoDay.days($0.key) != nil }
    }

    public func feeling(on day: String) -> MorningFeeling? {
        days[day]
    }

    public mutating func select(_ feeling: MorningFeeling, on day: String) {
        guard IsoDay.days(day) != nil else { return }
        if days[day] == feeling {
            days[day] = nil // tapping the active pill clears it
        } else {
            days[day] = feeling
        }
    }
}

public enum MorningCheckInFile {
    public static let name = "morning-checkins.json"
    public static let kind = "ring-diary-morning-checkins"
    public static let schema = 1
    public static let maxDamagedCopies = 99

    private struct Envelope: Codable {
        let kind: String
        let schema: Int
        let days: [String: String]
    }

    public enum Contents: Equatable, Sendable {
        case none
        case log(MorningCheckInLog)
        case unreadable
        case damaged(Data)

        public var shownLog: MorningCheckInLog? {
            switch self {
            case .none, .damaged: return MorningCheckInLog()
            case .log(let log): return log
            case .unreadable: return nil
            }
        }

        public var isDamaged: Bool {
            if case .damaged = self { return true }
            return false
        }
    }

    public enum SaveError: Error, Equatable {
        case unreadableAtLoad
        case noRoomForCopy
    }

    public static func decode(_ data: Data) -> MorningCheckInLog? {
        guard let env = try? JSONDecoder().decode(Envelope.self, from: data),
              env.kind == kind, env.schema == schema else { return nil }
        var out: [String: MorningFeeling] = [:]
        for (day, raw) in env.days {
            if IsoDay.days(day) != nil, let f = MorningFeeling(rawValue: raw) {
                out[day] = f
            }
        }
        return MorningCheckInLog(days: out)
    }

    public static func encode(_ log: MorningCheckInLog) -> Data {
        let raw = Dictionary(uniqueKeysWithValues: log.days.map { ($0.key, $0.value.rawValue) })
        let env = Envelope(kind: kind, schema: schema, days: raw)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return (try? enc.encode(env)) ?? Data()
    }

    public static func read(_ url: URL) -> Contents {
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        guard let log = decode(data) else { return .damaged(data) }
        return .log(log)
    }

    public static func damagedCopyURL(for url: URL, number: Int = 1) -> URL {
        let suffix = number <= 1 ? ".damaged" : ".damaged-\(number)"
        return url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + suffix)
    }

    public static func save(_ log: MorningCheckInLog, to url: URL, was: Contents) throws {
        if was == .unreadable { throw SaveError.unreadableAtLoad }
        if case .damaged(let old) = was { try keepCopy(old, of: url) }
        try encode(log).write(to: url, options: .atomic)
    }

    static func keepCopy(_ bytes: Data, of url: URL) throws {
        for number in 1...maxDamagedCopies {
            let copy = damagedCopyURL(for: url, number: number)
            guard FileManager.default.fileExists(atPath: copy.path) else {
                try bytes.write(to: copy, options: .atomic)
                return
            }
            if (try? Data(contentsOf: copy)) == bytes { return }
        }
        throw SaveError.noRoomForCopy
    }
}

public struct CheckInAgreement: Equatable, Sendable {
    public static let minPairedDays = 14
    /// Minimum margin (in matched mornings) from random-order expectation before calling agreement above or below chance.
    static let minChanceLift = 1.5

    public let matchedDays: Int
    public let totalPairedDays: Int
    /// Exact expected matches if the same feelings were paired at random across the same Readiness scores.
    let expectedByChance: Double
    /// True only when both feelings and scores span more than one band and observed matches beat chance by `minChanceLift`.
    let beatsChance: Bool
    public let summaryLine: String

    public static func evaluate(log: MorningCheckInLog, readinessByDay: [String: Int]) -> CheckInAgreement? {
        var matched = 0
        var total = 0
        var feelingBands = [0, 0, 0]
        var scoreBands = [0, 0, 0]
        for (day, feeling) in log.days {
            guard let score = readinessByDay[day] else { continue }
            total += 1
            let fb = feeling.bandIndex
            let sb = MorningFeeling.readinessBandIndex(score)
            feelingBands[fb] += 1
            scoreBands[sb] += 1
            if fb == sb { matched += 1 }
        }
        guard total >= minPairedDays else { return nil }
        let expected = Double(
            feelingBands[0] * scoreBands[0]
            + feelingBands[1] * scoreBands[1]
            + feelingBands[2] * scoreBands[2]
        ) / Double(total)
        let feelingVariety = feelingBands.filter { $0 > 0 }.count >= 2
        let scoreVariety = scoreBands.filter { $0 > 0 }.count >= 2
        let delta = Double(matched) - expected
        let beats = feelingVariety && scoreVariety && (delta >= minChanceLift)
        let summary: String
        if !feelingVariety || !scoreVariety {
            summary = "Readiness lined up on \(matched) of \(total) mornings, though your scores or check-ins stayed in one band so far."
        } else if beats {
            summary = "Readiness lined up with how you felt on \(matched) of \(total) mornings."
        } else if delta <= -minChanceLift {
            summary = "Readiness lined up on \(matched) of \(total) mornings, fewer than chance alone: how you felt often went the other way from the score."
        } else {
            summary = "Readiness lined up on \(matched) of \(total) mornings. This could be chance: your good and low mornings scored about the same."
        }
        return CheckInAgreement(
            matchedDays: matched,
            totalPairedDays: total,
            expectedByChance: expected,
            beatsChance: beats,
            summaryLine: summary
        )
    }
}
