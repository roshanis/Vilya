import Foundation

// MorningCheckIn: a 5-second subjective morning check-in ("How do you feel this morning?") stored
// locally in morning-checkins.json beside ring.db (atomic writes + .damaged preservation), paired
// with a simple local check of how often morning Readiness lined up with how the person felt.
// Also provides PrivacyStatusSummary and a strictly sanitized SupportSnapshot for support reports.
// Pure local wellness logic; no network, no Bluetooth, no score changes, no medical claims.

public enum MorningFeeling: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case low
    case okay
    case good
    case great

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .low: return "Low"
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

    /// Whether a morning Readiness score falls in the matching subjective band.
    public func aligns(with readiness: Int) -> Bool {
        switch self {
        case .low: return readiness < 75
        case .okay: return (65...84).contains(readiness)
        case .good: return readiness >= 75
        case .great: return readiness >= 80
        }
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
    public static let minPairedDays = 7

    public let matchedDays: Int
    public let totalPairedDays: Int
    public let summaryLine: String

    public static func evaluate(log: MorningCheckInLog, readinessByDay: [String: Int]) -> CheckInAgreement? {
        var matched = 0
        var total = 0
        for (day, feeling) in log.days {
            guard let score = readinessByDay[day] else { continue }
            total += 1
            if feeling.aligns(with: score) { matched += 1 }
        }
        guard total >= minPairedDays else { return nil }
        return CheckInAgreement(
            matchedDays: matched,
            totalPairedDays: total,
            summaryLine: "Your Readiness lined up with how you felt on \(matched) of \(total) mornings."
        )
    }
}

// MARK: - Privacy status & sanitized support summary

public enum PrivacyStatusSummary {
    public static func statement(backupsOn: Bool, healthOn: Bool) -> String {
        let backupPart = backupsOn ? "Phone backups are on (saved only to your chosen folder)." : "Phone backups are off."
        let healthPart = healthOn ? "Apple Health export is on." : "Apple Health export is off."
        return "Your data stays on this iPhone. Internet access is off. \(backupPart) \(healthPart)"
    }
}

public struct SupportSnapshot: Equatable, Sendable {
    public let appVersion: String
    public let scoringVersion: String
    public let hasPairedRing: Bool
    public let loggingConfirmed: Bool?
    public let databaseSizeKB: Int?
    public let backupsEnabled: Bool
    public let appleHealthEnabled: Bool
    public let daysWithData: Int
    public let lastSyncState: String

    public init(
        appVersion: String,
        scoringVersion: String = "2.1",
        hasPairedRing: Bool,
        loggingConfirmed: Bool?,
        databaseSizeKB: Int?,
        backupsEnabled: Bool,
        appleHealthEnabled: Bool,
        daysWithData: Int,
        lastSyncState: String
    ) {
        self.appVersion = appVersion
        self.scoringVersion = scoringVersion
        self.hasPairedRing = hasPairedRing
        self.loggingConfirmed = loggingConfirmed
        self.databaseSizeKB = databaseSizeKB
        self.backupsEnabled = backupsEnabled
        self.appleHealthEnabled = appleHealthEnabled
        self.daysWithData = daysWithData
        self.lastSyncState = lastSyncState
    }

    /// Plain-text, strictly sanitized support summary safe to paste in a bug report.
    public var sanitizedReport: String {
        let dbText = databaseSizeKB.map { "\($0) KB" } ?? "unknown"
        let logText: String = {
            switch loggingConfirmed {
            case true: return "confirmed"
            case false: return "pending"
            case nil: return "unread"
            }
        }()
        let lines = [
            "Vilya Anonymous Support Summary",
            "App version: \(SupportSanitizer.sanitize(appVersion))",
            "Scoring version: \(SupportSanitizer.sanitize(scoringVersion))",
            "Ring paired: \(hasPairedRing ? "yes" : "no")",
            "Overnight logging: \(logText)",
            "Days with data: \(daysWithData)",
            "Database size: \(dbText)",
            "Phone backups: \(backupsEnabled ? "on" : "off")",
            "Apple Health export: \(appleHealthEnabled ? "on" : "off")",
            "Sync state: \(SupportSanitizer.sanitize(lastSyncState))",
        ]
        return lines.joined(separator: "\n")
    }
}

public enum SupportSanitizer {
    /// Strips MAC addresses, UUIDs, ring advertised names (e.g. R0X_XXXX), email addresses, and home paths.
    public static func sanitize(_ raw: String) -> String {
        let homePrefix = "/" + "Users/"
        let patterns: [(String, String)] = [
            (#"(?i)\b[0-9a-f]{2}(:[0-9a-f]{2}){5}\b"#, "<mac-redacted>"),
            (#"(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#, "<uuid-redacted>"),
            (#"\bR0\d_[0-9A-Fa-f]{4}\b"#, "<ring-redacted>"),
            (#"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#, "<email-redacted>"),
            (homePrefix + #"[^\s/]+"#, homePrefix + "<redacted>"),
        ]
        var out = raw
        for (pattern, replacement) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(out.startIndex..<out.endIndex, in: out)
                out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: replacement)
            }
        }
        return out
    }
}
