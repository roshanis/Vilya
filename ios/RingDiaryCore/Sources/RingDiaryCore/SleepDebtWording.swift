import Foundation

// SleepDebtWording: calm, wellness-only wording and local preference keys for the two-week Sleep balance
// and body-clock details sheet (docs/SLEEP.md "Two-week Sleep balance and chronobiology").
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

/// Typed outcome when attempting to recompute the two-week Sleep balance profile for a chosen target.
public enum SleepNeedUpdateOutcome: Equatable, Sendable {
    case updated
    case busy
    case failed
}

/// Pure state helper for the Sleep need target picker: keeps the displayed selection consistent with
/// the computed profile, distinguishes live BLE sync busy from other read failures, sequences in-flight
/// requests, and triggers retry when `isSyncing` transitions `true -> false` (even if profile data is unchanged).
public struct SleepNeedPickerState: Equatable, Sendable {
    public enum Notice: Equatable, Sendable {
        case syncBusy
        case failed
    }

    public var displayedMinutes: Int
    public var persistedMinutes: Int
    public var pendingMinutes: Int?
    public var notice: Notice?
    public private(set) var activeRequestID: Int = 0

    public var syncBusy: Bool { notice == .syncBusy }
    public var updateFailed: Bool { notice == .failed }

    public init(displayedMinutes: Int, persistedMinutes: Int) {
        self.displayedMinutes = displayedMinutes
        self.persistedMinutes = persistedMinutes
        self.pendingMinutes = nil
        self.notice = nil
    }

    /// Starts a new target-update attempt and returns its monotonic request ID so earlier in-flight
    /// completions can never overwrite a newer choice.
    public mutating func beginRequest() -> Int {
        activeRequestID += 1
        return activeRequestID
    }

    /// Applies the typed outcome of `requestID` (`0` = Automatic). Returns false if superseded by a newer request.
    @discardableResult
    public mutating func applyOutcome(requestID: Int, requestedMinutes: Int,
                                      outcome: SleepNeedUpdateOutcome) -> Bool {
        guard requestID == activeRequestID else { return false }
        switch outcome {
        case .updated:
            displayedMinutes = requestedMinutes
            persistedMinutes = requestedMinutes
            pendingMinutes = nil
            notice = nil
        case .busy:
            displayedMinutes = persistedMinutes
            pendingMinutes = requestedMinutes
            notice = .syncBusy
        case .failed:
            displayedMinutes = persistedMinutes
            pendingMinutes = nil
            notice = .failed
        }
        return true
    }

    /// Called when `isSyncing` changes. When a running sync finishes (`true -> false`), returns any queued
    /// `pendingMinutes` so the sheet retries immediately even when the sync did not change `initialProfile`.
    public mutating func retryTargetOnSyncChange(wasSyncing: Bool, isSyncing: Bool) -> Int? {
        guard wasSyncing, !isSyncing else { return nil }
        if let pending = pendingMinutes {
            return pending
        }
        if notice == .syncBusy {
            notice = nil
        }
        return nil
    }

    /// Called when the parent hands down a refreshed profile. Returns a queued target to retry once sync is
    /// idle; otherwise adopts the refreshed profile's target.
    public mutating func handleProfileRefresh(customNeedMinutes: Int?, isSyncing: Bool) -> Int? {
        if let pending = pendingMinutes {
            return isSyncing ? nil : pending
        }
        let active = customNeedMinutes ?? 0
        displayedMinutes = active
        persistedMinutes = active
        notice = nil
        return nil
    }
}

public enum SleepDebtWording {
    public static let sheetTitle = "Sleep balance"
    public static let buttonTitle = "Sleep balance and body clock"
    public static let wordsOnlyTitle = "Words only (hide hours)"
    public static let needPickerTitle = "Sleep need target"
    public static let automaticLabel = "Automatic"
    public static let syncBusyLine = "A sync is running. Your target choice will apply once sync finishes."
    public static let updateFailedLine = "Couldn't update your target just now. Try choosing it again."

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

    /// Trailing summary shown on LastNightCard's Sleep balance row, aligned with `headline` so a downward
    /// automatic target shift never says "Caught up" on the card while saying "At updated target" in the sheet.
    public static func trailingSummary(totalMinutes: Int?, band: String?, wordsOnly: Bool,
                                       needShiftMinutes: Int = 0, isManual: Bool = false) -> String? {
        guard let total = totalMinutes, let band else { return nil }
        let shiftedZero = (total == 0 && !isManual && needShiftMinutes <= -10)
        if wordsOnly {
            return shiftedZero ? "At updated target" : bandLabel(band)
        }
        if total == 0 {
            return shiftedZero ? "At updated target" : "None"
        }
        return DashboardWording.shortDuration(total)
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

    /// Acute vs. chronic breakdown sentence describing only this person's recorded two-week ledger.
    public static func breakdownLine(acuteMinutes: Int, chronicMinutes: Int, recoveryNights: Int,
                                     wordsOnly: Bool) -> String {
        if acuteMinutes == 0 && chronicMinutes == 0 {
            return "Your recorded nights stayed near or above your target over the last two weeks."
        }
        if wordsOnly {
            if chronicMinutes >= 60 {
                return "Part of this shortfall carried over from nights 8 to 14, and the rest came from the last 7 nights."
            }
            return "Most of this shortfall came from your last 7 nights rather than the week before."
        }
        let parts = "Last 7 nights: \(DashboardWording.shortDuration(acuteMinutes)). "
            + "Carried from nights 8 to 14: \(DashboardWording.shortDuration(chronicMinutes))."
        if recoveryNights > 0 {
            return parts + " At 30 m above your target a night, this drops under 1 h in roughly \(recoveryNights) \(recoveryNights == 1 ? "night" : "nights")."
        }
        return parts + " Under 1 h clears as older nights roll past the two-week window."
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

    /// Free-day (weekend) difference across this person's own earlier 12-week history (>= 30 min).
    public static func freeDayGapLine(gapMinutes: Int) -> String? {
        guard gapMinutes >= 30 else { return nil }
        return "Across your earlier nights, weekends averaged \(DashboardWording.shortDuration(gapMinutes)) longer in bed than weekdays."
    }

    /// Clock formatting ("23:15") from minute of day (`0..<1440`).
    public static func clock(_ minuteOfDay: Int) -> String {
        let m = ((minuteOfDay % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", m / 60, m % 60)
    }

    /// Body-clock rhythm summary naming ONLY the recorded inputs actually used for `bioMidpoint`
    /// (movement and overnight heart rate low point, movement alone, heart rate low point alone, or sleep midpoints).
    public static func circadianLine(bioMidpoint: Int?, usesMovement: Bool = true, usesHeartRate: Bool = true,
                                     socialJetlag: Int?, lastShift: Int?) -> String {
        var sentences: [String] = []
        if let mid = bioMidpoint {
            let sourceText: String
            switch (usesMovement, usesHeartRate) {
            case (true, true):
                sourceText = "from your quietest movement hours and overnight heart rate low point"
            case (true, false):
                sourceText = "from your quietest movement hours"
            case (false, true):
                sourceText = "from your overnight heart rate low point"
            case (false, false):
                sourceText = "from your recorded sleep midpoints"
            }
            sentences.append("Estimated mid-sleep rhythm around \(clock(mid)) (\(sourceText)).")
        }
        if let sj = socialJetlag, sj >= 30 {
            sentences.append("Your weekend mid-sleep shifted by about \(DashboardWording.shortDuration(sj)) compared with weekdays.")
        }
        if let shift = lastShift {
            let mag = abs(shift)
            if mag < 20 {
                sentences.append("Last night's midpoint was within 20 m of your recent rhythm.")
            } else if shift > 0 {
                sentences.append("Last night's midpoint ran about \(DashboardWording.shortDuration(mag)) later than your recent rhythm.")
            } else {
                sentences.append("Last night's midpoint ran about \(DashboardWording.shortDuration(mag)) earlier than your recent rhythm.")
            }
        }
        return sentences.isEmpty
            ? "Needs at least 5 recent nights to estimate your mid-sleep rhythm."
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
            parts.append("In past stretches, your balance returned under 1 h in about \(nights) \(nights == 1 ? "night" : "nights") at or above target.")
        }
        switch driver {
        case "duration":
            parts.append("Across your last 90 days, total time in bed lined up more closely with overnight HRV and resting heart rate than bedtime consistency.")
        case "timing":
            parts.append("Across your last 90 days, steady sleep timing lined up more closely with overnight HRV and resting heart rate than total length alone.")
        case "both":
            parts.append("Across your last 90 days, both time in bed and steady sleep timing lined up with overnight HRV and resting heart rate.")
        default:
            break
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Person-specific wellness observation when morning check-ins stay positive while multi-night shortfall and
    /// overnight readings shifted. Describes only this user's recorded data, with no general claims or diagnoses (W1).
    public static func adaptationBlindnessLine(positiveCheckIns: Int, recentCheckIns: Int,
                                               hrvDeltaPct: Double?, rhrDeltaBpm: Double?,
                                               nadirDelayMinutes: Int?) -> String {
        var signals: [String] = []
        if let h = hrvDeltaPct, h <= -8.0 {
            signals.append("overnight HRV averaged \(Int(abs(h).rounded()))% below your usual")
        }
        if let r = rhrDeltaBpm, r >= 2.0 {
            signals.append("resting heart rate averaged \(String(format: "%.1f", r)) bpm above your usual")
        }
        if let d = nadirDelayMinutes, d >= 60 {
            signals.append("your heart rate low point arrived about \(DashboardWording.shortDuration(d)) later than your usual")
        }
        let bodyPart = signals.isEmpty ? "your overnight readings shifted from your usual" : signals.joined(separator: " and ")
        return "You rated \(positiveCheckIns) of your last \(recentCheckIns) mornings Good or Great, while your ring recorded a multi-night shortfall and \(bodyPart). "
            + "Your check-ins and overnight readings moved in different directions over these days."
    }

    /// Honest disclaimer footer (always shown at the bottom of the details sheet).
    public static let honestyFooter =
        "Uses sleep start and end times, 15-minute movement, overnight heart rate, HRV, and your morning check-ins. "
        + "Firmware sleep stages are not used for Sleep balance. " + Wording.notMedical

    /// All fixed wording strings for W1 wellness-wording tests.
    public static let allStaticTexts: [String] = [
        sheetTitle, buttonTitle, wordsOnlyTitle, needPickerTitle, automaticLabel,
        syncBusyLine, updateFailedLine, honestyFooter
    ]
}
