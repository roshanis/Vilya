import Foundation

// CircadianMoment: anchors Today's night sanctuary and evening charge window to the person's own
// wake-up time and computed bedtime instead of fixed clock hours. Pure Foundation rules tested on
// Linux and Apple; changes no scores, sync rules, or stored readings.

/// One of the four daily moments of the Today experience, driven by the person's own clock.
public enum CircadianMoment: String, CaseIterable, Equatable, Sendable {
    /// From wake-up until 3 hours later: "How did I sleep, and what kind of day is this?"
    case morning
    /// From 3 hours after wake-up until 3 hours before bedtime: "Am I moving like I usually do?"
    case day
    /// From 3 hours before bedtime until bedtime: "How did the day go, and when is bed?"
    case evening
    /// From bedtime until wake-up: calm dark sanctuary ("Can I put the phone down?").
    case night

    public var label: String {
        switch self {
        case .morning: return "Morning"
        case .day: return "Day"
        case .evening: return "Evening"
        case .night: return "Night"
        }
    }

    public var headlinePrompt: String {
        switch self {
        case .morning: return "How did you sleep?"
        case .day: return "How is your day moving?"
        case .evening: return "Winding down for tonight"
        case .night: return "Resting for the night"
        }
    }
}

/// Top-level presentation choice for Today's body, enforcing Privacy mode (P2) and Check-in-first (V4)
/// ahead of Night Sanctuary, and keeping Night Sanctuary mutually exclusive with Today's scores and cards.
public enum TodayCircadianPresentation: String, Equatable, Sendable {
    /// Privacy mode (P2) covers the entire day view ("Readings hidden").
    case privacyCovered
    /// Check-in-first (V4) asks how the user felt first and covers the cards underneath.
    case checkInWaiting
    /// Calm Night Sanctuary card only; scores, drift card, and folded cards are hidden until revealed.
    case nightSanctuary
    /// Today's full scores and cards (outside night, on a past day, in demo mode, or after tapping reveal).
    case dayDetails
}

/// Tracks whether the user revealed Today's details during the current night window, resetting when
/// the calendar day changes or when the app leaves the active foreground scene.
public struct NightSanctuaryRevealState: Equatable, Sendable {
    public private(set) var showNightDetails: Bool
    public private(set) var revealedDay: String?

    public init(showNightDetails: Bool = false, revealedDay: String? = nil) {
        self.showNightDetails = showNightDetails
        self.revealedDay = revealedDay
    }

    public mutating func reveal(forDay day: String) {
        showNightDetails = true
        revealedDay = day
    }

    public mutating func resetForCalendarDayChange(currentDay: String) {
        if revealedDay != currentDay {
            showNightDetails = false
            revealedDay = nil
        }
    }

    public mutating func resetOnLeaveActive() {
        showNightDetails = false
        revealedDay = nil
    }

    public func isRevealed(forDay currentDay: String) -> Bool {
        guard showNightDetails else { return false }
        guard let revealedDay else { return true }
        return revealedDay == currentDay
    }
}

/// Calm sanctuary copy shown when the app is opened during the person's night window.
public struct NightSanctuaryState: Equatable, Sendable {
    public let title: String
    public let subtitle: String
    public let batteryNote: String?
    public let revealAction: String

    public init(title: String, subtitle: String, batteryNote: String?, revealAction: String) {
        self.title = title
        self.subtitle = subtitle
        self.batteryNote = batteryNote
        self.revealAction = revealAction
    }

    /// VoiceOver summary when placeholder redaction is active vs normal: suppresses wake-time and
    /// battery details whenever redacted.
    public func spokenSummary(redacted: Bool) -> String {
        if redacted { return title }
        return [title, subtitle, batteryNote].compactMap { $0 }.joined(separator: " ")
    }
}

/// Personal-clock schedule dividing the 24-hour day into Morning, Day, Evening, and Night from the
/// person's chosen wake-up time and sleep need (`TonightBedtime.minute`).
public struct CircadianSchedule: Equatable, Sendable {
    /// Default sleep need when no personal 4-week average is known yet (8 hours).
    public static let defaultSleepNeedMinutes = 8 * 60
    /// Morning lasts 3 hours after wake-up.
    public static let morningLengthMinutes = 3 * 60
    /// Evening wind-down lasts 3 hours before bedtime.
    public static let eveningLengthMinutes = 3 * 60

    /// Normalized minutes after midnight (0...1439).
    public let wakeMinute: Int
    public let dayStartMinute: Int
    public let eveningStartMinute: Int
    public let bedtimeMinute: Int

    public init(wakeMinute: Int = AutoSyncPolicy.defaultWakeMinute,
                sleepNeedMinutes: Int = defaultSleepNeedMinutes) {
        let wake = Self.wrap(wakeMinute)
        let clampedNeed = max(5 * 60, min(11 * 60, sleepNeedMinutes))
        let bed = TonightBedtime.minute(wakeMinute: wake, needMinutes: clampedNeed)
        self.wakeMinute = wake
        self.bedtimeMinute = bed
        self.dayStartMinute = Self.wrap(wake + Self.morningLengthMinutes)
        self.eveningStartMinute = Self.wrap(bed - Self.eveningLengthMinutes)
    }

    /// Which circadian moment `minuteOfDay` (0...1439) falls in, wrapping cleanly across midnight.
    public func moment(atMinute minuteOfDay: Int) -> CircadianMoment {
        let m = Self.wrap(minuteOfDay)
        // Measure forward distance from wake-up in [0, 1440).
        let sinceWake = Self.wrap(m - wakeMinute)
        let bedSinceWake = Self.wrap(bedtimeMinute - wakeMinute)
        if sinceWake >= bedSinceWake {
            return .night
        }
        let eveningSinceWake = max(Self.morningLengthMinutes, bedSinceWake - Self.eveningLengthMinutes)
        if sinceWake < Self.morningLengthMinutes {
            return .morning
        }
        if sinceWake < eveningSinceWake {
            return .day
        }
        return .evening
    }

    /// Whether `minuteOfDay` falls inside the half-open evening wind-down window `[bedtime - 3h, bedtime)`.
    public func isInEveningWindow(_ minuteOfDay: Int) -> Bool {
        let m = Self.wrap(minuteOfDay)
        let sinceWake = Self.wrap(m - wakeMinute)
        let bedSinceWake = Self.wrap(bedtimeMinute - wakeMinute)
        let eveningSinceWake = max(Self.morningLengthMinutes, bedSinceWake - Self.eveningLengthMinutes)
        return sinceWake >= eveningSinceWake && sinceWake < bedSinceWake
    }

    /// Evaluates which presentation Today should show, keeping Privacy mode (P2) and Check-in-first (V4)
    /// ahead of Night Sanctuary and ensuring Night Sanctuary and Today's details are mutually exclusive.
    public func todayPresentation(
        atMinute minuteOfDay: Int,
        currentDay: String,
        isToday: Bool,
        live: Bool = true,
        isDemo: Bool = false,
        privacyMode: Bool = false,
        checkInWaiting: Bool = false,
        revealState: NightSanctuaryRevealState
    ) -> TodayCircadianPresentation {
        if privacyMode {
            return .privacyCovered
        }
        if isToday && checkInWaiting {
            return .checkInWaiting
        }
        if live && isToday && !isDemo && moment(atMinute: minuteOfDay) == .night && !revealState.isRevealed(forDay: currentDay) {
            return .nightSanctuary
        }
        return .dayDetails
    }

    /// Calm night-sanctuary copy (no scores, no charts unless requested). Uses neutral wording when live
    /// charger or Bluetooth link state is unknown (`isCharging` is `nil` or `false`).
    public func nightSanctuary(batteryPercent: Int? = nil, isCharging: Bool? = nil) -> NightSanctuaryState {
        let wakeClock = AutoSyncPolicy.clock(wakeMinute)
        let subtitle: String
        if isCharging == true {
            subtitle = "Your ring is charging. Morning begins at \(wakeClock)."
        } else {
            subtitle = "Today's numbers are tucked away for the night. Morning begins at \(wakeClock)."
        }
        let batteryNote: String?
        if isCharging != true, let pct = batteryPercent, pct <= SmartNudgePolicy.lowEveningBatteryPercent {
            batteryNote = "Last synced ring battery was \(pct)%. A short charge before sleep helps keep tonight's record."
        } else {
            batteryNote = nil
        }
        return NightSanctuaryState(
            title: "Resting for the night",
            subtitle: subtitle,
            batteryNote: batteryNote,
            revealAction: "Show today's details"
        )
    }

    private static func wrap(_ m: Int) -> Int {
        ((m % 1440) + 1440) % 1440
    }
}
