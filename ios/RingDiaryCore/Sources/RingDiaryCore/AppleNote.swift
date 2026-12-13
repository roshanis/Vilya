import Foundation

// The morning note worded by Apple's on-device model (Apple Intelligence), on the phone itself: when to
// ask it, what Today shows, and what is kept. Nothing leaves the phone, so there is no key, no cost
// and no daily send limit; only a small cap on tries, to spare the battery.
//
// The phone works out the facts and the plain note exactly as before (RingScores). Only when the switch
// is on, the model is ready and last night is recorded does it hand the model the fixed phrases
// (`NoteWording.payload`) with `AppleNoteWording.chosen`, and keep the reply only if it passes
// every check (`NoteWording.check`). In every other case Today shows the plain note, as it does today.
// Pure: the app reads every input on the main actor and acts on the decision.

/// What the app does now.
public enum AppleNoteDecision: Equatable, Sendable {
    /// Nothing: show what `AppleNoteState.shown` says.
    case wait(AppleNoteWait)
    /// Ask the model to word the note for these facts and values.
    case word
}

public enum AppleNoteWait: Equatable, Sendable {
    case off, sampleMode, notOnScreen, inFlight, modelNotReady, noNoteToday, nothingToWord, bodySignals,
         alreadyWorded, tooManyTries
}

/// What Today's note needs from the phone's data: the canonical facts and values JSON of today's note
/// bundle (`NoteWording.factsJSON` and `valuesJSON` in RingKit), the plain note, and two facts.
public struct AppleNoteToday: Equatable, Sendable {
    public var day: String
    public var facts: String
    public var values: String
    public var plain: String
    /// The bundle's `last_night` fact: only "recorded" is ever worded.
    public var lastNight: String
    public var bodySignals: Bool

    public init(day: String, facts: String, values: String, plain: String, lastNight: String, bodySignals: Bool) {
        self.day = day
        self.facts = facts
        self.values = values
        self.plain = plain
        self.lastNight = lastNight
        self.bodySignals = bodySignals
    }
}

/// One try of the model on one set of facts.
public struct AppleNoteTry: Codable, Equatable, Sendable {
    public var facts: String
    public var values: String
    /// "ok", a check's reason code (`NoteWording.check`), or one of `AppleNoteState.modelReasons`.
    public var reason: String
    /// The note with the values put in, only from a reply that passed every check.
    public var aiText: String?
    public var seconds: Double?

    public init(facts: String, values: String, reason: String, aiText: String? = nil, seconds: Double? = nil) {
        self.facts = facts
        self.values = values
        self.reason = reason
        self.aiText = aiText
        self.seconds = seconds
    }
}

/// What the phone keeps: today's tries only (a new day starts empty). Kept in the app's own settings, on
/// this phone only. It holds the worded note and the checks' reason codes, never a measurement beyond
/// what the plain note already shows.
public struct AppleNoteState: Codable, Equatable, Sendable {
    public var day: String
    public var tries: [AppleNoteTry]

    public init(day: String = "", tries: [AppleNoteTry] = []) {
        self.day = day
        self.tries = tries
    }

    /// The most tries a day. Facts that change during the day (a night read again) get a new try, so
    /// this only stops a model that keeps failing from running at every open.
    public static let maxTriesPerDay = 4

    /// The reason codes of the model's own failures, other than the checks'.
    public static let modelReasons: Set<String> = [
        "model_refused", "guardrail", "context_too_long", "rate_limited", "model_unavailable", "model_error",
        "timeout", "interrupted",
    ]

    /// This state for `day`: unchanged on the same day, empty on another.
    public func on(day: String) -> AppleNoteState {
        self.day == day ? self : AppleNoteState(day: day)
    }

    /// The rules, in order; the first that applies wins.
    public func decide(switchOn: Bool, sampleMode: Bool, onScreen: Bool, inFlight: Bool, modelReady: Bool,
                       today: AppleNoteToday?) -> AppleNoteDecision {
        if !switchOn { return .wait(.off) }
        if sampleMode { return .wait(.sampleMode) }
        if !onScreen { return .wait(.notOnScreen) }
        if inFlight { return .wait(.inFlight) }
        if !modelReady { return .wait(.modelNotReady) }
        guard let today = today else { return .wait(.noNoteToday) }
        if today.lastNight != "recorded" { return .wait(.nothingToWord) }
        if today.bodySignals { return .wait(.bodySignals) }
        let state = on(day: today.day)
        if state.tries.contains(where: { $0.facts == today.facts && $0.values == today.values }) {
            return .wait(.alreadyWorded)
        }
        if state.tries.count >= Self.maxTriesPerDay { return .wait(.tooManyTries) }
        return .word
    }

    /// The state after a try on `today`.
    public func recording(_ attempt: AppleNoteTry, day: String) -> AppleNoteState {
        var state = on(day: day)
        state.tries.append(attempt)
        return state
    }

    /// The note Today shows: the model's note only when it was worded from exactly today's facts and
    /// values and there are no body signals; otherwise the plain note, from this phone.
    public func shown(_ today: AppleNoteToday, switchOn: Bool) -> TodaySummary.Note {
        let plain = TodaySummary.Note(day: today.day, text: today.plain, author: TodaySummary.Note.phoneAuthor,
                                      newerData: false)
        guard switchOn, !today.bodySignals, day == today.day,
              let hit = tries.last(where: { $0.facts == today.facts && $0.values == today.values }),
              let text = hit.aiText, !text.isEmpty else { return plain }
        return TodaySummary.Note(day: today.day, text: text, author: TodaySummary.Note.phoneAppleAuthor,
                                 newerData: false)
    }

    /// The reason of today's last try, for the Ring tab's status line; nil when there was none.
    public func lastReason(day: String) -> String? {
        self.day == day ? tries.last?.reason : nil
    }
}

/// The Ring tab's texts for the Apple note (RingKit's `AppleNoteWording` holds the model's instructions).
public enum AppleNoteTexts {
    public static let toggle = "Word my note with Apple Intelligence"
    public static let sectionHeader = "Morning note"
    public static let footer = "Apple's AI on this iPhone joins the facts of your morning note into sentences. It runs on the phone itself: nothing is sent anywhere, and it costs nothing. The app checks every reply and shows the plain note whenever a reply breaks its rules. " + Wording.notMedical

    /// The status line under the switch, for the model's availability and the last try.
    public static func status(availability: AppleModelAvailability, switchOn: Bool, lastReason: String?) -> String? {
        switch availability {
        case .needsNewerSystem:
            return "Needs iOS 26 or later. The plain note is shown."
        case .deviceNotEligible:
            return "This iPhone can't run Apple Intelligence, so the plain note is shown."
        case .notEnabled:
            return "Turn on Apple Intelligence in Settings to use this. Until then the plain note is shown."
        case .notReady:
            return "Apple Intelligence is still getting ready on this iPhone. The plain note is shown for now."
        case .unknown:
            return "Apple Intelligence is not available right now, so the plain note is shown."
        case .available:
            guard switchOn, let reason = lastReason else { return nil }
            if reason == "ok" { return "Today's note was worded on this phone." }
            return reasonText(reason)
        }
    }

    /// The text for a try's reason code.
    public static func reasonText(_ code: String) -> String {
        switch code {
        case "model_refused", "guardrail":
            return "Apple Intelligence declined to word today's note, so the plain note is shown."
        case "timeout":
            return "Apple Intelligence took too long, so the plain note is shown."
        case "interrupted":
            return "The app left the screen while the note was being worded, so the plain note is shown."
        case "model_unavailable":
            return "Apple Intelligence was not ready, so the plain note is shown."
        case "context_too_long", "rate_limited", "model_error":
            return "Apple Intelligence reported a problem, so the plain note is shown."
        default:
            return "Apple Intelligence's wording broke the note's rules, so the plain note is shown."
        }
    }
}

/// Whether Apple's on-device model can run, as the app reads it (`SystemLanguageModel.availability`).
public enum AppleModelAvailability: Equatable, Sendable {
    case available, needsNewerSystem, deviceNotEligible, notEnabled, notReady, unknown
}
