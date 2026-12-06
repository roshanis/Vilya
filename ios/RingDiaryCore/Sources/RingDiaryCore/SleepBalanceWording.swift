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

    /// The line under the debt.
    public static func debtCaption(debt: Int?, nights: Int, need: Int, needIsPersonal: Bool) -> String {
        guard let debt else {
            return "Needs sleep from 4 of the last 7 nights (\(nights) so far)."
        }
        let band: String
        if debt == 0 {
            band = "You met your sleep need on each of the last \(nights) nights."
        } else if debt < 120 {
            band = "Low: a little short over the last \(nights) nights."
        } else if debt <= 300 {
            band = "Moderate: a few early nights would pay it back."
        } else {
            band = "High: over 5 hours short in a week. Earlier bedtimes for a few nights help most."
        }
        let needText = DashboardWording.shortDuration(need)
        // Not "your usual": the morning note's usual night comes from other nights and is not kept between 7
        // and 9 hours, so the two can differ. The line names the nights the need comes from (docs/SCORES.md
        // "Sleep debt and regularity").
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
}
