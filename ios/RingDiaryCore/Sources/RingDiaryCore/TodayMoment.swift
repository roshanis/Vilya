import Foundation

/// Four moments of the day on Today: what comes first on today's page follows the clock. Morning puts the
/// night and Readiness first, the day puts steps against the person's own pace first, the evening puts the
/// day's recap and tonight's bedtime first, and the night shows a dim page with no numbers. Every card is
/// still on the page in every moment, only further down; a past day keeps the one fixed order. Display only:
/// no score, sync or stored reading changes. Ring tab > Display > "Same order all day" turns it off, on this
/// iPhone only. Rules in docs/SCORES.md "Four moments on Today".
public enum TodayMoment {
    public enum Moment: String, CaseIterable, Equatable, Sendable {
        case morning, day, evening, night
    }

    /// The switch: on means the page keeps one order all day (as before). Off unless turned on.
    public static let sameOrderKey = "display.same-order-all-day"
    public static let switchTitle = "Same order all day"
    public static let switchNote = "keeps Today in one order all day. Off, what comes first follows the time of day: last night in the morning, your steps in the day, tonight's bedtime in the evening and a dim page at night."

    /// The day starts at 11:00 (the wake-up time is never later than 10:00, so the morning is at least an
    /// hour long), and the evening at 18:00, the same minute the Ambient look turns to dusk.
    public static let dayMinute = 11 * 60
    public static let eveningMinute = AmbientLook.eveningMinute

    /// Bedtime for the moments: the wake-up time minus the sleep need, as "Tonight's bedtime" counts it,
    /// with the 8 h default need when the need is not known yet.
    public static func bedtimeMinute(wakeMinute: Int, needMinutes: Int?) -> Int {
        let need = needMinutes.flatMap { (60...(20 * 60)).contains($0) ? $0 : nil } ?? 8 * 60
        return TonightBedtime.minute(wakeMinute: wakeMinute, needMinutes: need)
    }

    /// The moment for today's page, or nil when the page keeps its one fixed order: a past day
    /// (`minuteOfDay` nil) or the switch turned on.
    /// - Night: from bedtime to the wake-up time.
    /// - Morning: from the wake-up time to 11:00.
    /// - Day: from 11:00 to 18:00.
    /// - Evening: from 18:00 to bedtime, also after midnight when bedtime is later.
    public static func moment(minuteOfDay: Int?, wakeMinute: Int, needMinutes: Int?,
                              sameOrderAllDay: Bool = false) -> Moment? {
        guard !sameOrderAllDay, let minuteOfDay else { return nil }
        let now = (minuteOfDay % 1440 + 1440) % 1440
        let wake = (wakeMinute % 1440 + 1440) % 1440
        let bed = bedtimeMinute(wakeMinute: wake, needMinutes: needMinutes)
        // Counted from noon, so 23:30 comes before 00:30 and the night runs from bed to wake without a break.
        let n = TonightBedtime.fromNoon(now)
        let b = max(TonightBedtime.fromNoon(bed), TonightBedtime.fromNoon(eveningMinute))
        let w = TonightBedtime.fromNoon(wake)
        if b < w, n >= b, n < w { return .night }
        if n >= TonightBedtime.fromNoon(eveningMinute), n < b { return .evening }
        if now >= wake, now < dayMinute { return .morning }
        return .day
    }

    /// The places on today's page, by the key Today scrolls to. `hero` is the score card at the top,
    /// `checkin` the morning check-in, `nudges` the reminders, `drift` the early-warning card; the rest are
    /// `CardFolding.cards`. `stepsNow`, `yourDay`, `lightsOut` and `battery` are the moments' own short cards.
    public enum Slot: String, CaseIterable, Equatable, Sendable {
        case hero, checkin, nudges, drift
        case readiness = "Readiness", sleep = "Sleep", activityScore = "Activity"
        case night, vitals, activity, day, timeline, tags
        case stepsNow, yourDay, lightsOut, battery
    }

    /// The cards every order keeps: the page as it was before the moments.
    public static let fixedOrder: [Slot] = [
        .hero, .checkin, .nudges, .drift, .readiness, .sleep, .activityScore, .night, .vitals, .activity, .day,
        .timeline, .tags,
    ]

    /// The page's order for a moment; nil gives the fixed order. The night page is drawn instead of the
    /// cards until "Show today's numbers" is tapped, and then the evening's order follows it.
    public static func order(_ moment: Moment?) -> [Slot] {
        switch moment {
        case nil:
            return fixedOrder
        case .morning:
            return [.hero, .checkin, .nudges, .drift, .night, .readiness, .sleep, .activityScore, .vitals, .activity,
                    .day, .timeline, .tags]
        case .day:
            return [.stepsNow, .hero, .checkin, .nudges, .drift, .day, .activity, .timeline, .readiness, .sleep,
                    .activityScore, .night, .vitals, .tags]
        case .evening, .night:
            return [.yourDay, .lightsOut, .tags, .battery, .hero, .checkin, .nudges, .drift, .day, .activity,
                    .timeline, .readiness, .sleep, .activityScore, .night, .vitals]
        }
    }

    /// Whether the score card at the top shows as one line ("This morning") that opens on a tap.
    public static func heroFolds(_ moment: Moment?) -> Bool {
        moment == .day || moment == .evening || moment == .night
    }

    /// Whether Last night opens by itself (the morning's question is how the night went).
    public static func nightOpens(_ moment: Moment?) -> Bool { moment == .morning }

    // MARK: wording

    /// The page's title for the moment, in place of "Today": "Good morning", "Late morning" (11:00 to noon),
    /// "This afternoon", "This evening". Nil at night (the night page has its own) and for the fixed order.
    public static func title(_ moment: Moment?, minuteOfDay: Int) -> String? {
        switch moment {
        case .morning: return "Good morning"
        case .day: return minuteOfDay < 12 * 60 ? "Late morning" : "This afternoon"
        case .evening: return "This evening"
        case .night, nil: return nil
        }
    }

    /// The person's usual day as running step totals, one per hour (the total by the end of each hour), from
    /// the same days `StepPaceComparison` compares with: the same kind of day (weekday or weekend) when there
    /// are 3 of them, else all. Nil with fewer than 3 days with steps.
    public static func usualCumulative(todayISO: String, history: [HourlyStepDay]) -> [Int]? {
        let valid = history.filter { $0.iso != todayISO && $0.hourly.count == 24 && $0.hourly.reduce(0, +) > 0 }
        guard valid.count >= StepPaceComparison.minBaselineDays else { return nil }
        let weekend = StepPaceComparison.isWeekend(todayISO)
        let same = valid.filter { StepPaceComparison.isWeekend($0.iso) == weekend }
        let days = same.count >= StepPaceComparison.minBaselineDays ? same : valid
        return (0..<24).map { h in
            let totals = days.map { Double($0.hourly[0...h].reduce(0, +)) }
            return Int((totals.reduce(0, +) / Double(totals.count)).rounded())
        }
    }

    /// Today's running step totals through `throughHour` (inclusive).
    public static func cumulative(_ hourly: [Int], throughHour: Int) -> [Int] {
        guard hourly.count == 24 else { return [] }
        var sum = 0
        return (0...max(0, min(23, throughHour))).map { h in sum += max(0, hourly[h]); return sum }
    }


    public static let morningTitle = "This morning"

    /// The folded score line: "Readiness 84 · Sleep 91", the parts that have a score; nil with neither.
    public static func morningLine(readiness: Int?, sleep: Int?) -> String? {
        let parts = [readiness.map { "Readiness \($0)" }, sleep.map { "Sleep \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public static let stepsNowTitle = "Steps so far"
    public static let yourDayTitle = "Your day"

    /// "Compared with you: 600 ahead of your usual by 14:00", "... 300 behind ...", or "right on your usual"
    /// when within `StepPaceComparison.steadyBandSteps`. `throughHour` is the last whole hour counted.
    public static func paceLine(delta: Int, throughHour: Int) -> String {
        let by = AutoSyncPolicy.clock(min(24, throughHour + 1) % 24 * 60)
        if abs(delta) < StepPaceComparison.steadyBandSteps {
            return "Compared with you: right on your usual pace by \(by)"
        }
        let amount = Wording.steps(abs(delta)) ?? "\(abs(delta))"
        return "Compared with you: \(amount) \(delta > 0 ? "ahead of" : "behind") your usual by \(by)"
    }

    /// "On track for about 9,100 today." from the projection rounded to 100 steps.
    public static func trackLine(projected: Int) -> String {
        "On track for about \(Wording.steps(projected) ?? "\(projected)") today."
    }

    /// Without three earlier days with steps there is no usual pace yet.
    public static let noPaceYet = "Your usual pace shows after 3 days with steps."

    public static let tonightTitle = "Tonight"

    /// "Lights out by 23:00"
    public static func lightsOut(_ value: String) -> String { "Lights out by \(value)" }

    /// How long until a minute of the day, from now, across midnight: "in 2 h 30 m", or nil when it is now
    /// or past (more than 12 hours away reads as past).
    public static func until(_ minute: Int, from now: Int) -> String? {
        let gap = ((minute - now) % 1440 + 1440) % 1440
        guard gap > 0, gap <= 12 * 60 else { return nil }
        return "in \(DashboardWording.shortDuration(gap))"
    }

    // MARK: the night page

    public static let nightTitle = "Good night"
    public static let nightLine = "Your ring keeps recording while you sleep. Everything will be here in the morning."
    public static let wakeTitle = "Wake-up"
    public static let batteryTitle = "Ring battery"
    public static let showNumbers = "Show today's numbers"

    /// "06:30 · in 6 h 50 m", or the time alone at the moment itself.
    public static func wakeLine(wakeMinute: Int, now: Int) -> String {
        let clock = AutoSyncPolicy.clock((wakeMinute % 1440 + 1440) % 1440)
        return until(wakeMinute, from: now).map { "\(clock) · \($0)" } ?? clock
    }

    /// "58%, enough until morning", "18%, may run low before morning", or "58%" when how long it lasts is not
    /// known. `hoursLeft` is the battery card's estimate; `minutesToWake` how long until the wake-up time.
    public static func batteryLine(percent: Int?, hoursLeft: Double?, minutesToWake: Int,
                                   until: String = "morning") -> String? {
        guard let percent else { return nil }
        guard let hoursLeft else { return "\(percent)%" }
        return hoursLeft * 60 >= Double(minutesToWake)
            ? "\(percent)%, enough until \(until)"
            : "\(percent)%, may run low before \(until)"
    }

    /// Minutes from `now` to the next `minute` of the day (0 when it is now).
    public static func minutesUntil(_ minute: Int, from now: Int) -> Int {
        ((minute - now) % 1440 + 1440) % 1440
    }
}
