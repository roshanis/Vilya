// RingIngest: the labels raw replies are stored under.
// Source of truth: ingest.py (module docstring and ingest()).
//
//   steps:<days_ago>      0x43 replies (dates come from the packets themselves)
//   hr:<YYYY-MM-DD>       0x15 replies for that day
//   hrv:<YYYY-MM-DD>      0x39 replies for that day
//   stress:<YYYY-MM-DD>   0x37 replies for that day
//   big:<name>            big-data V2 frames/chunks; days_ago is relative to the moment the reply arrived
import RingTime

public enum RingLabel: Hashable, Sendable {
    case steps(daysAgo: Int)
    case heartRate(RingDay)
    case hrv(RingDay)
    case stress(RingDay)
    case big(String)

    /// The text stored in raw_packets.label.
    public var text: String {
        switch self {
        case .steps(let daysAgo): return "steps:\(daysAgo)"
        case .heartRate(let day): return "hr:\(day.iso)"
        case .hrv(let day): return "hrv:\(day.iso)"
        case .stress(let day): return "stress:\(day.iso)"
        case .big(let name): return "big:\(name)"
        }
    }

    /// The part before the first ":" (the whole label when there is none), as ingest.py routes on it.
    public static func kind(of label: String) -> Substring {
        label.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
    }

    /// The day in a "hr:", "hrv:" or "stress:" label: "YYYY-MM-DD", or a "YYYY-MM-DDTHH:MM[:SS]" time
    /// whose time of day is ignored. Nil for anything else.
    public static func day(in label: String) -> RingDay? {
        guard let colon = label.firstIndex(of: ":") else { return nil }
        let rest = String(label[label.index(after: colon)...])
        return RingDay(iso: rest) ?? WallSecond(iso: rest)?.minute.ringDay
    }

    /// Parses a stored label, or nil when it is not one of the five forms.
    public init?(text: String) {
        let kind = RingLabel.kind(of: text)
        let rest = text.firstIndex(of: ":").map { String(text[text.index(after: $0)...]) }
        switch kind {
        case "steps":
            guard let rest, let n = Int(rest), n >= 0 else { return nil }
            self = .steps(daysAgo: n)
        case "hr", "hrv", "stress":
            guard let day = RingLabel.day(in: text) else { return nil }
            self = kind == "hr" ? .heartRate(day) : kind == "hrv" ? .hrv(day) : .stress(day)
        case "big":
            guard let rest else { return nil }
            self = .big(rest)
        default:
            return nil
        }
    }

    /// Midnight's day `daysAgo` days before `at` (ingest.py's day_for). Use the request time, so a sync
    /// that runs across midnight still dates each reply correctly. Nil outside the calendar's range.
    public static func dayFor(daysAgo: Int, at: WallMinute) -> RingDay? {
        at.ringDay.adding(days: -daysAgo)
    }
}
