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

    /// The day starts at 11:00 (the owner asked for it: at 11:15 the page still said "Good morning"; the
    /// wake-up time is never later than 10:00, so the morning is at least an hour long), and the evening at 18:00, the same minute the
    /// Ambient look turns to dusk. The night starts `nightDelay` minutes after bedtime, so tagging the day
    /// at bedtime is never cut off.
    public static let dayMinute = 11 * 60
    public static let nightDelay = 30
    public static let eveningMinute = AmbientLook.eveningMinute

    /// Bedtime for the moments: the wake-up time minus the sleep need, as "Tonight's bedtime" counts it,
    /// with the 8 h default need when the need is not known yet.
    public static func bedtimeMinute(wakeMinute: Int, needMinutes: Int?) -> Int {
        let need = needMinutes.flatMap { (60...(20 * 60)).contains($0) ? $0 : nil } ?? 8 * 60
        return TonightBedtime.minute(wakeMinute: wakeMinute, needMinutes: need)
    }

    /// The moment for today's page, or nil when the page keeps its one fixed order: a past day
    /// (`minuteOfDay` nil) or the switch turned on.
    /// - Night: from 30 minutes after bedtime to the wake-up time.
    /// - Morning: from the wake-up time to 11:00.
    /// - Day: from 11:00 to 18:00.
    /// - Evening: from 18:00 to 30 minutes after bedtime, also after midnight when bedtime is later.
    public static func moment(minuteOfDay: Int?, wakeMinute: Int, needMinutes: Int?,
                              sameOrderAllDay: Bool = false) -> Moment? {
        guard !sameOrderAllDay, let minuteOfDay else { return nil }
        let now = (minuteOfDay % 1440 + 1440) % 1440
        let wake = (wakeMinute % 1440 + 1440) % 1440
        let bed = bedtimeMinute(wakeMinute: wake, needMinutes: needMinutes)
        // Counted from noon, so 23:30 comes before 00:30 and the night runs from bed to wake without a break.
        let n = TonightBedtime.fromNoon(now)
        let b = max(TonightBedtime.fromNoon(bed) + nightDelay, TonightBedtime.fromNoon(eveningMinute))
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
            return [.stepsNow, .drift, .hero, .checkin, .nudges, .day, .activity, .timeline, .readiness, .sleep,
                    .activityScore, .night, .vitals, .tags]
        case .evening, .night:
            return [.yourDay, .drift, .lightsOut, .tags, .battery, .hero, .checkin, .nudges, .day, .activity,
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

    /// The page's title for the moment, in place of "Today": "Good morning", "This afternoon", "This
    /// evening". Nil at night (the night page has its own) and for the fixed order.
    public static func title(_ moment: Moment?) -> String? {
        switch moment {
        case .morning: return "Good morning"
        case .day: return "This afternoon"
        case .evening: return "This evening"
        case .night, nil: return nil
        }
    }

    /// A small symbol beside the title, so the moment shows without colour too (Plain, Increase Contrast).
    public static func symbol(_ moment: Moment?) -> String? {
        switch moment {
        case .morning: return "sunrise"
        case .day: return "sun.max"
        case .evening: return "sunset"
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


    /// First and last hour on the step chart's axis.
    public static let chartHours = 6...22

    /// Running totals as chart points at the END of each hour: the total through 13:59 sits at 14, where
    /// "by 14:00" says it is. Only the hours on the chart's axis (06 to 22).
    public static func chartPoints(_ totals: [Int]) -> [(hour: Int, total: Int)] {
        totals.enumerated().compactMap { h, total in
            chartHours.contains(h + 1) ? (hour: h + 1, total: total) : nil
        }
    }

    /// What VoiceOver reads for the step chart: "5,072 steps by 14:00, your usual by then 6,031". The
    /// usual is left out at 0, as in `paceLine`; empty with no hour counted yet.
    public static func chartSummary(today: [Int], usual: [Int]) -> String {
        guard let steps = today.last else { return "" }
        let by = AutoSyncPolicy.clock(today.count % 24 * 60)
        var text = "\(Wording.steps(steps) ?? "\(steps)") steps by \(by)"
        if usual.indices.contains(today.count - 1), usual[today.count - 1] > 0 {
            let u = usual[today.count - 1]
            text += ", your usual by then \(Wording.steps(u) ?? "\(u)")"
        }
        return text
    }

    public static let morningTitle = "This morning"

    /// The folded score line: "Readiness 84 · Sleep 91", the parts that have a score; nil with neither.
    public static func morningLine(readiness: Int?, sleep: Int?) -> String? {
        let parts = [readiness.map { "Readiness \($0)" }, sleep.map { "Sleep \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public static let stepsNowTitle = "Steps so far"
    public static let yourDayTitle = "Your day"

    /// The big step number on "Steps so far" and "Your day": "–" until today's steps were read (never a
    /// "0" that was not measured), else the steps, a measured 0 included.
    public static func stepsValue(steps: Int?, read: Bool) -> String {
        guard read else { return "–" }
        return Wording.steps(steps ?? 0) ?? "0"
    }

    /// "Usually 4,600 by 14:00": the person's own usual by the end of the last whole hour counted. No
    /// "ahead" or "behind": the steps are above it, the usual is said beside them, and that is all.
    /// Nil when the usual by then is 0 (early morning): "Usually 0" tells the person nothing.
    public static func paceLine(usualByNow: Int, throughHour: Int) -> String? {
        guard usualByNow > 0 else { return nil }
        let by = AutoSyncPolicy.clock((throughHour + 1) % 24 * 60)
        return "Usually \(Wording.steps(usualByNow) ?? "\(usualByNow)") by \(by)"
    }

    /// "At your usual pace, about 9,100 by tonight." from the projection rounded to 100 steps.
    public static func trackLine(projected: Int) -> String {
        "At your usual pace, about \(Wording.steps(projected) ?? "\(projected)") by tonight."
    }

    /// Without three earlier days with steps there is no usual pace yet.
    public static let noPaceYet = "Your usual pace shows after 3 days with steps."
    /// Before today's first read of the steps: no number at all, never a "0" that is only a sync away.
    public static let noStepsYet = "Today's steps appear after the next sync."
    /// A read of the steps older than this many minutes says when it was and how to update it.
    public static let staleStepsMinutes = 120

    /// "Steps read at 14:05", or "Steps read at 07:42 · pull down to update" once the read is 2 hours old.
    public static func readLine(readMinute: Int, now: Int) -> String {
        let clock = AutoSyncPolicy.clock((readMinute % 1440 + 1440) % 1440)
        return minutesUntil(now, from: readMinute) >= staleStepsMinutes
            ? "Steps read at \(clock) · pull down to update" : "Steps read at \(clock)"
    }

    public static let tonightTitle = "Tonight"

    /// The night ahead as a window, not a deadline: "23:00 – 06:30".
    public static func bedWindow(bedMinute: Int, wakeMinute: Int) -> String {
        "\(AutoSyncPolicy.clock((bedMinute % 1440 + 1440) % 1440)) – \(AutoSyncPolicy.clock((wakeMinute % 1440 + 1440) % 1440))"
    }

    // MARK: the night page

    public static let nightTitle = "Good night"
    /// Never a claim that the ring is recording right now: the phone has no live link to it at night.
    public static let nightLine = "Rest well. Everything will be here in the morning."
    public static let wakeTitle = "Wake-up"
    public static let batteryTitle = "Ring battery"
    public static let showNumbers = "Show today's numbers"
    public static let backToNight = "Back to Good night"

    /// "06:30": the wake-up time alone, no countdown.
    public static func wakeLine(wakeMinute: Int) -> String {
        AutoSyncPolicy.clock((wakeMinute % 1440 + 1440) % 1440)
    }

    /// "58% · enough through morning" when the battery card's estimate lasts to the wake-up time, else the
    /// level alone ("18%"), never in an alarm colour; nil without a level. `minutesToWake` is how long until
    /// the wake-up time. The estimate counts from the last battery reading, `minutesSinceReading` ago, so
    /// that time is taken off it first: 11 hours left at 10:00 is not enough at 22:00. With the reading's
    /// age unknown (nil) or in the future, there is no assurance, only the level.
    public static func batteryLine(percent: Int?, hoursLeft: Double?, minutesSinceReading: Int?,
                                   minutesToWake: Int) -> String? {
        guard let percent else { return nil }
        guard let hoursLeft, let since = minutesSinceReading, since >= 0,
              hoursLeft * 60 - Double(since) >= Double(minutesToWake) else { return "\(percent)%" }
        return "\(percent)% · enough through morning"
    }

    /// Minutes from `now` to the next `minute` of the day (0 when it is now).
    public static func minutesUntil(_ minute: Int, from now: Int) -> Int {
        ((minute - now) % 1440 + 1440) % 1440
    }
}
