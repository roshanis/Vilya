import Foundation

// What the widget's Lock Screen faces show (docs/APP-DESIGN.md 3.15), kept apart from SwiftUI and WidgetKit so
// it is tested on Linux: the round face (Readiness as a ring with its number), the rectangular face (a header
// and two rows) and the one-line face. Every text and every choice of text is here; the faces only lay them
// out. A nil state is the placeholder, drawn before the widget has its data, and on a locked phone: no numbers.
// Foundation only.

/// The Lock Screen faces' texts and choices.
public enum WidgetAccessory {
    /// The three Lock Screen faces.
    public enum Face: Equatable, Sendable { case circular, rectangular, inline }

    /// The round face: Readiness as a ring with its number, or a state's symbol.
    public struct Circular: Equatable, Sendable {
        /// How much of the ring Readiness fills, 0 to 1; 0 (an empty ring) for a missing score and the placeholder.
        public let fraction: Double
        /// The number inside the ring ("86", or the en dash for a missing score and the placeholder); nil for a
        /// state without scores, which draws `symbol` instead.
        public let number: String?
        /// The word under the number, so a score that is not today's is never read as today's: "Yesterday", or
        /// "Example" in the gallery preview. Nil for today and the placeholder.
        public let marker: String?
        /// The SF Symbol of a state without scores (`WidgetDisplay.symbol`); nil when the face draws the ring.
        public let symbol: String?
    }

    /// The rectangular face: an optional header line, then its lines.
    public struct Rectangular: Equatable, Sendable {
        /// "Today", "Yesterday", "Example", "Needs your Mac" or the app's name; nil for the placeholder.
        public let header: String?
        /// For scores (and the placeholder) the two rows, "Readiness 86" and "Sleep 90"; for any other state one
        /// short sentence, which may take two lines.
        public let lines: [String]
    }

    /// The text that separates Readiness and Sleep on the one-line face: a middle dot with a space either side.
    public static let separator = " \u{00B7} "

    /// Whether the faces say "Needs your Mac": with 1 day left or fewer, or once the app stopped opening (the
    /// small home screen face's rule, `WidgetWording.smallHeader`).
    public static func needsYourMac(_ expiry: WidgetExpiry?) -> Bool {
        switch expiry {
        case .expired?: return true
        case .soon(_, let daysLeft)?: return daysLeft <= 1
        case nil: return false
        }
    }

    // MARK: the round face

    /// Scores: Readiness's ring and number, with "Yesterday" or "Example" under it when the score is not
    /// today's. The placeholder: an empty ring and the en dash. Any other state: its symbol, no ring. There is
    /// no room for the expiry line.
    public static func circular(_ state: WidgetState?) -> Circular {
        switch state {
        case nil:
            return Circular(fraction: 0, number: WidgetWording.noScore, marker: nil, symbol: nil)
        case .scores(let s)?:
            return Circular(fraction: WidgetDisplay.fraction(s.readiness) ?? 0,
                            number: WidgetWording.number(s.readiness),
                            marker: s.label == .today ? nil : WidgetWording.header(s), symbol: nil)
        case let other?:
            return Circular(fraction: 0, number: nil, marker: nil, symbol: WidgetDisplay.symbol(other))
        }
    }

    // MARK: the rectangular face

    /// The placeholder: the two rows with en dashes and no header. Scores: the header ("Yesterday" and
    /// "Example" always; for today "Needs your Mac" near the app's expiry, otherwise "Today"), then
    /// "Readiness 86" and "Sleep 90". Any other state: "Needs your Mac" near the app's expiry, otherwise the
    /// app's name, then its short sentence (`message`).
    public static func rectangular(_ state: WidgetState?, _ expiry: WidgetExpiry?, locale: Locale) -> Rectangular {
        switch state {
        case nil:
            return Rectangular(header: nil, lines: rows(nil))
        case .scores(let s)?:
            let header = s.label == .today && needsYourMac(expiry) ? WidgetWording.needsYourMac
                : WidgetWording.header(s)
            return Rectangular(header: header, lines: rows(s))
        case let other?:
            return Rectangular(header: needsYourMac(expiry) ? WidgetWording.needsYourMac : WidgetWording.appName,
                               lines: [message(other, locale: locale)])
        }
    }

    /// "Readiness 86" and "Sleep 90", en dashes for missing scores and for the placeholder (nil).
    static func rows(_ s: WidgetScores?) -> [String] {
        [WidgetWording.scoreRow(WidgetWording.readinessName, s?.readiness),
         WidgetWording.scoreRow(WidgetWording.sleepName, s?.sleep)]
    }

    /// The rectangular face's sentence for a state without scores, short enough for two lines; empty for
    /// scores.
    public static func message(_ state: WidgetState, locale: Locale) -> String {
        switch state {
        case .openApp: return "Open the app to show your scores"
        case .noRing: return "Scores appear after the first sync"
        case .scores: return ""
        case .waitingForMorning(let wakeClock): return WidgetWording.syncsAfter(wakeClock)
        case .notInYet: return "Last night isn't in yet"
        case .stale(let day): return "Not synced since " + DashboardWording.longDay(day, locale: locale)
        }
    }

    // MARK: the one-line face

    /// One short line, at most 25 characters, so a number is never cut off. "Needs your Mac" near the app's
    /// expiry, for every state but the placeholder. Otherwise today's "Readiness 86 · Sleep 90" (also the
    /// placeholder, with en dashes); before the wake-up time "Yesterday: Readiness 81", and in the gallery
    /// preview "Example: Readiness 86", which leave out Sleep to stay on one line; and for the other states a
    /// short line (`inlineMessage`).
    public static func inline(_ state: WidgetState?, _ expiry: WidgetExpiry?, locale: Locale) -> String {
        guard let state else { return rows(nil).joined(separator: separator) }
        if needsYourMac(expiry) { return WidgetWording.needsYourMac }
        switch state {
        case .scores(let s):
            switch s.label {
            case .today:
                return rows(s).joined(separator: separator)
            case .yesterday, .example:
                return WidgetWording.header(s) + ": " + WidgetWording.scoreRow(WidgetWording.readinessName,
                                                                               s.readiness)
            }
        default:
            return inlineMessage(state, locale: locale)
        }
    }

    /// The one-line face's text for a state without scores; empty for scores.
    public static func inlineMessage(_ state: WidgetState, locale: Locale) -> String {
        switch state {
        case .openApp: return "Open Roshi Ring"
        case .noRing: return "No scores yet"
        case .scores: return ""
        case .waitingForMorning(let wakeClock): return "Scores after " + wakeClock
        case .notInYet: return "Last night isn't in yet"
        case .stale(let day): return "Last sync " + DashboardWording.longDay(day, locale: locale)
        }
    }

    // MARK: VoiceOver

    /// What VoiceOver says for a face, as one element. The placeholder: `WidgetWording.spokenPlaceholder`. The
    /// rectangular and one-line faces: `WidgetWording.spoken`, the same as the home screen faces. The round
    /// face, which shows Readiness only: "Roshi Ring.", the header, Readiness, then the expiry line if any; for
    /// a state without scores, `WidgetWording.spoken`.
    public static func spoken(_ face: Face, _ state: WidgetState?, _ expiry: WidgetExpiry?,
                              calendar: Calendar, locale: Locale) -> String {
        guard let state else { return WidgetWording.spokenPlaceholder }
        guard face == .circular, case .scores(let s) = state else {
            return WidgetWording.spoken(state, expiry, calendar: calendar, locale: locale)
        }
        var parts = [WidgetWording.appName, WidgetWording.header(s),
                     WidgetWording.spokenScore(WidgetWording.readinessName, s.readiness, calibrating: s.calibrating)]
        if let expiry { parts.append(WidgetWording.expiryLine(expiry, calendar: calendar, locale: locale)) }
        return parts.map { $0 + "." }.joined(separator: " ")
    }
}
