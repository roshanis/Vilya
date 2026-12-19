/// The words for the sleep debt and regularity module on the Last night card. Takes plain numbers, so it
/// is tested here without RingKit. The rules behind the numbers: docs/SCORES.md "Sleep debt and regularity".
public enum SleepBalanceWording {
    public static let debtTitle = "Sleep debt"
    public static let regularityTitle = "Regularity"

    /// "None", "45 m", "3 h 20 m" (`DashboardWording.shortDuration`); nil while there are too few nights.
    public static func debtValue(_ minutes: Int?) -> String? {
        guard let m = minutes else { return nil }
        return m == 0 ? "None" : DashboardWording.shortDuration(m)
    }

    /// The line under the debt. `needIsOwn`: the need is one the person set in the Ring tab.
    public static func debtCaption(debt: Int?, nights: Int, need: Int, needIsPersonal: Bool,
                                   needIsOwn: Bool = false) -> String {
        guard let debt else {
            return "Needs sleep from 4 of the last 7 nights (\(nights) so far)."
        }
        let band: String
        if debt == 0 {
            band = "You met your sleep need on each of the last \(nights) nights."
        } else if debt < 120 {
            band = "Low: a little short over the last \(nights) nights."
        } else if debt <= 300 {
            // Not "pay it back": long nights never take debt off (docs/SCORES.md). Earlier nights only stop
            // it growing, and each short night leaves the count after 7 days.
            band = "Moderate: 2 to 5 hours short over the last \(nights) nights. Earlier nights keep it from growing."
        } else {
            band = "High: over 5 hours short over the last \(nights) nights. Earlier bedtimes for a few nights help most."
        }
        let needText = DashboardWording.shortDuration(need)
        // Not "your usual": the morning note's usual night comes from other nights and is not kept between 7
        // and 9 hours, so the two can differ. The line names the nights the need comes from (docs/SCORES.md
        // "Sleep debt and regularity").
        if needIsOwn {
            return band + " Measured against your own sleep need of \(needText) a night (Ring tab > Your sleep need)."
        }
        let basis = needIsPersonal
            ? "Measured against a need of \(needText) a night (the middle length of your nights in the 4 weeks "
                + "before the last 7 days, kept between \(DashboardWording.shortDuration(420)) and "
                + "\(DashboardWording.shortDuration(540)))."
            : "Measured against \(needText) a night until there are 7 nights in the 4 weeks before the last 7 days."
        return band + " " + basis
    }

    /// "Steady", "Fairly steady", "Irregular" (the plan's bands: 85+, 70-84, under 70).
    public static func regularityBand(_ score: Int) -> String {
        if score >= 85 { return "Steady" }
        if score >= 70 { return "Fairly steady" }
        return "Irregular"
    }

    /// "82 · Fairly steady"; nil while there are too few nights.
    public static func regularityValue(_ score: Int?) -> String? {
        guard let score else { return nil }
        return "\(score) · " + regularityBand(score)
    }

    /// The line under regularity.
    public static func regularityCaption(score: Int?, spread: Int?, nights: Int) -> String {
        guard score != nil, let spread else {
            return "Needs sleep from 4 of the last 7 nights (\(nights) so far)."
        }
        if spread <= 15 {
            return "Your bedtime and wake time stayed within about 15 minutes over the last \(nights) nights."
        }
        return "Your bedtime and wake time moved by about \(DashboardWording.shortDuration(spread)) "
            + "over the last \(nights) nights. Going to bed and getting up at the same times helps sleep."
    }

    /// One VoiceOver sentence for the whole module.
    public static func spoken(debt: Int?, regularity: Int?, nights: Int) -> String {
        guard let debt, let regularity else {
            return "Sleep debt and regularity need sleep from 4 of the last 7 nights. \(nights) so far."
        }
        let debtText = debt == 0 ? "no sleep debt" : "sleep debt \(DashboardWording.shortDuration(debt))"
        return "Over the last \(nights) nights, \(debtText). Regularity \(regularity), "
            + regularityBand(regularity).lowercased() + "."
    }

    // MARK: your own sleep need and the 14-night picture

    /// Where the Ring tab keeps the need the person set, in minutes (0 or missing = Automatic).
    public static let ownNeedKey = "sleep.own-need-minutes"
    public static let ownNeedTitle = "Your sleep need"
    public static let automatic = "Automatic"

    /// "Automatic", or "8 h 15 m".
    public static func needChoice(_ minutes: Int?) -> String {
        guard let minutes else { return automatic }
        return DashboardWording.shortDuration(minutes)
    }

    /// The footer under the setting.
    public static let ownNeedFooter = "Automatic uses the middle length of your nights in the 4 weeks before the "
        + "last 7 days, kept between 7 h and 9 h. Your usual night is not always what your body needs: in sleep "
        + "lab studies, people given room to sleep slept about an hour more than their habit. A need you set "
        + "here is used for Sleep debt, Tonight's bedtime and the times Today turns to evening and night."

    /// The hint under Sleep debt while the need is automatic and the usual night is under 7 h.
    public static func shortUsualHint(usual: Int) -> String {
        "Your usual night lately is \(DashboardWording.shortDuration(usual)). That may be less than your body "
            + "needs: in sleep lab studies, people given room to sleep slept about an hour more than their habit. "
            + "You can set your own sleep need in the Ring tab."
    }

    public static let pictureTitle = "Last 14 nights"

    /// The line under the picture.
    public static func pictureCaption(need: Int) -> String {
        "One bar per night, time in bed. The dashed line is your sleep need, \(DashboardWording.shortDuration(need)). "
            + "A night with no record has no bar."
    }

    /// The picture shows once it has at least this many nights.
    public static let pictureMinNights = 4

    /// One VoiceOver sentence for the picture: "Last 14 nights: 12 recorded, 5 shorter than your sleep need of
    /// 8 h. Shortest 5 h 50 m, longest 8 h 40 m."
    public static func pictureSpoken(_ nights: [Int?], need: Int) -> String {
        let recorded = nights.compactMap { $0 }
        guard let lo = recorded.min(), let hi = recorded.max() else {
            return "Last \(nights.count) nights: none recorded."
        }
        let short = recorded.filter { $0 < need }.count
        return "Last \(nights.count) nights: \(recorded.count) recorded, \(short) shorter than your sleep need of "
            + "\(DashboardWording.shortDuration(need)). Shortest \(DashboardWording.shortDuration(lo)), "
            + "longest \(DashboardWording.shortDuration(hi))."
    }
}
