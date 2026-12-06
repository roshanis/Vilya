// Sleep debt and bedtime regularity over the last 7 nights. Phone only: the Mac's scores.py has no
// counterpart yet, so nothing here feeds the Sleep, Readiness or Activity scores or their golden files.
// Rules (docs/SCORES.md "Sleep debt and regularity"):
// - A night's length is the sleep record from start to end (awake minutes inside it included), the
//   same "in bed" number as the morning note. Firmware sleep stages are not used: they are unproven.
// - Sleep need is the median length of up to 28 earlier nights, never under 7 h and never over 9 h.
//   With fewer than 7 earlier nights it is 8 h.
// - Sleep debt is the sum, over the last 7 nights that have a record, of how far each fell short of the
//   need. Long nights do not pay it back. It needs at least 4 of the 7 nights.
// - Regularity compares bedtimes and wake times over the same 7 nights: the average of their standard
//   deviations in minutes. 100 at 15 minutes or less, 0 at 90 minutes or more, straight between. It
//   needs at least 4 nights.
import RingTime

public struct SleepBalance: Equatable, Sendable {
    /// Nights with a record among the last 7 (the day's own night included).
    public var nights: Int
    /// The need the debt is measured against, in minutes.
    public var needMinutes: Int
    /// True when the need is the person's own (7 or more earlier nights), false when it is the 8 h default.
    public var needIsPersonal: Bool
    /// Minutes short over the last 7 nights, or nil with fewer than `minNights` nights.
    public var debtMinutes: Int?
    /// 0-100, or nil with fewer than `minNights` nights.
    public var regularity: Int?
    /// How much bedtimes and wake times move, in minutes (the average of the two standard deviations).
    public var spreadMinutes: Int?

    public init(nights: Int, needMinutes: Int, needIsPersonal: Bool, debtMinutes: Int?, regularity: Int?,
                spreadMinutes: Int?) {
        self.nights = nights
        self.needMinutes = needMinutes
        self.needIsPersonal = needIsPersonal
        self.debtMinutes = debtMinutes
        self.regularity = regularity
        self.spreadMinutes = spreadMinutes
    }

    /// The window: the day itself and the 6 days before.
    public static let windowDays = 7
    /// Nights needed in the window.
    public static let minNights = 4
    /// Earlier nights the personal need is taken from, and how many it needs.
    public static let needLookback = 28
    public static let minNeedNights = 7
    public static let defaultNeed = 480
    public static let needFloor = 420
    public static let needCeiling = 540
    /// Nights shorter than this are left out (a ring taken off early, a nap read as a night).
    public static let shortestNight = 180
    /// Regularity: 100 at or under `steadySpread` minutes, 0 at or over `loosestSpread`.
    public static let steadySpread = 15.0
    public static let loosestSpread = 90.0

    /// Debt bands: under 2 h low, 2 to 5 h moderate, over 5 h high (docs/SCORES.md "Sleep debt and regularity").
    public enum DebtBand: String, Equatable, Sendable {
        case none, low, moderate, high
    }

    public var debtBand: DebtBand? {
        guard let d = debtMinutes else { return nil }
        if d == 0 { return DebtBand.none }
        if d < 120 { return .low }
        if d <= 300 { return .moderate }
        return .high
    }

    /// The balance for the night that ended on `day`. `nightFor` gives the night that ended on a day
    /// (`store.sleep_for_day`), or nil.
    public static func compute(day: RingDay, nightFor: (RingDay) -> SleepRecord?) -> SleepBalance {
        func usable(_ back: Int) -> SleepRecord? {
            guard let d = day.adding(days: -back), let n = nightFor(d), n.lengthMinutes >= shortestNight,
                  n.lengthMinutes <= 16 * 60 else { return nil }
            return n
        }
        let recent = (0..<windowDays).compactMap(usable)
        let earlier = (windowDays..<(windowDays + needLookback)).compactMap(usable).map(\.lengthMinutes)

        let personal = earlier.count >= minNeedNights
        let need = personal ? min(needCeiling, max(needFloor, median(earlier))) : defaultNeed

        guard recent.count >= minNights else {
            return SleepBalance(nights: recent.count, needMinutes: need, needIsPersonal: personal,
                                debtMinutes: nil, regularity: nil, spreadMinutes: nil)
        }
        let debt = recent.reduce(0) { $0 + max(0, need - $1.lengthMinutes) }

        // Bedtimes counted from noon, so 23:30 and 00:30 are an hour apart and not 23 hours; wake times
        // from 18:00, so 11:50 and 12:10 are 20 minutes apart.
        let beds = recent.map { Double(ClockMinutes.since(720, $0.start.minuteOfDay)) }
        let wakes = recent.map { Double(ClockMinutes.since(1080, $0.end.minuteOfDay)) }
        let spread = (standardDeviation(beds) + standardDeviation(wakes)) / 2
        let regularity: Double
        if spread <= steadySpread {
            regularity = 100
        } else if spread >= loosestSpread {
            regularity = 0
        } else {
            regularity = (loosestSpread - spread) / (loosestSpread - steadySpread) * 100
        }
        return SleepBalance(nights: recent.count, needMinutes: need, needIsPersonal: personal,
                            debtMinutes: debt, regularity: Int(regularity.rounded()),
                            spreadMinutes: Int(spread.rounded()))
    }

    /// The middle value; the lower of the two middle values for an even count (whole minutes, no halves).
    static func median(_ values: [Int]) -> Int {
        let s = values.sorted()
        return s[(s.count - 1) / 2]
    }

    /// Population standard deviation.
    static func standardDeviation(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        return variance.squareRoot()
    }
}

enum ClockMinutes {
    /// Minutes from the last time the clock showed `anchor` (a minute of the day) to `minuteOfDay`:
    /// with the anchor at noon (720), 12:00 is 0, 23:30 is 690, 00:30 is 750 and 11:59 is 1439.
    static func since(_ anchor: Int, _ minuteOfDay: Int) -> Int {
        (minuteOfDay - anchor + 1440) % 1440
    }
}
