import Foundation

// CircadianMoment: anchors Today and Home Screen widgets to the person's own wake-up time and
// computed bedtime instead of fixed clock hours (such as 18:00 or 22:30). Pure Foundation rules
// tested on Linux and Apple; changes no scores, sync rules, or stored readings.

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

    /// The preferred ordering of Today's 9 card keys (`CardFolding.cards`) for this moment so the
    /// most relevant cards lead without dropping anything.
    public var prioritizedCardKeys: [String] {
        switch self {
        case .morning:
            return ["Readiness", "Sleep", "night", "vitals", "Activity", "activity", "day", "timeline", "tags"]
        case .day:
            return ["activity", "Activity", "day", "timeline", "Readiness", "Sleep", "night", "vitals", "tags"]
        case .evening:
            return ["tags", "night", "activity", "Readiness", "Sleep", "Activity", "vitals", "day", "timeline"]
        case .night:
            return ["night", "tags", "Readiness", "Sleep", "vitals", "Activity", "activity", "day", "timeline"]
        }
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

    /// Whether `minuteOfDay` falls inside the evening wind-down window `[bedtime - 3h, bedtime]`.
    public func isInEveningWindow(_ minuteOfDay: Int) -> Bool {
        let m = Self.wrap(minuteOfDay)
        let sinceWake = Self.wrap(m - wakeMinute)
        let bedSinceWake = Self.wrap(bedtimeMinute - wakeMinute)
        let eveningSinceWake = max(Self.morningLengthMinutes, bedSinceWake - Self.eveningLengthMinutes)
        return sinceWake >= eveningSinceWake && sinceWake <= bedSinceWake
    }

    /// Calm night-sanctuary copy (no scores, no charts unless requested).
    public func nightSanctuary(batteryPercent: Int? = nil, isCharging: Bool = false) -> NightSanctuaryState {
        let wakeClock = AutoSyncPolicy.clock(wakeMinute)
        let subtitle: String
        if isCharging {
            subtitle = "Your ring is charging. Morning begins at \(wakeClock)."
        } else {
            subtitle = "Your ring is recording. Morning begins at \(wakeClock)."
        }
        let batteryNote: String?
        if !isCharging, let pct = batteryPercent, pct <= SmartNudgePolicy.lowEveningBatteryPercent {
            batteryNote = "Ring battery is at \(pct)%. A short charge before sleep helps keep tonight's record."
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

    /// Pre-computes the upcoming moment-transition `Date`s over the next 24 hours from `now`, so a
    /// WidgetKit timeline can update at wake-up, day, evening, and bedtime with zero background work.
    public func widgetTransitionDates(from now: Date, calendar: Calendar = .current) -> [Date] {
        let boundaries = [wakeMinute, dayStartMinute, eveningStartMinute, bedtimeMinute]
        let startOfToday = calendar.startOfDay(for: now)
        var out: [Date] = []
        for dayOffset in 0...1 {
            guard let dayStart = calendar.date(byAdding: .day, value: dayOffset, to: startOfToday) else { continue }
            for minute in boundaries {
                if let d = calendar.date(byAdding: .minute, value: minute, to: dayStart),
                   d > now, d.timeIntervalSince(now) <= 86_400 {
                    out.append(d)
                }
            }
        }
        return Array(Set(out)).sorted()
    }

    private static func wrap(_ m: Int) -> Int {
        ((m % 1440) + 1440) % 1440
    }
}
