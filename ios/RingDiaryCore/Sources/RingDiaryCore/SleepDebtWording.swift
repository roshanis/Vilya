import Foundation

// SleepDebtWording: calm, wellness-only wording and local preference keys for the two-week Sleep balance
// and chronobiology details sheet (docs/SLEEP.md "Two-week Sleep balance and chronobiology").
// Pure Swift in RingDiaryCore so every string is tested for W1 wellness compliance and clarity without UIKit.

/// Local AppStorage keys for optional Sleep Debt display preferences (both default to off / automatic, P4).
public enum SleepDebtPreferences {
    /// Custom sleep need in minutes (0 = Automatic from your own history; otherwise 360...600 in 15-min steps).
    public static let customNeedKey = "sleepDebt.customNeedMinutes"
    /// Words-only mode: hides exact debt hours/minutes for a gentler view (off by default, P4).
    public static let wordsOnlyKey = "sleepDebt.wordsOnly"
    /// Preset choices for the manual sleep need picker (7 h 00 m through 9 h 00 m in 15-min steps).
    public static let customChoices: [Int] = stride(from: 420, through: 540, by: 15).map { $0 }
}

/// Pure state helper for the Sleep need target picker: keeps the displayed selection consistent with
/// the computed profile and defers persisting/retrying when a live BLE sync temporarily refuses reads.
public struct SleepNeedPickerState: Equatable, Sendable {
    public var displayedMinutes: Int
    public var persistedMinutes: Int
    public var pendingMinutes: Int?
    public var syncBusy: Bool

    public init(displayedMinutes: Int, persistedMinutes: Int) {
        self.displayedMinutes = displayedMinutes
        self.persistedMinutes = persistedMinutes
        self.pendingMinutes = nil
        self.syncBusy = false
    }

    /// Applies the result of attempting to recompute the profile for `requestedMinutes` (`0` = Automatic).
    public mutating func applyAttempt(requestedMinutes: Int, succeeded: Bool) {
        if succeeded {
            displayedMinutes = requestedMinutes
            persistedMinutes = requestedMinutes
            pendingMinutes = nil
            syncBusy = false
        } else {
            // Roll selection back to the profile actually on screen and queue a retry once sync finishes.
            pendingMinutes = requestedMinutes
            syncBusy = true
        }
    }
}

public enum SleepDebtWording {
    public static let sheetTitle = "Sleep balance"
    public static let buttonTitle = "Sleep balance and body clock"
    public static let wordsOnlyTitle = "Words only (hide hours)"
    public static let needPickerTitle = "Sleep need target"
    public static let automaticLabel = "Automatic"
    public static let syncBusyLine = "A sync is running. Your target choice will apply once sync finishes."

    /// Calm, plain band label. Never uses alarm or clinical words.
    public static func bandLabel(_ band: String) -> String {
        switch band {
        case "none": return "Caught up"
        case "low": return "Slightly short"
        case "moderate": return "Moderate shortfall"
        case "high": return "Larger shortfall"
        default: return "Learning"
        }
    }

    /// Headline shown at the top of the details sheet. Honours Words-only mode by omitting exact hours,
    /// and avoids saying "Caught up" when the automatic target moved down over the last week.
    public static func headline(totalMinutes: Int?, band: String?, wordsOnly: Bool,
                                needShiftMinutes: Int = 0, isManual: Bool = false) -> String {
        guard let total = totalMinutes, let band else {
            return "Needs at least 2 recent nights (5 of 14)"
        }
        let zeroLabel = (!isManual && needShiftMinutes <= -10) ? "At updated target" : bandLabel(band)
        if wordsOnly {
            return total == 0 ? zeroLabel : bandLabel(band)
        }
        return total == 0 ? "None · \(zeroLabel)" : "\(DashboardWording.shortDuration(total)) · \(bandLabel(band))"
    }

    /// Plain notice when the automatic 12-week target shifted by at least 10 minutes over the last week,
    /// keeping a baseline change distinct from overnight recovery.
    public static func needShiftLine(shiftMinutes: Int, isManual: Bool) -> String? {
        guard !isManual, abs(shiftMinutes) >= 10 else { return nil }
        let dir = shiftMinutes < 0 ? "down" : "up"
        return "Your automatic target moved \(dir) by \(DashboardWording.shortDuration(abs(shiftMinutes))) over the last week as your longer history changed, separate from overnight recovery."
    }

    /// Plain reconciliation line when the Last night card's 7-night 4-week target differs from this sheet's
    /// 12-week or chosen target by at least 10 minutes.
    public static func targetReconciliationLine(shortWindowNeed: Int?, twoWeekNeed: Int,
                                                isManual: Bool) -> String? {
        guard let shortNeed = shortWindowNeed, abs(shortNeed - twoWeekNeed) >= 10 else { return nil }
        let sevenText = DashboardWording.shortDuration(shortNeed)
        let fourteenText = DashboardWording.shortDuration(twoWeekNeed)
        let targetDesc = isManual ? "your chosen \(fourteenText) target" : "your steadier 12-week target (\(fourteenText))"
        return "The 7-night summary on Last night compares against your recent 4-week target (\(sevenText)), while this two-week view uses \(targetDesc)."
    }

    /// Transparent one-line method disclosure (App Store 1.4.1).
    public static func methodLine(recordedNights: Int, needMinutes: Int, isManual: Bool,
                                  driftProtected: Bool, priorNights: Int) -> String {
        let needText = DashboardWording.shortDuration(needMinutes)
        let windowNote = "Counts time in bed (start to end) over \(recordedNights) of the last 14 nights: "
            + "last 7 nights in full, nights 8 to 14 at half weight, and extra sleep at half credit (up to 45 m/night). An estimate."
        if isManual {
            return "Measured against your chosen \(needText) target. " + windowNote
        }
        if priorNights < 7 {
            return "Measured against \(needText) until there are 7 earlier nights. " + windowNote
        }
        if driftProtected {
            return "Measured against an estimated \(needText) from your steadier 12-week history so a short stretch does not reset your baseline. " + windowNote
        }
        return "Measured against an estimated \(needText) from up to 12 weeks of your own nights (kept between 7 h and 9 h). " + windowNote
    }

    /// Acute vs. chronic breakdown sentence.
    public static func breakdownLine(acuteMinutes: Int, chronicMinutes: Int, recoveryNights: Int,
                                     wordsOnly: Bool) -> String {
        if acuteMinutes == 0 && chronicMinutes == 0 {
            return "You stayed near or above your target over the last two weeks."
        }
        if wordsOnly {
            if chronicMinutes >= 60 {
                return "Part of this shortfall built up across earlier nights. A few steady nights at your usual length bring it down gradually."
            }
            return "Most of this shortfall is from the last few nights. Watch the two-week trend rather than one night."
        }
        let parts = "Last 7 nights: \(DashboardWording.shortDuration(acuteMinutes)). "
            + "Carried from nights 8 to 14: \(DashboardWording.shortDuration(chronicMinutes))."
        if recoveryNights > 0 {
            return parts + " At 30 m earlier a night, this clears in roughly \(recoveryNights) \(recoveryNights == 1 ? "night" : "nights")."
        }
        return parts + " Short weeks are common. Watch the trend, not one night."
    }

    /// Personal week comparison sentence (shown once >= 8 prior weeks exist).
    public static func weekComparisonLine(weeksLower: Int, weeksHigher: Int, weeksCompared: Int,
                                          medianMinutes: Int, wordsOnly: Bool) -> String {
        if weeksLower >= (weeksCompared * 2) / 3 {
            return "Higher than \(weeksLower) of your last \(weeksCompared) weeks."
        }
        if weeksHigher >= (weeksCompared * 2) / 3 {
            return "Lower than \(weeksHigher) of your last \(weeksCompared) weeks."
        }
        if wordsOnly {
            return "In line with your own last \(weeksCompared) weeks."
        }
        return "Near your own \(weeksCompared)-week middle of \(DashboardWording.shortDuration(medianMinutes))."
    }

    /// Free-day (weekend) rebound clue when >= 30 min longer on weekends than weekdays.
    public static func freeDayGapLine(gapMinutes: Int) -> String? {
        guard gapMinutes >= 30 else { return nil }
        return "On weekends you averaged \(DashboardWording.shortDuration(gapMinutes)) longer in bed than on weekdays, "
            + "a clue your weekday schedule may run shorter than your natural length."
    }

    /// Clock formatting ("23:15") from minute of day (`0..<1440`).
    public static func clock(_ minuteOfDay: Int) -> String {
        let m = ((minuteOfDay % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", m / 60, m % 60)
    }

    /// Sleep Gate & Wake Maintenance Zone explanation.
    public static func sleepGateLine(gateStart: Int, gateEnd: Int, advanceMinutes: Int,
                                     wmzStart: Int, wmzEnd: Int) -> String {
        let window = "\(clock(gateStart)) to \(clock(gateEnd))"
        let wmz = "\(clock(wmzStart)) to \(clock(wmzEnd))"
        if advanceMinutes > 0 {
            return "Tonight's sleep gate: \(window) (\(advanceMinutes) m earlier than your recent average). "
                + "Advancing gently avoids your wake maintenance window (\(wmz)), when going to bed much earlier often feels harder to fall asleep."
        }
        return "Tonight's usual sleep gate: \(window). Your wake maintenance window runs roughly \(wmz)."
    }

    /// Optional early-afternoon nap window line.
    public static func napWindowLine(start: Int?, end: Int?) -> String? {
        guard let start, let end else { return nil }
        return "Optional short afternoon rest window: \(clock(start)) to \(clock(end)), early enough to leave tonight's sleep pressure intact."
    }

    /// Circadian phase summary line (L5/HR nadir anchor + social jetlag + last night's shift).
    public static func circadianLine(bioMidpoint: Int?, socialJetlag: Int?, lastShift: Int?) -> String {
        var sentences: [String] = []
        if let mid = bioMidpoint {
            sentences.append("Estimated body-clock mid-sleep around \(clock(mid)) (from your quietest movement hours and overnight heart rate low point).")
        }
        if let sj = socialJetlag, sj >= 30 {
            sentences.append("Weekend schedule shifts by about \(DashboardWording.shortDuration(sj)) compared with weekdays.")
        }
        if let shift = lastShift {
            let mag = abs(shift)
            if mag < 20 {
                sentences.append("Last night lined up closely with your usual rhythm.")
            } else if shift > 0 {
                sentences.append("Last night ran about \(DashboardWording.shortDuration(mag)) later than your usual rhythm.")
            } else {
                sentences.append("Last night ran about \(DashboardWording.shortDuration(mag)) earlier than your usual rhythm.")
            }
        }
        return sentences.isEmpty
            ? "Needs more nights with movement and overnight heart rate to estimate your rhythm."
            : sentences.joined(separator: " ")
    }

    /// Personal recovery sensitivity summary from the user's own 90-day history.
    public static func recoveryProfileLine(hrvDeltaPct: Double?, rhrDeltaBpm: Double?,
                                           typicalRecoveryNights: Int?, driver: String) -> String? {
        var parts: [String] = []
        if let hrv = hrvDeltaPct, abs(hrv) >= 4.0 {
            let rounded = Int(abs(hrv).rounded())
            let dir = hrv < 0 ? "lower" : "higher"
            parts.append("On higher-shortfall stretches, your overnight HRV averaged about \(rounded)% \(dir)")
        }
        if let rhr = rhrDeltaBpm, abs(rhr) >= 1.0 {
            let formatted = String(format: "%.1f", abs(rhr))
            let dir = rhr > 0 ? "higher" : "lower"
            if parts.isEmpty {
                parts.append("On higher-shortfall stretches, your resting heart rate averaged \(formatted) bpm \(dir)")
            } else {
                parts[0] += " and resting heart rate ran \(formatted) bpm \(dir)"
            }
        }
        if !parts.isEmpty { parts[0] += "." }
        if let nights = typicalRecoveryNights {
            parts.append("In past stretches, your nights typically returned to balance in about \(nights) \(nights == 1 ? "night" : "nights").")
        }
        switch driver {
        case "duration":
            parts.append("In your history, total time in bed lined up more closely with overnight recovery than bedtime consistency.")
        case "timing":
            parts.append("In your history, steady bedtimes lined up more closely with overnight recovery than total length alone.")
        case "both":
            parts.append("In your history, both time in bed and steady bedtimes lined up with overnight recovery.")
        default:
            break
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Calm wellness observation when morning check-ins stay positive while multi-night shortfall and
    /// overnight physiology have shifted. Never diagnoses or names any condition (W1).
    public static func adaptationBlindnessLine(positiveCheckIns: Int, recentCheckIns: Int,
                                               hrvDeltaPct: Double?, rhrDeltaBpm: Double?,
                                               nadirDelayMinutes: Int?) -> String {
        var signals: [String] = []
        if let h = hrvDeltaPct, h <= -8.0 {
            signals.append("overnight HRV ran \(Int(abs(h).rounded()))% below your usual")
        }
        if let r = rhrDeltaBpm, r >= 2.0 {
            signals.append("resting heart rate ran \(String(format: "%.1f", r)) bpm above your usual")
        }
        if let d = nadirDelayMinutes, d >= 45 {
            signals.append("your heart rate low point arrived about \(DashboardWording.shortDuration(d)) later than usual")
        }
        let bodyPart = signals.isEmpty ? "your overnight readings shifted from usual" : signals.joined(separator: " and ")
        return "You rated \(positiveCheckIns) of your last \(recentCheckIns) mornings Good or Great while your ring recorded a multi-night shortfall and \(bodyPart). "
            + "During multi-night sleep loss, how rested you feel often levels off before overnight recovery catches up."
    }

    /// Honest disclaimer footer (always shown at the bottom of the details sheet).
    public static let honestyFooter =
        "Uses sleep start and end times, 15-minute movement, overnight heart rate, HRV, and your morning check-ins. "
        + "Firmware sleep stages are not used for Sleep balance. " + Wording.notMedical

    /// All fixed wording strings for W1 wellness-wording tests.
    public static let allStaticTexts: [String] = [
        sheetTitle, buttonTitle, wordsOnlyTitle, needPickerTitle, automaticLabel, syncBusyLine, honestyFooter
    ]
}
