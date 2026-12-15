import Foundation

/// Folded cards on Today: under the scores, each card is one line (its name and, where it has one, its
/// headline number) until it is tapped, and a tap on "Show less" folds it again. Nothing is removed; every
/// card is still there and opens in place. Which cards are open is remembered on this iPhone as a short
/// list of card names (no readings). Display only.
public enum CardFolding {
    /// On unless turned off: Ring tab > Display > "Fold cards on Today".
    public static let enabledKey = "display.fold-cards"
    /// The open cards, as their keys joined by commas ("Readiness,night").
    public static let openKey = "display.open-cards"

    /// The cards that fold, by the key Today scrolls to, in the page's order, with the folded line's name.
    public static let cards: [(key: String, title: String)] = [
        ("Readiness", "Readiness details"), ("Sleep", "Sleep details"), ("Activity", "Activity details"),
        ("night", "Last night"), ("vitals", "Readings"), ("activity", "Steps and movement"),
        ("day", "Through the day"), ("timeline", "Daily timeline"), ("tags", "Daily tags"),
    ]

    public static func title(_ key: String) -> String {
        cards.first { $0.key == key }?.title ?? key
    }

    /// The open cards in a stored value. Unknown names are dropped.
    public static func open(in stored: String) -> Set<String> {
        let known = Set(cards.map(\.key))
        return Set(stored.split(separator: ",").map(String.init)).intersection(known)
    }

    public static func isOpen(_ key: String, stored: String) -> Bool {
        open(in: stored).contains(key)
    }

    /// The stored value after a card is opened or folded: the open cards in the page's order.
    public static func toggled(_ key: String, stored: String) -> String {
        var now = open(in: stored)
        if now.contains(key) { now.remove(key) } else if cards.contains(where: { $0.key == key }) { now.insert(key) }
        return cards.map(\.key).filter(now.contains).joined(separator: ",")
    }

    /// A score card's folded value: "98 · Good", "No score", or the label alone ("In progress").
    public static func scoreSummary(score: Int?, label: String, inProgress: Bool = false) -> String {
        // A day still in progress shows no score on the folded line, as at the top of Today: the number is
        // low only because the day has just begun. The steps are on the "Steps and movement" line.
        guard let score, !inProgress else { return label.isEmpty ? "No score" : label }
        return label.isEmpty ? "\(score)" : "\(score) · \(label)"
    }

    /// The steps card's folded value: "5,340 steps", or nil without a count.
    public static func stepsSummary(_ steps: Int?) -> String? {
        guard let steps, let text = Wording.steps(steps) else { return nil }
        return steps == 1 ? "1 step" : "\(text) steps"
    }

    /// Last night's folded value: "6 h 29 m asleep" (or "7 h 15 m in bed" when stage totals are absent).
    public static func nightSummary(asleepMinutes: Int?, inBedMinutes: Int?) -> String? {
        if let asleep = asleepMinutes, asleep > 0 {
            return "\(DashboardWording.shortDuration(asleep)) asleep"
        }
        if let inBed = inBedMinutes, inBed > 0 {
            return "\(DashboardWording.shortDuration(inBed)) in bed"
        }
        return nil
    }

    /// Readings card's folded value: "51 bpm · 44 ms", or whichever overnight reading exists.
    public static func vitalsSummary(restingHR: Double?, hrv: Double?) -> String? {
        var parts: [String] = []
        if let rhr = restingHR, rhr.isFinite, rhr > 0, rhr < Double(Int.max) {
            parts.append("\(Int(rhr.rounded())) bpm")
        }
        if let h = hrv, h.isFinite, h > 0, h < Double(Int.max) {
            parts.append("\(Int(h.rounded())) ms")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Through-the-day card's folded value: total intraday readings recorded, or nil when empty.
    public static func throughTheDaySummary(stressCount: Int, hrvCount: Int, tempCount: Int) -> String? {
        let total = max(0, stressCount) + max(0, hrvCount) + max(0, tempCount)
        guard total > 0 else { return nil }
        return total == 1 ? "1 reading" : "\(total) readings"
    }

    /// Daily timeline's folded value: sleep and/or active hour count, or nil when empty.
    public static func timelineSummary(hasSleep: Bool, activeHours: Int?) -> String? {
        let hours = activeHours ?? 0
        if hasSleep && hours > 0 {
            return "Sleep · \(hours) active \(hours == 1 ? "hour" : "hours")"
        }
        if hasSleep { return "Sleep recorded" }
        if hours > 0 { return "\(hours) active \(hours == 1 ? "hour" : "hours")" }
        return nil
    }

    /// VoiceOver for the folded line: "Last night, folded" or "Readiness details, 98 · Good, folded".
    public static func spoken(key: String, summary: String?) -> String {
        [title(key), summary, "folded"].compactMap { $0 }.joined(separator: ", ")
    }

    public static let showLess = "Show less"
    public static let openHint = "Opens the card."
}
