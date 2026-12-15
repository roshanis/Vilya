// SleepDebtModel: 14-night recency-weighted sleep debt with half-credit recovery, anti-drift personal
// sleep need, past-week comparisons, personal recovery sensitivity, circadian phase (L5/M10 actigraphy
// and overnight HR nadir), Wake Maintenance Zone sleep gate, and subjective-objective divergence check.
//
// Design rules (docs/SCORES.md "Two-week sleep debt and chronobiology"):
// - Never part of Sleep, Readiness or Activity scores; existing scores and goldens stay unchanged.
// - Counts time in bed from start to end of the ring's sleep record, never unproven firmware stages.
// - Last 7 nights count in full (1.0x); nights 8 to 14 count half (0.5x).
// - Extra sleep over need pays back prior debt at half value (0.5x, capped at 90 min surplus/night).
// - Debt is never below 0, missing nights are skipped (never 0 sleep), and a longer night never raises debt.
// - All calculations run locally from the person's own history; no network, no population averages.
import Foundation
import RingTime

/// One night's entry in the 14-night sleep debt ledger.
public struct SleepDebtNightEntry: Equatable, Sendable, Identifiable {
    public var id: String { day.iso }
    public var day: RingDay
    /// Time in bed in minutes, or nil when no usable sleep record exists for this night.
    public var inBedMinutes: Int?
    /// `inBedMinutes - needMinutes` (negative = short, positive = surplus), or nil when unrecorded.
    public var deltaMinutes: Int?
    /// True for the last 7 nights (weight 1.0); false for nights 8 to 14 (weight 0.5).
    public var isRecentWeek: Bool
    /// Running total effective debt in minutes after this night.
    public var debtAfterMinutes: Int

    public init(day: RingDay, inBedMinutes: Int?, deltaMinutes: Int?, isRecentWeek: Bool, debtAfterMinutes: Int) {
        self.day = day
        self.inBedMinutes = inBedMinutes
        self.deltaMinutes = deltaMinutes
        self.isRecentWeek = isRecentWeek
        self.debtAfterMinutes = debtAfterMinutes
    }
}

/// How the personal sleep need estimate was determined from the person's own history.
public struct PersonalSleepNeed: Equatable, Sendable {
    public enum Source: String, Equatable, Sendable {
        case defaultEstimate
        case personalHistory
        case driftProtected
        case manualOverride
    }

    /// The sleep need actually used to calculate debt, in minutes.
    public var needMinutes: Int
    /// The automatic history-derived estimate in minutes (shown even when a manual override is active).
    public var automaticNeedMinutes: Int
    /// Optional user-selected sleep need in minutes (nil = Automatic).
    public var customNeedMinutes: Int?
    public var source: Source
    /// Number of usable prior nights in the 12-week lookback window.
    public var priorNightsCount: Int
    /// Median night length across the 12-week lookback, or nil when too few nights.
    public var habitualMedianMinutes: Int?
    /// Median night length on prior nights with strong overnight HRV/RHR recovery, or nil.
    public var wellRestedMedianMinutes: Int?
    /// Median night length on weekends (Sat/Sun wake day) minus weekdays (Mon-Fri), or nil.
    public var freeDayGapMinutes: Int?
    /// Automatic sleep need computed 7 days earlier (days 21..<105), or nil when unavailable.
    public var previousWeekNeedMinutes: Int?
    /// Signed change in automatic sleep need over the past week (`automaticNeedMinutes - previousWeekNeedMinutes`),
    /// or 0 when no earlier estimate exists. Separates baseline shifts from overnight recovery.
    public var needShiftMinutes: Int
    /// True when recent nights dropped sharply enough that the automatic need was anchored to longer
    /// well-rested history so prolonged restriction cannot erase debt.
    public var baselineDriftProtected: Bool

    public init(needMinutes: Int, automaticNeedMinutes: Int, customNeedMinutes: Int?, source: Source,
                priorNightsCount: Int, habitualMedianMinutes: Int?, wellRestedMedianMinutes: Int?,
                freeDayGapMinutes: Int?, previousWeekNeedMinutes: Int? = nil, needShiftMinutes: Int = 0,
                baselineDriftProtected: Bool) {
        self.needMinutes = needMinutes
        self.automaticNeedMinutes = automaticNeedMinutes
        self.customNeedMinutes = customNeedMinutes
        self.source = source
        self.priorNightsCount = priorNightsCount
        self.habitualMedianMinutes = habitualMedianMinutes
        self.wellRestedMedianMinutes = wellRestedMedianMinutes
        self.freeDayGapMinutes = freeDayGapMinutes
        self.previousWeekNeedMinutes = previousWeekNeedMinutes
        self.needShiftMinutes = needShiftMinutes
        self.baselineDriftProtected = baselineDriftProtected
    }
}

/// How today's debt compares with the same person's own prior weeks (up to 12 weeks).
public struct PersonalWeekComparison: Equatable, Sendable {
    public var weeksCompared: Int
    public var weeksWithLowerDebt: Int
    public var weeksWithHigherDebt: Int
    public var medianPastDebtMinutes: Int

    public init(weeksCompared: Int, weeksWithLowerDebt: Int, weeksWithHigherDebt: Int, medianPastDebtMinutes: Int) {
        self.weeksCompared = weeksCompared
        self.weeksWithLowerDebt = weeksWithLowerDebt
        self.weeksWithHigherDebt = weeksWithHigherDebt
        self.medianPastDebtMinutes = medianPastDebtMinutes
    }
}

/// How this person's own recorded overnight signals responded on higher-debt days vs rested days.
public struct PersonalRecoveryProfile: Equatable, Sendable {
    public enum Driver: String, Equatable, Sendable {
        case duration
        case timing
        case both
        case insufficientData
    }

    public var highDebtDays: Int
    public var restedDays: Int
    /// Mean overnight HRV percentage change on higher-debt days (>= 3h) vs rested days (< 1.5h), or nil.
    public var hrvDeltaPct: Double?
    /// Mean overnight resting HR shift (bpm) on higher-debt days (>= 3h) vs rested days (< 1.5h), or nil.
    public var rhrDeltaBpm: Double?
    /// Median nights observed to return from >= 2.5h debt to < 1h debt across past episodes, or nil.
    public var typicalRecoveryNights: Int?
    /// Number of completed recovery episodes observed in history.
    public var observedEpisodes: Int
    /// Whether sleep duration or bedtime alignment correlated more strongly with overnight recovery.
    public var primaryDriver: Driver

    public init(highDebtDays: Int, restedDays: Int, hrvDeltaPct: Double?, rhrDeltaBpm: Double?,
                typicalRecoveryNights: Int?, observedEpisodes: Int, primaryDriver: Driver) {
        self.highDebtDays = highDebtDays
        self.restedDays = restedDays
        self.hrvDeltaPct = hrvDeltaPct
        self.rhrDeltaBpm = rhrDeltaBpm
        self.typicalRecoveryNights = typicalRecoveryNights
        self.observedEpisodes = observedEpisodes
        self.primaryDriver = primaryDriver
    }
}

/// Biological phase estimate from 15-minute step actigraphy (L5/M10) and overnight HR nadir timing.
public struct CircadianPhase: Equatable, Sendable {
    /// Circular midpoint (minute of day, 0..<1440) of the least-active 5-hour block over 14 days.
    public var l5MidpointMinute: Int?
    /// Circular midpoint (minute of day, 0..<1440) of the most-active 10-hour block over 14 days.
    public var m10MidpointMinute: Int?
    /// Nonparametric relative amplitude `(M10 - L5) / (M10 + L5)` in 0...1, or nil.
    public var relativeAmplitude: Double?
    /// Circular median minute of day when overnight heart rate reached its low point over 14 nights.
    public var hrNadirMidpointMinute: Int?
    /// Combined biological mid-sleep anchor minute of day (L5 + HR nadir when available, else sleep midpoint).
    public var biologicalMidpointMinute: Int?
    /// Roenneberg social jetlag `|weekend midpoint - weekday midpoint|` in minutes, or nil.
    public var socialJetlagMinutes: Int?
    /// Signed circular shift of last night's sleep midpoint relative to biological midpoint (+ = later).
    public var lastNightShiftMinutes: Int?

    public init(l5MidpointMinute: Int?, m10MidpointMinute: Int?, relativeAmplitude: Double?,
                hrNadirMidpointMinute: Int?, biologicalMidpointMinute: Int?, socialJetlagMinutes: Int?,
                lastNightShiftMinutes: Int?) {
        self.l5MidpointMinute = l5MidpointMinute
        self.m10MidpointMinute = m10MidpointMinute
        self.relativeAmplitude = relativeAmplitude
        self.hrNadirMidpointMinute = hrNadirMidpointMinute
        self.biologicalMidpointMinute = biologicalMidpointMinute
        self.socialJetlagMinutes = socialJetlagMinutes
        self.lastNightShiftMinutes = lastNightShiftMinutes
    }
}

/// Calm recovery sleep-gate window respecting the circadian Wake Maintenance Zone.
public struct SleepGatePlan: Equatable, Sendable {
    /// Habitual sleep onset minute of day (0..<1440).
    public var habitualOnsetMinute: Int
    /// Wake Maintenance Zone start minute of day (`onset - 150 m`), where trying to sleep early backfires.
    public var forbiddenZoneStartMinute: Int
    /// Wake Maintenance Zone end minute of day (`onset - 15 m`).
    public var forbiddenZoneEndMinute: Int
    /// Recommended sleep gate start minute of day (capped at <= 30 min earlier than habitual onset).
    public var gateStartMinute: Int
    /// Recommended sleep gate end minute of day.
    public var gateEndMinute: Int
    /// How many minutes earlier than habitual onset tonight's gate starts (0...30).
    public var advanceMinutes: Int
    /// Safe early-afternoon nap window start/end (only when debt >= 90 min), at least 7h before sleep gate.
    public var napWindowStartMinute: Int?
    public var napWindowEndMinute: Int?

    public init(habitualOnsetMinute: Int, forbiddenZoneStartMinute: Int, forbiddenZoneEndMinute: Int,
                gateStartMinute: Int, gateEndMinute: Int, advanceMinutes: Int,
                napWindowStartMinute: Int?, napWindowEndMinute: Int?) {
        self.habitualOnsetMinute = habitualOnsetMinute
        self.forbiddenZoneStartMinute = forbiddenZoneStartMinute
        self.forbiddenZoneEndMinute = forbiddenZoneEndMinute
        self.gateStartMinute = gateStartMinute
        self.gateEndMinute = gateEndMinute
        self.advanceMinutes = advanceMinutes
        self.napWindowStartMinute = napWindowStartMinute
        self.napWindowEndMinute = napWindowEndMinute
    }
}

/// Detects when subjective morning check-ins stay positive while multi-night sleep debt and objective
/// overnight physiology have drifted (Van Dongen adaptation blindness).
public struct AdaptationBlindness: Equatable, Sendable {
    public var detected: Bool
    /// How many of the last 5 mornings were rated Good or Great.
    public var positiveCheckIns: Int
    /// Total check-ins recorded in the last 5 mornings.
    public var recentCheckIns: Int
    /// Recent 3-night HRV percentage change vs 28-day usual, or nil.
    public var hrvDeltaPct: Double?
    /// Recent 3-night resting HR change (bpm) vs 28-day usual, or nil.
    public var rhrDeltaBpm: Double?
    /// Delay of recent overnight HR nadir relative to usual (minutes, positive = later in night), or nil.
    public var nadirDelayMinutes: Int?

    public init(detected: Bool, positiveCheckIns: Int, recentCheckIns: Int, hrvDeltaPct: Double?,
                rhrDeltaBpm: Double?, nadirDelayMinutes: Int?) {
        self.detected = detected
        self.positiveCheckIns = positiveCheckIns
        self.recentCheckIns = recentCheckIns
        self.hrvDeltaPct = hrvDeltaPct
        self.rhrDeltaBpm = rhrDeltaBpm
        self.nadirDelayMinutes = nadirDelayMinutes
    }
}

/// Complete on-device sleep debt and chronobiology profile for one day.
public struct SleepDebtProfile: Equatable, Sendable {
    public enum Coverage: String, Equatable, Sendable {
        case insufficient
        case partial
        case good
    }

    public enum DebtBand: String, Equatable, Sendable {
        case none, low, moderate, high
    }

    public var day: RingDay
    /// Recorded usable nights in the 14-night window (0...14).
    public var recordedNights: Int
    /// Missing nights in the last 7 nights (0...7).
    public var missingRecentNights: Int
    public var coverage: Coverage
    /// Total effective 14-night debt in minutes (`acuteMinutes + chronicMinutes`), or nil when < 5 nights.
    public var totalDebtMinutes: Int?
    /// Portion accumulated during the last 7 nights (weight 1.0), or nil when < 5 nights.
    public var acuteMinutes: Int?
    /// Portion carried over from nights 8 to 14 (weight 0.5), or nil when < 5 nights.
    public var chronicMinutes: Int?
    public var band: DebtBand?
    /// Simulated nights at `need + 30 min` to bring debt below 60 min (0...14), or nil when < 5 nights.
    public var recoveryNightsEstimate: Int?
    /// 14 daily entries (oldest first, ending on `day`) for the two-week visual ledger.
    public var ledger: [SleepDebtNightEntry]
    public var need: PersonalSleepNeed
    public var weekComparison: PersonalWeekComparison?
    public var recoveryProfile: PersonalRecoveryProfile
    public var circadian: CircadianPhase
    public var sleepGate: SleepGatePlan?
    /// Recent 3-night objective shift inputs kept on the profile so the app can pair them with local
    /// Morning Check-ins (`SleepDebtModel.checkAdaptationBlindness`).
    public var recentHRVDeltaPct: Double?
    public var recentRHRDeltaBpm: Double?
    public var recentNadirDelayMinutes: Int?

    public init(day: RingDay, recordedNights: Int, missingRecentNights: Int, coverage: Coverage,
                totalDebtMinutes: Int?, acuteMinutes: Int?, chronicMinutes: Int?, band: DebtBand?,
                recoveryNightsEstimate: Int?, ledger: [SleepDebtNightEntry], need: PersonalSleepNeed,
                weekComparison: PersonalWeekComparison?, recoveryProfile: PersonalRecoveryProfile,
                circadian: CircadianPhase, sleepGate: SleepGatePlan?, recentHRVDeltaPct: Double?,
                recentRHRDeltaBpm: Double?, recentNadirDelayMinutes: Int?) {
        self.day = day
        self.recordedNights = recordedNights
        self.missingRecentNights = missingRecentNights
        self.coverage = coverage
        self.totalDebtMinutes = totalDebtMinutes
        self.acuteMinutes = acuteMinutes
        self.chronicMinutes = chronicMinutes
        self.band = band
        self.recoveryNightsEstimate = recoveryNightsEstimate
        self.ledger = ledger
        self.need = need
        self.weekComparison = weekComparison
        self.recoveryProfile = recoveryProfile
        self.circadian = circadian
        self.sleepGate = sleepGate
        self.recentHRVDeltaPct = recentHRVDeltaPct
        self.recentRHRDeltaBpm = recentRHRDeltaBpm
        self.recentNadirDelayMinutes = recentNadirDelayMinutes
    }
}

/// Optional per-day physiology inputs for the chronobiology profile.
public struct SleepDebtDayInput: Equatable, Sendable {
    public var sleep: SleepRecord?
    public var restingHR: Double?
    public var hrvNight: Double?
    /// Minute of day (0..<1440) when overnight heart rate reached its lowest reading inside sleep, or nil.
    public var hrNadirMinute: Int?
    /// 24-element array of hourly step sums (indices 0...23), or nil when no step records exist for the day.
    public var hourlySteps: [Int]?

    public init(sleep: SleepRecord? = nil, restingHR: Double? = nil, hrvNight: Double? = nil,
                hrNadirMinute: Int? = nil, hourlySteps: [Int]? = nil) {
        self.sleep = sleep
        self.restingHR = restingHR
        self.hrvNight = hrvNight
        self.hrNadirMinute = hrNadirMinute
        self.hourlySteps = hourlySteps
    }
}

public enum SleepDebtModel {
    /// Two-week window: last 7 nights at 1.0x, nights 8 to 14 at 0.5x.
    public static let windowDays = 14
    public static let recentDays = 7
    /// Minimum usable nights in the 14-night window before showing a debt total.
    public static let minNights = 5
    /// Minimum usable nights in the most recent 7 nights before showing a debt total or "Caught up".
    public static let minRecentNights = 2
    /// Long 12-week lookback for personal sleep need (resists short-term baseline drift).
    public static let needLookbackDays = 84
    public static let minNeedNights = 7
    public static let defaultNeedMinutes = 480
    public static let autoNeedFloor = 420       // 7 h
    public static let autoNeedCeiling = 540     // 9 h
    public static let customNeedFloor = 360     // 6 h
    public static let customNeedCeiling = 600   // 10 h
    /// Half credit for surplus sleep, capped at 90 min of surplus per night (max 45 min payback/night).
    public static let paybackRate = 0.5
    public static let maxSurplusCreditBase = 90
    public static let priorWeekWeight = 0.5
    /// Maximum safe nightly advance (minutes) so recovery never dumps into the Wake Maintenance Zone.
    public static let maxSafeAdvanceMinutes = 30
    /// Usable sleep record bounds (3 h to 16 h, matching `SleepBalance`).
    public static let shortestNight = 180
    public static let longestNight = 16 * 60

    /// Computes the full 14-night sleep debt and chronobiology profile for `day`.
    /// `inputFor` supplies sleep and physiology for any day up to ~98 days prior to `day`.
    /// `customNeedMinutes` is an optional user override (clamped to 6 h...10 h; nil = automatic).
    public static func compute(day: RingDay,
                               customNeedMinutes: Int? = nil,
                               inputFor: (RingDay) -> SleepDebtDayInput) -> SleepDebtProfile {
        // Cache day inputs across the full 98-day span (14-day window + 84-day lookback).
        let maxLookback = windowDays + needLookbackDays
        var cache: [Int: SleepDebtDayInput] = [:]
        func input(_ back: Int) -> SleepDebtDayInput {
            if let existing = cache[back] { return existing }
            guard let d = day.adding(days: -back) else { return SleepDebtDayInput() }
            let fetched = inputFor(d)
            cache[back] = fetched
            return fetched
        }
        func usableSleep(_ back: Int) -> SleepRecord? {
            guard let s = input(back).sleep,
                  s.lengthMinutes >= shortestNight, s.lengthMinutes <= longestNight else { return nil }
            return s
        }

        // 1. Personal sleep need with 12-week lookback + well-rested anchor + anti-drift protection.
        let need = computePersonalNeed(customNeedMinutes: customNeedMinutes,
                                       maxLookback: maxLookback,
                                       input: input,
                                       usableSleep: usableSleep)

        // 2. 14-night weighted debt with half-credit payback (monotonically non-increasing in night length).
        let sim = simulateWindow(endingBack: 0, day: day, needMinutes: need.needMinutes, usableSleep: usableSleep)
        let missingRecent = (0..<recentDays).filter { usableSleep($0) == nil }.count
        let recentRecorded = recentDays - missingRecent
        let hasEnoughData = sim.recordedNights >= minNights && recentRecorded >= minRecentNights
        let coverage: SleepDebtProfile.Coverage
        if !hasEnoughData {
            coverage = .insufficient
        } else if sim.recordedNights >= 11 && missingRecent <= 1 {
            coverage = .good
        } else {
            coverage = .partial
        }

        let totalDebt: Int? = hasEnoughData ? sim.totalDebt : nil
        let acute: Int? = hasEnoughData ? sim.acute : nil
        let chronic: Int? = hasEnoughData ? sim.chronic : nil
        let band: SleepDebtProfile.DebtBand? = totalDebt.map(Self.band(for:))
        let recoveryNights: Int? = hasEnoughData
            ? simulateRecoveryNights(ledger: sim.ledger, needMinutes: need.needMinutes)
            : nil

        // 3. Past-week personal comparison (up to 12 prior weeks).
        let weekComparison: PersonalWeekComparison? = totalDebt.flatMap { current in
            computeWeekComparison(currentDebt: current, day: day, needMinutes: need.needMinutes,
                                  usableSleep: usableSleep)
        }

        // 4. Personal recovery characteristics over up to 90 days.
        let recoveryProfile = computeRecoveryProfile(day: day, needMinutes: need.needMinutes,
                                                     input: input, usableSleep: usableSleep)

        // 5. Circadian phase (L5/M10 actigraphy, HR nadir, biological anchor, social jetlag).
        let circadian = computeCircadian(day: day, input: input, usableSleep: usableSleep)

        // 6. Tonight's Sleep Gate & Wake Maintenance Zone.
        let sleepGate = computeSleepGate(needMinutes: need.needMinutes, totalDebtMinutes: totalDebt ?? 0,
                                         circadian: circadian, usableSleep: usableSleep)

        // 7. Recent 3-night objective physiology shifts (for Adaptation Blindness check).
        let shifts = computeRecentPhysiologyShifts(input: input)

        return SleepDebtProfile(
            day: day,
            recordedNights: sim.recordedNights,
            missingRecentNights: missingRecent,
            coverage: coverage,
            totalDebtMinutes: totalDebt,
            acuteMinutes: acute,
            chronicMinutes: chronic,
            band: band,
            recoveryNightsEstimate: recoveryNights,
            ledger: sim.ledger,
            need: need,
            weekComparison: weekComparison,
            recoveryProfile: recoveryProfile,
            circadian: circadian,
            sleepGate: sleepGate,
            recentHRVDeltaPct: shifts.hrvDeltaPct,
            recentRHRDeltaBpm: shifts.rhrDeltaBpm,
            recentNadirDelayMinutes: shifts.nadirDelayMinutes
        )
    }

    public static func band(for debtMinutes: Int) -> SleepDebtProfile.DebtBand {
        if debtMinutes <= 0 { return .none }
        if debtMinutes < 120 { return .low }
        if debtMinutes <= 300 { return .moderate }
        return .high
    }

    /// Checks for subjective-objective divergence ("adaptation blindness") by pairing a computed
    /// `SleepDebtProfile` with the person's recent Morning Check-in scores (1 = poor, 2 = okay,
    /// 3 = good, 4 = great) over the 5 days ending on `profile.day`.
    public static func checkAdaptationBlindness(profile: SleepDebtProfile,
                                                recentFeelingScores: [Int]) -> AdaptationBlindness {
        let valid = recentFeelingScores.filter { (1...4).contains($0) }
        let positive = valid.filter { $0 >= 3 }.count
        let anyLow = valid.contains(1)

        let total = profile.totalDebtMinutes ?? 0
        let chronic = profile.chronicMinutes ?? 0
        // Require genuinely multi-night restriction: at least 3 distinct nights short by >= 30 m,
        // with either >= 2 of those in the last 7 nights or carried chronic shortfall >= 45 m.
        let shortNights = profile.ledger.filter { ($0.deltaMinutes ?? 0) <= -30 }.count
        let recentShortNights = profile.ledger.filter { $0.isRecentWeek && ($0.deltaMinutes ?? 0) <= -30 }.count
        let multiNightDebt = total >= 150 && shortNights >= 3 && (recentShortNights >= 2 || chronic >= 45)

        let hrvStrained = (profile.recentHRVDeltaPct ?? 0) <= -8.0
        let rhrStrained = (profile.recentRHRDeltaBpm ?? 0) >= 2.0
        let nadirDelayed = (profile.recentNadirDelayMinutes ?? 0) >= 45
        let physiologyStrained = hrvStrained || rhrStrained || nadirDelayed

        let detected = multiNightDebt && valid.count >= 3 && positive >= 3 && !anyLow && physiologyStrained
        return AdaptationBlindness(
            detected: detected,
            positiveCheckIns: positive,
            recentCheckIns: valid.count,
            hrvDeltaPct: profile.recentHRVDeltaPct,
            rhrDeltaBpm: profile.recentRHRDeltaBpm,
            nadirDelayMinutes: profile.recentNadirDelayMinutes
        )
    }

    // MARK: - 1. Anti-drift personal sleep need

    private struct AutoNeedEstimate {
        var clampedNeed: Int
        var priorNightsCount: Int
        var habitualCenterMinutes: Int?
        var wellRestedMedianMinutes: Int?
        var freeDayGapMinutes: Int?
        var driftProtected: Bool
    }

    /// Evaluates the automatic personal sleep need strictly from nights BEFORE the 14-night window
    /// ending `offsetDays` back (`(offsetDays + 14)..<(offsetDays + 98)`). Because it never reads any night
    /// inside the evaluated 14-night window, lengthening any night in that window can never raise the target
    /// or increase shortfall in Automatic mode.
    private static func evaluateAutomaticNeed(offsetDays: Int,
                                              input: (Int) -> SleepDebtDayInput,
                                              usableSleep: (Int) -> SleepRecord?) -> AutoNeedEstimate {
        let start = offsetDays + windowDays
        let end = start + needLookbackDays
        let priorIndices = Array(start..<end)
        let priorLengths = priorIndices.compactMap { usableSleep($0)?.lengthMinutes }

        // Interquartile mean (trimmed mean of middle 50%) stays robust to extreme outlier nights while
        // moving smoothly by ~1-2 min/day across long schedule transitions instead of dropping 60 m overnight.
        let habitualCenter: Int? = priorLengths.count >= minNeedNights ? interquartileMeanInt(priorLengths) : nil

        // Free-day (Sat/Sun wake day) vs workday (Mon-Fri wake day) rebound strictly from prior nights
        // (`start..<end`), never from nights inside the 14-night evaluated window.
        var weekendLengths: [Int] = []
        var weekdayLengths: [Int] = []
        for back in priorIndices {
            guard let s = usableSleep(back) else { continue }
            let wd = s.end.ringDay.weekday   // 0 = Mon ... 4 = Fri, 5 = Sat, 6 = Sun
            if wd == 5 || wd == 6 {
                weekendLengths.append(s.lengthMinutes)
            } else {
                weekdayLengths.append(s.lengthMinutes)
            }
        }
        let freeDayGap: Int?
        if weekendLengths.count >= 4 && weekdayLengths.count >= 6 {
            freeDayGap = medianInt(weekendLengths) - medianInt(weekdayLengths)
        } else {
            freeDayGap = nil
        }

        // Well-rested anchor: median sleep length on prior nights where HRV >= long median or RHR <= long median.
        let priorHRVs = priorIndices.compactMap { Scores.bodyValue(input($0).hrvNight) }
        let priorRHRs = priorIndices.compactMap { Scores.bodyValue(input($0).restingHR) }
        let medHRV = priorHRVs.count >= minNeedNights ? medianDouble(priorHRVs) : nil
        let medRHR = priorRHRs.count >= minNeedNights ? medianDouble(priorRHRs) : nil
        var wellRestedLengths: [Int] = []
        if medHRV != nil || medRHR != nil {
            for back in priorIndices {
                guard let s = usableSleep(back) else { continue }
                let d = input(back)
                let goodHRV = medHRV.flatMap { m in Scores.bodyValue(d.hrvNight).map { $0 >= m } }
                let goodRHR = medRHR.flatMap { m in Scores.bodyValue(d.restingHR).map { $0 <= m } }
                if goodHRV == true || goodRHR == true {
                    wellRestedLengths.append(s.lengthMinutes)
                }
            }
        }
        let wellRestedMedian: Int? = wellRestedLengths.count >= minNeedNights ? medianInt(wellRestedLengths) : nil

        // Compare the 12-week anchor against the old 4-week rolling window (`offsetDays + 7 ..< + 35`) and
        // recent 14 nights purely to flag drift protection in copy; never alters `rawAuto`.
        let shortWindowLengths = ((offsetDays + recentDays)..<(offsetDays + recentDays + 28))
            .compactMap { usableSleep($0)?.lengthMinutes }
        let recent14Lengths = (offsetDays..<(offsetDays + windowDays))
            .compactMap { usableSleep($0)?.lengthMinutes }
        let shortMedian = shortWindowLengths.count >= minNeedNights ? medianInt(shortWindowLengths) : nil
        let recentMedian = recent14Lengths.count >= minNights ? medianInt(recent14Lengths) : nil

        let rawAuto: Int
        var driftProtected = false
        if let longCenter = habitualCenter {
            var anchor = longCenter
            if let wr = wellRestedMedian, wr > anchor {
                anchor = (anchor + wr + 1) / 2
            }
            if let gap = freeDayGap, gap >= 30 {
                let workdayMed = medianInt(weekdayLengths)
                let reboundTarget = workdayMed + gap / 2
                if reboundTarget > anchor {
                    anchor = min(medianInt(weekendLengths), reboundTarget)
                }
            }
            if let sm = shortMedian, anchor - sm >= 20 {
                driftProtected = true
            } else if let rm = recentMedian, anchor - rm >= 30, (wellRestedMedian ?? longCenter) >= anchor {
                driftProtected = true
            }
            rawAuto = anchor
        } else {
            rawAuto = defaultNeedMinutes
        }

        return AutoNeedEstimate(
            clampedNeed: min(autoNeedCeiling, max(autoNeedFloor, rawAuto)),
            priorNightsCount: priorLengths.count,
            habitualCenterMinutes: habitualCenter,
            wellRestedMedianMinutes: wellRestedMedian,
            freeDayGapMinutes: freeDayGap,
            driftProtected: driftProtected
        )
    }

    private static func computePersonalNeed(customNeedMinutes: Int?,
                                            maxLookback: Int,
                                            input: (Int) -> SleepDebtDayInput,
                                            usableSleep: (Int) -> SleepRecord?) -> PersonalSleepNeed {
        let current = evaluateAutomaticNeed(offsetDays: 0, input: input, usableSleep: usableSleep)
        let priorWeek = evaluateAutomaticNeed(offsetDays: recentDays, input: input, usableSleep: usableSleep)
        let prevNeed: Int? = priorWeek.habitualCenterMinutes != nil ? priorWeek.clampedNeed : nil
        let shift: Int = (current.habitualCenterMinutes != nil && prevNeed != nil)
            ? (current.clampedNeed - (prevNeed ?? current.clampedNeed))
            : 0

        let clampedCustom = customNeedMinutes.map { min(customNeedCeiling, max(customNeedFloor, $0)) }
        let effectiveNeed = clampedCustom ?? current.clampedNeed
        let source: PersonalSleepNeed.Source
        if clampedCustom != nil {
            source = .manualOverride
        } else if current.habitualCenterMinutes == nil {
            source = .defaultEstimate
        } else if current.driftProtected {
            source = .driftProtected
        } else {
            source = .personalHistory
        }

        return PersonalSleepNeed(
            needMinutes: effectiveNeed,
            automaticNeedMinutes: current.clampedNeed,
            customNeedMinutes: clampedCustom,
            source: source,
            priorNightsCount: current.priorNightsCount,
            habitualMedianMinutes: current.habitualCenterMinutes,
            wellRestedMedianMinutes: current.wellRestedMedianMinutes,
            freeDayGapMinutes: current.freeDayGapMinutes,
            previousWeekNeedMinutes: prevNeed,
            needShiftMinutes: shift,
            baselineDriftProtected: current.driftProtected
        )
    }

    // MARK: - 2. 14-night weighted recurrence with half-credit payback

    private struct WindowSimulation {
        var recordedNights: Int
        var totalDebt: Int
        var acute: Int
        var chronic: Int
        var ledger: [SleepDebtNightEntry]
    }

    private static func simulateWindow(endingBack: Int, day: RingDay, needMinutes: Int,
                                       usableSleep: (Int) -> SleepRecord?) -> WindowSimulation {
        var chronic: Double = 0
        var acute: Double = 0
        var recorded = 0
        var ledger: [SleepDebtNightEntry] = []
        ledger.reserveCapacity(windowDays)

        // Iterate oldest -> newest (t = 0 is 13 days before the target day; t = 13 is the target day).
        for step in 0..<windowDays {
            let offsetFromEnd = windowDays - 1 - step
            let back = endingBack + offsetFromEnd
            let entryDay = day.adding(days: -back) ?? day
            let isRecent = offsetFromEnd < recentDays
            let weight = isRecent ? 1.0 : priorWeekWeight

            if let sleep = usableSleep(back) {
                recorded += 1
                let inBed = sleep.lengthMinutes
                let delta = inBed - needMinutes
                if delta < 0 {
                    let add = Double(-delta) * weight
                    if isRecent {
                        acute += add
                    } else {
                        chronic += add
                    }
                } else if delta > 0 {
                    let cappedSurplus = Double(min(maxSurplusCreditBase, delta))
                    let payback = cappedSurplus * paybackRate * weight
                    if isRecent {
                        let fromAcute = min(acute, payback)
                        acute -= fromAcute
                        let remaining = payback - fromAcute
                        chronic = max(0, chronic - remaining)
                    } else {
                        chronic = max(0, chronic - payback)
                    }
                }
                let totalNow = Int((acute + chronic).rounded())
                ledger.append(SleepDebtNightEntry(day: entryDay, inBedMinutes: inBed, deltaMinutes: delta,
                                                  isRecentWeek: isRecent, debtAfterMinutes: max(0, totalNow)))
            } else {
                // Missing night is skipped, never counted as 0 sleep.
                let totalNow = Int((acute + chronic).rounded())
                ledger.append(SleepDebtNightEntry(day: entryDay, inBedMinutes: nil, deltaMinutes: nil,
                                                  isRecentWeek: isRecent, debtAfterMinutes: max(0, totalNow)))
            }
        }

        let totalInt = max(0, Int((acute + chronic).rounded()))
        let acuteInt = min(totalInt, max(0, Int(acute.rounded())))
        let chronicInt = max(0, totalInt - acuteInt)
        return WindowSimulation(recordedNights: recorded, totalDebt: totalInt, acute: acuteInt,
                                chronic: chronicInt, ledger: ledger)
    }

    /// Evaluates the 14-night weighted recurrence over an explicit array of 14 oldest-to-newest night lengths.
    private static func simulateLengths(_ lengths: [Int?], needMinutes: Int) -> Int {
        var chronic: Double = 0
        var acute: Double = 0
        let count = lengths.count
        for (step, maybeLen) in lengths.enumerated() {
            let offsetFromEnd = count - 1 - step
            let isRecent = offsetFromEnd < recentDays
            let weight = isRecent ? 1.0 : priorWeekWeight
            guard let inBed = maybeLen else { continue }
            let delta = inBed - needMinutes
            if delta < 0 {
                let add = Double(-delta) * weight
                if isRecent { acute += add } else { chronic += add }
            } else if delta > 0 {
                let cappedSurplus = Double(min(maxSurplusCreditBase, delta))
                let payback = cappedSurplus * paybackRate * weight
                if isRecent {
                    let fromAcute = min(acute, payback)
                    acute -= fromAcute
                    chronic = max(0, chronic - (payback - fromAcute))
                } else {
                    chronic = max(0, chronic - payback)
                }
            }
        }
        return max(0, Int((acute + chronic).rounded()))
    }

    /// Rolls the actual 14-night ledger forward day-by-day, adding one `need + 30 min` night per future
    /// evening so older nights naturally age from 1.0x -> 0.5x -> out of the window, until effective
    /// shortfall drops below 60 minutes (capped at 14 nights).
    static func simulateRecoveryNights(ledger: [SleepDebtNightEntry], needMinutes: Int) -> Int {
        var window = ledger.map(\.inBedMinutes)
        guard window.count == windowDays else { return 0 }
        if simulateLengths(window, needMinutes: needMinutes) < 60 { return 0 }
        let recoveryNightLength = needMinutes + maxSafeAdvanceMinutes
        for nights in 1...windowDays {
            window.removeFirst()
            window.append(recoveryNightLength)
            if simulateLengths(window, needMinutes: needMinutes) < 60 {
                return nights
            }
        }
        return windowDays
    }

    // MARK: - 3. Past-week personal comparison

    private static func computeWeekComparison(currentDebt: Int, day: RingDay, needMinutes: Int,
                                              usableSleep: (Int) -> SleepRecord?) -> PersonalWeekComparison? {
        var pastDebts: [Int] = []
        for week in 1...12 {
            let sim = simulateWindow(endingBack: week * 7, day: day, needMinutes: needMinutes,
                                     usableSleep: usableSleep)
            if sim.recordedNights >= minNights {
                pastDebts.append(sim.totalDebt)
            }
        }
        guard pastDebts.count >= 8 else { return nil }
        let lower = pastDebts.filter { $0 < currentDebt }.count
        let higher = pastDebts.filter { $0 > currentDebt }.count
        return PersonalWeekComparison(
            weeksCompared: pastDebts.count,
            weeksWithLowerDebt: lower,
            weeksWithHigherDebt: higher,
            medianPastDebtMinutes: medianInt(pastDebts)
        )
    }

    // MARK: - 4. Personal recovery patterns over 90 days

    private static func computeRecoveryProfile(day: RingDay, needMinutes: Int,
                                               input: (Int) -> SleepDebtDayInput,
                                               usableSleep: (Int) -> SleepRecord?) -> PersonalRecoveryProfile {
        let span = 90
        // Evaluate rolling debt across the last 90 days (oldest -> newest).
        var highHRV: [Double] = [], lowHRV: [Double] = []
        var highRHR: [Double] = [], lowRHR: [Double] = []
        var highDays = 0, restedDays = 0

        var inEpisode = false
        var episodeRecoveryNights = 0
        var completedEpisodes: [Int] = []

        // Collect paired (duration, timingDeviation, hrv, rhr) for driver correlation.
        var durations: [Double] = []
        var midpoints: [Double] = []
        var hrvSamples: [Double?] = []
        var rhrSamples: [Double?] = []

        for back in stride(from: span - 1, through: 0, by: -1) {
            let sim = simulateWindow(endingBack: back, day: day, needMinutes: needMinutes,
                                     usableSleep: usableSleep)
            let d = input(back)
            if let s = usableSleep(back) {
                durations.append(Double(s.lengthMinutes))
                midpoints.append(Double(sleepMidpointMinute(s)))
                hrvSamples.append(Scores.bodyValue(d.hrvNight))
                rhrSamples.append(Scores.bodyValue(d.restingHR))
            }
            guard sim.recordedNights >= minNights else { continue }
            let debt = sim.totalDebt
            if debt >= 180 {
                highDays += 1
                if let h = Scores.bodyValue(d.hrvNight) { highHRV.append(h) }
                if let r = Scores.bodyValue(d.restingHR) { highRHR.append(r) }
            } else if debt < 90 {
                restedDays += 1
                if let h = Scores.bodyValue(d.hrvNight) { lowHRV.append(h) }
                if let r = Scores.bodyValue(d.restingHR) { lowRHR.append(r) }
            }

            // Track observed recovery episodes: debt reaches >= 150 m, then count nights with
            // length >= need until debt returns below 60 m.
            if !inEpisode && debt >= 150 {
                inEpisode = true
                episodeRecoveryNights = 0
            } else if inEpisode {
                if let s = usableSleep(back), s.lengthMinutes >= needMinutes {
                    episodeRecoveryNights += 1
                }
                if debt < 60 {
                    if episodeRecoveryNights > 0 { completedEpisodes.append(episodeRecoveryNights) }
                    inEpisode = false
                    episodeRecoveryNights = 0
                }
            }
        }

        let hrvDeltaPct: Double?
        if highHRV.count >= 5 && lowHRV.count >= 5 {
            let base = mean(lowHRV)
            hrvDeltaPct = base > 0 ? ((mean(highHRV) - base) / base) * 100.0 : nil
        } else {
            hrvDeltaPct = nil
        }
        let rhrDeltaBpm: Double? = (highRHR.count >= 5 && lowRHR.count >= 5)
            ? (mean(highRHR) - mean(lowRHR)) : nil
        let typicalRecovery: Int? = completedEpisodes.count >= 2 ? medianInt(completedEpisodes) : nil

        // Primary driver: compare correlation of standardized recovery score with sleep duration vs
        // closeness to personal median sleep midpoint (timing consistency).
        let driver = inferPrimaryDriver(durations: durations, midpoints: midpoints,
                                        hrvs: hrvSamples, rhrs: rhrSamples)

        return PersonalRecoveryProfile(
            highDebtDays: highDays,
            restedDays: restedDays,
            hrvDeltaPct: hrvDeltaPct,
            rhrDeltaBpm: rhrDeltaBpm,
            typicalRecoveryNights: typicalRecovery,
            observedEpisodes: completedEpisodes.count,
            primaryDriver: driver
        )
    }

    private static func inferPrimaryDriver(durations: [Double], midpoints: [Double],
                                           hrvs: [Double?], rhrs: [Double?]) -> PersonalRecoveryProfile.Driver {
        let validHRVs = hrvs.compactMap { $0 }
        let validRHRs = rhrs.compactMap { $0 }
        let hrvMean = validHRVs.count >= 14 ? mean(validHRVs) : nil
        let hrvSD = validHRVs.count >= 14 ? popSD(validHRVs) : nil
        let rhrMean = validRHRs.count >= 14 ? mean(validRHRs) : nil
        let rhrSD = validRHRs.count >= 14 ? popSD(validRHRs) : nil
        guard (hrvSD ?? 0) > 0 || (rhrSD ?? 0) > 0, midpoints.count >= 21 else { return .insufficientData }

        let anchorMid = circularMeanMinute(midpoints.map { Int($0.rounded()) })
        var xsDur: [Double] = []
        var xsAlign: [Double] = []
        var ys: [Double] = []
        for i in 0..<durations.count {
            var parts: [Double] = []
            if let h = hrvs[i], let m = hrvMean, let sd = hrvSD, sd > 0 { parts.append((h - m) / sd) }
            if let r = rhrs[i], let m = rhrMean, let sd = rhrSD, sd > 0 { parts.append(-(r - m) / sd) }
            guard !parts.isEmpty else { continue }
            xsDur.append(durations[i])
            let shift = abs(signedCircularDelta(from: anchorMid, to: Int(midpoints[i].rounded())))
            xsAlign.append(Double(-shift))   // higher = better aligned with usual phase
            ys.append(mean(parts))
        }
        guard ys.count >= 21 else { return .insufficientData }
        let rDur = max(0, pearson(xsDur, ys) ?? 0)
        let rTim = max(0, pearson(xsAlign, ys) ?? 0)
        let threshold = 0.15
        if rDur < threshold && rTim < threshold { return .insufficientData }
        if rDur >= threshold && rTim >= threshold && abs(rDur - rTim) < 0.08 { return .both }
        return rDur >= rTim ? .duration : .timing
    }

    // MARK: - 5. Circadian phase (L5/M10 actigraphy + HR nadir + social jetlag)

    private static func computeCircadian(day: RingDay,
                                         input: (Int) -> SleepDebtDayInput,
                                         usableSleep: (Int) -> SleepRecord?) -> CircadianPhase {
        // Aggregate average hourly step profile across the last 14 days (indices 0..<14).
        var hourlySum = [Double](repeating: 0, count: 24)
        var activeDays = 0
        for back in 0..<windowDays {
            guard let steps = input(back).hourlySteps, steps.count == 24,
                  steps.reduce(0, +) > 0 else { continue }
            activeDays += 1
            for h in 0..<24 { hourlySum[h] += Double(max(0, steps[h])) }
        }

        var l5Mid: Int? = nil
        var m10Mid: Int? = nil
        var relAmp: Double? = nil
        if activeDays >= 5 {
            let avg = hourlySum.map { $0 / Double(activeDays) }
            // Circular 5-hour minimum (L5) and 10-hour maximum (M10).
            var bestL5Start = 0, bestL5Mean = Double.greatestFiniteMagnitude
            var bestM10Start = 0, bestM10Mean = -1.0
            for start in 0..<24 {
                let s5 = (0..<5).reduce(0.0) { $0 + avg[(start + $1) % 24] } / 5.0
                if s5 < bestL5Mean { bestL5Mean = s5; bestL5Start = start }
                let s10 = (0..<10).reduce(0.0) { $0 + avg[(start + $1) % 24] } / 10.0
                if s10 > bestM10Mean { bestM10Mean = s10; bestM10Start = start }
            }
            // Midpoint of 5h block starting at hour h is h + 2.5h = h*60 + 150 min.
            l5Mid = wrapMinute(bestL5Start * 60 + 150)
            m10Mid = wrapMinute(bestM10Start * 60 + 300)
            let denom = bestM10Mean + bestL5Mean
            if denom > 0 {
                relAmp = max(0, min(1, (bestM10Mean - bestL5Mean) / denom))
            }
        }

        // Overnight HR nadir circular phase over the last 14 nights.
        let nadirs = (0..<windowDays).compactMap { input($0).hrNadirMinute }.filter { (0..<1440).contains($0) }
        let hrNadirMid: Int? = nadirs.count >= 4 ? circularMeanMinute(nadirs) : nil

        // Sleep midpoints over 14 nights (fallback anchor) and 28 nights (social jetlag).
        let recentMidpoints = (0..<windowDays).compactMap { usableSleep($0).map(sleepMidpointMinute) }
        let sleepMidFallback: Int? = recentMidpoints.count >= 4 ? circularMeanMinute(recentMidpoints) : nil

        let bioAnchor: Int?
        switch (l5Mid, hrNadirMid) {
        case let (l5?, hr?):
            bioAnchor = circularMeanMinute([l5, hr])
        case let (l5?, nil):
            bioAnchor = l5
        case let (nil, hr?):
            bioAnchor = hr
        case (nil, nil):
            bioAnchor = sleepMidFallback
        }

        // Roenneberg social jetlag over the last 28 days: |circularMean(weekend) - circularMean(weekday)|.
        var wkndMids: [Int] = [], wkdyMids: [Int] = []
        for back in 0..<28 {
            guard let s = usableSleep(back) else { continue }
            let wd = s.end.ringDay.weekday
            if wd == 5 || wd == 6 { wkndMids.append(sleepMidpointMinute(s)) }
            else { wkdyMids.append(sleepMidpointMinute(s)) }
        }
        let socialJetlag: Int?
        if wkndMids.count >= 2 && wkdyMids.count >= 4 {
            let diff = signedCircularDelta(from: circularMeanMinute(wkdyMids), to: circularMeanMinute(wkndMids))
            socialJetlag = abs(diff)
        } else {
            socialJetlag = nil
        }

        // Last night's signed phase shift relative to biological anchor.
        let lastShift: Int?
        if let last = usableSleep(0), let anchor = bioAnchor {
            lastShift = signedCircularDelta(from: anchor, to: sleepMidpointMinute(last))
        } else {
            lastShift = nil
        }

        return CircadianPhase(
            l5MidpointMinute: l5Mid,
            m10MidpointMinute: m10Mid,
            relativeAmplitude: relAmp,
            hrNadirMidpointMinute: hrNadirMid,
            biologicalMidpointMinute: bioAnchor,
            socialJetlagMinutes: socialJetlag,
            lastNightShiftMinutes: lastShift
        )
    }

    // MARK: - 6. Tonight's Sleep Gate & Wake Maintenance Zone

    private static func computeSleepGate(needMinutes: Int, totalDebtMinutes: Int,
                                         circadian: CircadianPhase,
                                         usableSleep: (Int) -> SleepRecord?) -> SleepGatePlan? {
        let recentOnsets = (0..<windowDays).compactMap { usableSleep($0)?.start.minuteOfDay }
        let habitualOnset: Int
        if recentOnsets.count >= 4 {
            habitualOnset = roundTo5(circularMeanMinute(recentOnsets))
        } else if let bioMid = circadian.biologicalMidpointMinute {
            habitualOnset = roundTo5(wrapMinute(bioMid - needMinutes / 2))
        } else {
            return nil
        }

        // Wake Maintenance Zone (Lavie evening forbidden zone): 3 h to 1 h before habitual sleep onset
        // (`onset - 180m ..< onset - 60m`). Peak evening alerting ends ~1 h before habitual onset.
        let wmzStart = wrapMinute(habitualOnset - 180)
        let wmzEnd = wrapMinute(habitualOnset - 60)

        // Safe advance: capped at <= 30 min earlier per night so even the gate's earliest edge
        // (`onset - 45m`) stays strictly clear of the Wake Maintenance Zone (`.. onset - 60m`).
        let advance: Int
        if totalDebtMinutes < 60 {
            advance = 0
        } else {
            let scaled = min(maxSafeAdvanceMinutes, max(15, (totalDebtMinutes / 60) * 5))
            advance = roundTo5(scaled)
        }
        let gateCenter = wrapMinute(habitualOnset - advance)
        let gateStart = roundTo5(wrapMinute(gateCenter - 15))
        let gateEnd = roundTo5(wrapMinute(gateCenter + 15))

        // Early-afternoon nap window only when debt >= 90 min, anchored ~12h after biological midpoint
        // and kept at least 7h before tonight's sleep gate.
        var napStart: Int? = nil
        var napEnd: Int? = nil
        if totalDebtMinutes >= 90, let bioMid = circadian.biologicalMidpointMinute {
            let trough = wrapMinute(bioMid + 12 * 60)
            let latestNapEnd = wrapMinute(gateStart - 7 * 60)
            let candidateStart = max(12 * 60, min(14 * 60 + 30, trough - 60))
            let candidateEnd = min(15 * 60 + 30, candidateStart + 120)
            // Only offer if the window sits well before the gate in daytime clock hours (12:00...16:00).
            if candidateStart < candidateEnd && (latestNapEnd >= candidateEnd || latestNapEnd < 6 * 60) {
                napStart = roundTo5(candidateStart)
                napEnd = roundTo5(candidateEnd)
            }
        }

        return SleepGatePlan(
            habitualOnsetMinute: habitualOnset,
            forbiddenZoneStartMinute: wmzStart,
            forbiddenZoneEndMinute: wmzEnd,
            gateStartMinute: gateStart,
            gateEndMinute: gateEnd,
            advanceMinutes: advance,
            napWindowStartMinute: napStart,
            napWindowEndMinute: napEnd
        )
    }

    // MARK: - 7. Recent 3-night physiology shifts (for Adaptation Blindness)

    private struct PhysiologyShifts {
        var hrvDeltaPct: Double?
        var rhrDeltaBpm: Double?
        var nadirDelayMinutes: Int?
    }

    private static func computeRecentPhysiologyShifts(input: (Int) -> SleepDebtDayInput) -> PhysiologyShifts {
        let recentHRVs = (0..<3).compactMap { Scores.bodyValue(input($0).hrvNight) }
        let baseHRVs = (7..<35).compactMap { Scores.bodyValue(input($0).hrvNight) }
        let hrvDeltaPct: Double?
        if recentHRVs.count >= 2 && baseHRVs.count >= 7 {
            let base = mean(baseHRVs)
            hrvDeltaPct = base > 0 ? ((mean(recentHRVs) - base) / base) * 100.0 : nil
        } else {
            hrvDeltaPct = nil
        }

        let recentRHRs = (0..<3).compactMap { Scores.bodyValue(input($0).restingHR) }
        let baseRHRs = (7..<35).compactMap { Scores.bodyValue(input($0).restingHR) }
        let rhrDeltaBpm: Double? = (recentRHRs.count >= 2 && baseRHRs.count >= 7)
            ? (mean(recentRHRs) - mean(baseRHRs)) : nil

        let recentNadirs = (0..<3).compactMap { input($0).hrNadirMinute }.filter { (0..<1440).contains($0) }
        let baseNadirs = (7..<35).compactMap { input($0).hrNadirMinute }.filter { (0..<1440).contains($0) }
        let nadirDelay: Int?
        if recentNadirs.count >= 2 && baseNadirs.count >= 7 {
            nadirDelay = signedCircularDelta(from: circularMeanMinute(baseNadirs),
                                             to: circularMeanMinute(recentNadirs))
        } else {
            nadirDelay = nil
        }

        return PhysiologyShifts(hrvDeltaPct: hrvDeltaPct, rhrDeltaBpm: rhrDeltaBpm, nadirDelayMinutes: nadirDelay)
    }

    // MARK: - Circular & math helpers

    static func wrapMinute(_ minute: Int) -> Int {
        ((minute % 1440) + 1440) % 1440
    }

    static func roundTo5(_ minute: Int) -> Int {
        wrapMinute(((minute + 2) / 5) * 5)
    }

    static func sleepMidpointMinute(_ sleep: SleepRecord) -> Int {
        wrapMinute(sleep.start.minuteOfDay + sleep.lengthMinutes / 2)
    }

    /// Signed shortest circular difference `to - from` in `-720..<720` minutes.
    static func signedCircularDelta(from: Int, to: Int) -> Int {
        var diff = wrapMinute(to) - wrapMinute(from)
        if diff >= 720 { diff -= 1440 }
        if diff < -720 { diff += 1440 }
        return diff
    }

    /// Circular mean of minute-of-day values (`0..<1440`).
    static func circularMeanMinute(_ minutes: [Int]) -> Int {
        guard !minutes.isEmpty else { return 0 }
        var sumSin = 0.0, sumCos = 0.0
        for m in minutes {
            let theta = Double(wrapMinute(m)) / 1440.0 * (2.0 * .pi)
            sumSin += sin(theta)
            sumCos += cos(theta)
        }
        guard abs(sumSin) > 1e-9 || abs(sumCos) > 1e-9 else { return wrapMinute(minutes[0]) }
        var angle = atan2(sumSin, sumCos)
        if angle < 0 { angle += 2.0 * .pi }
        return wrapMinute(Int((angle / (2.0 * .pi) * 1440.0).rounded()))
    }

    /// True when two half-open circular clock intervals `[aStart, aEnd)` and `[bStart, bEnd)` on the
    /// 24-hour clock share at least one minute (handles intervals wrapping past midnight).
    public static func intervalsOverlap(_ aStart: Int, _ aEnd: Int, _ bStart: Int, _ bEnd: Int) -> Bool {
        func contains(_ start: Int, _ end: Int, _ minute: Int) -> Bool {
            let s = wrapMinute(start), e = wrapMinute(end), m = wrapMinute(minute)
            if s == e { return false }
            return s < e ? (m >= s && m < e) : (m >= s || m < e)
        }
        for m in 0..<1440 where contains(aStart, aEnd, m) && contains(bStart, bEnd, m) {
            return true
        }
        return false
    }

    private static func interquartileMeanInt(_ values: [Int]) -> Int {
        let s = values.sorted()
        guard s.count >= 4 else { return medianInt(s) }
        let trim = s.count / 4
        let mid = s[trim..<(s.count - trim)]
        let sum = mid.reduce(0, +)
        return Int((Double(sum) / Double(mid.count)).rounded())
    }

    private static func medianInt(_ values: [Int]) -> Int {
        let s = values.sorted()
        return s[(s.count - 1) / 2]
    }

    private static func medianDouble(_ values: [Double]) -> Double {
        let s = values.sorted()
        let mid = s.count / 2
        return s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2.0
    }

    private static func mean(_ values: [Double]) -> Double {
        values.reduce(0, +) / Double(values.count)
    }

    private static func popSD(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let m = mean(values)
        return (values.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(values.count)).squareRoot()
    }

    private static func pearson(_ xs: [Double], _ ys: [Double]) -> Double? {
        guard xs.count == ys.count, xs.count >= 5 else { return nil }
        let mx = mean(xs), my = mean(ys)
        var num = 0.0, dx2 = 0.0, dy2 = 0.0
        for i in 0..<xs.count {
            let dx = xs[i] - mx, dy = ys[i] - my
            num += dx * dy; dx2 += dx * dx; dy2 += dy * dy
        }
        let denom = (dx2 * dy2).squareRoot()
        return denom > 1e-9 ? num / denom : nil
    }
}
