// RingScoresTests: comprehensive tests for SleepDebtModel (14-night recency-weighted debt,
// half-credit asymmetric payback, Day-21 baseline-drift protection, personal recovery profiles,
// L5/M10 + HR nadir circadian phase, Wake Maintenance Zone sleep gate, and adaptation blindness).
import Foundation
import XCTest
@testable import RingScores
import RingTime

final class SleepDebtModelTests: XCTestCase {
    private let day = RingDay(iso: "2026-11-30")!

    private func night(on d: RingDay, bedHour: Int = 23, bedMin: Int = 0, minutes: Int) -> SleepRecord {
        let start = d.midnight.adding(minutes: (bedHour - 24) * 60 + bedMin)!
        let end = start.adding(minutes: minutes)!
        return SleepRecord(start: start, end: end, stages: [
            SleepStage(start: start, stage: "light", minutes: minutes)
        ])
    }

    private func activeDaySteps() -> [Int] {
        // Quiet 00:00..06:59 (0 steps), active 08:00..21:59 (500-900 steps/hr).
        (0..<24).map { h in
            if h < 7 || h >= 23 { return 0 }
            if (9...18).contains(h) { return 800 }
            return 200
        }
    }

    // MARK: - Core Sleep Debt Promises (never negative, missing != 0, monotonic in night length)

    func test_SleepDebt_neverNegativeAndMissingNightsNeverCountAsZero() {
        var rng: UInt64 = 0x5EED_CAFE_1234
        func nextInt(_ upper: Int) -> Int {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Int((rng >> 33) % UInt64(upper))
        }

        for trial in 0..<60 {
            var map: [RingDay: SleepDebtDayInput] = [:]
            for back in 0..<40 {
                let d = day.adding(days: -back)!
                if nextInt(5) == 0 { continue }   // 20% missing nights
                let mins = 240 + nextInt(420)      // 4h..11h
                map[d] = SleepDebtDayInput(sleep: night(on: d, minutes: mins))
            }
            let p = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { map[$0] ?? SleepDebtDayInput() }
            if let total = p.totalDebtMinutes {
                XCTAssertGreaterThanOrEqual(total, 0, "trial \(trial)")
                XCTAssertEqual((p.acuteMinutes ?? -1) + (p.chronicMinutes ?? -1), total, "trial \(trial)")
            } else {
                XCTAssertLessThan(p.recordedNights, SleepDebtModel.minNights)
            }
        }

        // Removing a night never treats it as 0 sleep (cannot increase debt over a short night).
        var full: [RingDay: SleepDebtDayInput] = [:]
        for back in 0..<14 {
            let d = day.adding(days: -back)!
            full[d] = SleepDebtDayInput(sleep: night(on: d, minutes: 420))   // 7h vs 8h need
        }
        let withAll = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { full[$0] ?? SleepDebtDayInput() }
        var withGap = full
        withGap[day.adding(days: -2)!] = SleepDebtDayInput(sleep: nil)
        let withoutOne = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { withGap[$0] ?? SleepDebtDayInput() }
        XCTAssertLessThan(try! XCTUnwrap(withoutOne.totalDebtMinutes), try! XCTUnwrap(withAll.totalDebtMinutes))

        // Fewer than 5 recorded nights yields nil debt and insufficient coverage.
        var sparse: [RingDay: SleepDebtDayInput] = [:]
        for back in 0..<4 {
            let d = day.adding(days: -back)!
            sparse[d] = SleepDebtDayInput(sleep: night(on: d, minutes: 360))
        }
        let lowCov = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { sparse[$0] ?? SleepDebtDayInput() }
        XCTAssertNil(lowCov.totalDebtMinutes)
        XCTAssertEqual(lowCov.coverage, .insufficient)
    }

    func test_SleepDebt_longerNightNeverRaisesDebt() {
        var rng: UInt64 = 0x1234_5678_9ABC
        func nextInt(_ upper: Int) -> Int {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Int((rng >> 33) % UInt64(upper))
        }

        for trial in 0..<60 {
            var base: [RingDay: SleepDebtDayInput] = [:]
            for back in 0..<14 {
                let d = day.adding(days: -back)!
                let mins = 300 + nextInt(300)   // 5h..10h
                base[d] = SleepDebtDayInput(sleep: night(on: d, minutes: mins))
            }
            let original = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { base[$0] ?? SleepDebtDayInput() }
            let origDebt = try! XCTUnwrap(original.totalDebtMinutes)

            let pick = nextInt(14)
            let targetDay = day.adding(days: -pick)!
            let oldLen = base[targetDay]!.sleep!.lengthMinutes
            for extra in [15, 60, 180] {
                var longer = base
                longer[targetDay] = SleepDebtDayInput(sleep: night(on: targetDay, minutes: oldLen + extra))
                let updated = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { longer[$0] ?? SleepDebtDayInput() }
                let newDebt = try! XCTUnwrap(updated.totalDebtMinutes)
                XCTAssertLessThanOrEqual(newDebt, origDebt, "trial \(trial), night -\(pick), +\(extra)m")
            }
        }
    }

    // MARK: - Codex Day-21 Baseline Drift Bug Fix

    func test_BaselineDrift_doesNotForgetDebtOnDay21OfShorterSchedule() {
        // 35 nights of 8h sleep, followed by 28 consecutive nights of 7h sleep.
        let restrictionStart = RingDay(iso: "2026-11-01")!
        func inputFor(_ d: RingDay) -> SleepDebtDayInput {
            let offset = d.days(since: restrictionStart)
            if offset < 0 && offset >= -40 {
                return SleepDebtDayInput(sleep: night(on: d, minutes: 480), restingHR: 54, hrvNight: 52)
            }
            if offset >= 0 && offset < 30 {
                return SleepDebtDayInput(sleep: night(on: d, minutes: 420), restingHR: 58, hrvNight: 42)
            }
            return SleepDebtDayInput()
        }

        let day21 = restrictionStart.adding(days: 20)!   // 21st night of 7h sleep
        let day28 = restrictionStart.adding(days: 27)!   // 28th night of 7h sleep

        // Confirm the legacy 7-day 4-week-median SleepBalance drops to 0 on day 21.
        let legacyDay21 = SleepBalance.compute(day: day21) { inputFor($0).sleep }
        XCTAssertEqual(legacyDay21.needMinutes, 420)
        XCTAssertEqual(legacyDay21.debtMinutes, 0)

        // New model retains the ~8h personal need and STILL reports substantial debt on day 21 and day 28.
        let modelDay21 = SleepDebtModel.compute(day: day21, inputFor: inputFor)
        let modelDay28 = SleepDebtModel.compute(day: day28, inputFor: inputFor)
        XCTAssertEqual(modelDay21.need.needMinutes, 480)
        XCTAssertGreaterThanOrEqual(modelDay21.totalDebtMinutes ?? 0, 500)
        XCTAssertGreaterThanOrEqual(modelDay28.need.needMinutes, 475)
        XCTAssertTrue(modelDay28.need.baselineDriftProtected)
        XCTAssertGreaterThanOrEqual(modelDay28.totalDebtMinutes ?? 0, 500)
    }

    // MARK: - Recency Weighting, Half-Credit Payback, and Manual Override

    func test_RecencyWeightingAndAsymmetricHalfCreditPayback() {
        // Week 2 (nights 8..14): 7 nights x 60m short at 0.5x = 210m chronic.
        // Week 1 (nights 1..7): first 5 nights 60m short (+300m acute), last 2 nights 120m surplus each
        // (capped at 90m surplus * 0.5 = 45m/night -> -90m payback).
        // Expected: acute = 300 - 90 = 210m, chronic = 210m, total = 420m (7h).
        var map: [RingDay: SleepDebtDayInput] = [:]
        for back in 7..<14 {
            let d = day.adding(days: -back)!
            map[d] = SleepDebtDayInput(sleep: night(on: d, minutes: 420))
        }
        for back in 2..<7 {
            let d = day.adding(days: -back)!
            map[d] = SleepDebtDayInput(sleep: night(on: d, minutes: 420))
        }
        for back in 0..<2 {
            let d = day.adding(days: -back)!
            map[d] = SleepDebtDayInput(sleep: night(on: d, minutes: 600))   // 10h catch-up (capped at 90m credit)
        }

        let p = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { map[$0] ?? SleepDebtDayInput() }
        XCTAssertEqual(p.acuteMinutes, 210)
        XCTAssertEqual(p.chronicMinutes, 210)
        XCTAssertEqual(p.totalDebtMinutes, 420)
        XCTAssertEqual(p.band, .high)
        // One weekend catch-up did NOT wipe out the week's shortfall.
        XCTAssertGreaterThan(p.recoveryNightsEstimate ?? 0, 0)
    }

    func test_ManualOverrideClampsSafelyAndPreservesAutomaticNeed() {
        let p = SleepDebtModel.compute(day: day, customNeedMinutes: 450) { d in
            SleepDebtDayInput(sleep: self.night(on: d, minutes: 480))
        }
        XCTAssertEqual(p.need.source, .manualOverride)
        XCTAssertEqual(p.need.needMinutes, 450)
        XCTAssertEqual(p.need.automaticNeedMinutes, 480)
        XCTAssertEqual(p.totalDebtMinutes, 0)

        let clampedLow = SleepDebtModel.compute(day: day, customNeedMinutes: 120) { _ in SleepDebtDayInput() }
        XCTAssertEqual(clampedLow.need.needMinutes, SleepDebtModel.customNeedFloor)
        let clampedHigh = SleepDebtModel.compute(day: day, customNeedMinutes: 900) { _ in SleepDebtDayInput() }
        XCTAssertEqual(clampedHigh.need.needMinutes, SleepDebtModel.customNeedCeiling)
    }

    // MARK: - Free-Day Rebound & Personal Past-Week Comparison

    func test_WeekendReboundAndPastWeekComparison() {
        // 12 weeks of steady 8h nights, then a short final week (6.5h/night).
        let p = SleepDebtModel.compute(day: day) { d in
            let back = self.day.days(since: d)
            let len = back < 7 ? 390 : 480
            return SleepDebtDayInput(sleep: self.night(on: d, minutes: len))
        }
        let cmp = try! XCTUnwrap(p.weekComparison)
        XCTAssertGreaterThanOrEqual(cmp.weeksCompared, 8)
        XCTAssertEqual(cmp.weeksWithLowerDebt, cmp.weeksCompared)
        XCTAssertEqual(cmp.medianPastDebtMinutes, 0)

        // Chronic weekday 6.5h vs weekend 8.5h -> 120m free-day gap lifts automatic need off the 7h floor.
        let rebound = SleepDebtModel.compute(day: day) { d in
            let isWeekend = d.weekday == 5 || d.weekday == 6
            return SleepDebtDayInput(sleep: self.night(on: d, minutes: isWeekend ? 510 : 390))
        }
        XCTAssertEqual(rebound.need.freeDayGapMinutes, 120)
        XCTAssertEqual(rebound.need.automaticNeedMinutes, 450)
    }

    // MARK: - Personal Recovery Profile (Person A vs Person B)

    func test_PersonalRecoveryProfileSeparatesSensitiveFromResilientUsers() {
        // Alternate 10-day short stretches (6h) and 10-day recovery stretches (8.5h) over 90 days.
        func makeProfile(hrvDrop: Double, rhrRise: Double) -> PersonalRecoveryProfile {
            SleepDebtModel.compute(day: day, customNeedMinutes: 480) { d in
                let back = self.day.days(since: d)
                guard back >= 0 && back < 95 else { return SleepDebtDayInput() }
                let cycle = back % 20
                let shortStretch = cycle < 8
                let mins = shortStretch ? 360 : 510
                let hrv = shortStretch ? (50.0 * (1.0 - hrvDrop)) : 50.0
                let rhr = shortStretch ? (55.0 + rhrRise) : 55.0
                return SleepDebtDayInput(sleep: self.night(on: d, minutes: mins), restingHR: rhr, hrvNight: hrv)
            }.recoveryProfile
        }

        let personA = makeProfile(hrvDrop: 0.04, rhrRise: 0.5)
        let personB = makeProfile(hrvDrop: 0.25, rhrRise: 6.0)
        XCTAssertGreaterThanOrEqual(personA.highDebtDays, 5)
        XCTAssertGreaterThanOrEqual(personB.highDebtDays, 5)
        XCTAssertGreaterThan(abs(personB.hrvDeltaPct ?? 0), abs(personA.hrvDeltaPct ?? 0) + 5.0)
        XCTAssertGreaterThan((personB.rhrDeltaBpm ?? 0), (personA.rhrDeltaBpm ?? 0) + 2.0)
        XCTAssertNotNil(personB.typicalRecoveryNights)
    }

    // MARK: - Circadian Phase (L5/M10, HR nadir, Social Jetlag) & Sleep Gate / WMZ

    func test_CircadianPhaseAndWakeMaintenanceZoneSleepGate() {
        // Weekday bedtime 23:00 (7h = short -> builds debt), weekend bedtime 01:00 (8h -> 2h social jetlag),
        // HR nadir at 03:00 (180m), active daytime steps (08:00..22:00).
        let p = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { d in
            let isWeekend = d.weekday == 5 || d.weekday == 6
            let s = isWeekend
                ? self.night(on: d, bedHour: 25, bedMin: 0, minutes: 480)   // 01:00 -> 09:00
                : self.night(on: d, bedHour: 23, bedMin: 0, minutes: 400)   // 23:00 -> 05:40
            return SleepDebtDayInput(sleep: s, restingHR: 55, hrvNight: 45,
                                     hrNadirMinute: 180, hourlySteps: self.activeDaySteps())
        }

        // L5 should sit overnight, relative amplitude strong, social jetlag near 120-150m.
        XCTAssertNotNil(p.circadian.l5MidpointMinute)
        XCTAssertNotNil(p.circadian.m10MidpointMinute)
        XCTAssertGreaterThan(p.circadian.relativeAmplitude ?? 0, 0.8)
        XCTAssertEqual(p.circadian.hrNadirMidpointMinute, 180)
        XCTAssertGreaterThanOrEqual(p.circadian.socialJetlagMinutes ?? 0, 120)

        // Even with high debt, tonight's sleep gate advance is capped at <= 30 min (respecting WMZ).
        let gate = try! XCTUnwrap(p.sleepGate)
        XCTAssertLessThanOrEqual(gate.advanceMinutes, SleepDebtModel.maxSafeAdvanceMinutes)
        XCTAssertGreaterThan(gate.advanceMinutes, 0)
        XCTAssertNotNil(gate.napWindowStartMinute)
        XCTAssertNotNil(gate.napWindowEndMinute)
    }

    // MARK: - Adaptation Blindness (Subjective vs Objective Divergence)

    func test_AdaptationBlindnessDetectsPositiveCheckInsDuringPhysiologicalStrain() {
        let p = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { d in
            let back = self.day.days(since: d)
            if back < 7 {
                // Multi-night short sleep with HRV drop (-16%), RHR rise (+4 bpm), and delayed HR nadir (+60m).
                return SleepDebtDayInput(sleep: self.night(on: d, minutes: 375),
                                         restingHR: 59, hrvNight: 42, hrNadirMinute: 240)
            }
            return SleepDebtDayInput(sleep: self.night(on: d, minutes: 480),
                                     restingHR: 55, hrvNight: 50, hrNadirMinute: 180)
        }

        // User still rates mornings Good/Great despite multi-night debt + objective strain -> detected.
        let blind = SleepDebtModel.checkAdaptationBlindness(profile: p, recentFeelingScores: [3, 4, 3, 3, 4])
        XCTAssertTrue(blind.detected)
        XCTAssertEqual(blind.positiveCheckIns, 5)
        XCTAssertLessThanOrEqual(blind.hrvDeltaPct ?? 0, -10.0)
        XCTAssertGreaterThanOrEqual(blind.rhrDeltaBpm ?? 0, 3.0)
        XCTAssertGreaterThanOrEqual(blind.nadirDelayMinutes ?? 0, 45)

        // If the user feels Poor (1) on any morning -> not blind to the shortfall.
        let aware = SleepDebtModel.checkAdaptationBlindness(profile: p, recentFeelingScores: [3, 3, 3, 1, 3])
        XCTAssertFalse(aware.detected)

        // If overnight physiology is healthy -> not detected.
        let calm = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { d in
            SleepDebtDayInput(sleep: self.night(on: d, minutes: self.day.days(since: d) < 7 ? 375 : 480),
                              restingHR: 55, hrvNight: 50, hrNadirMinute: 180)
        }
        XCTAssertFalse(SleepDebtModel.checkAdaptationBlindness(profile: calm, recentFeelingScores: [4, 4, 4, 4]).detected)
    }

    // MARK: - Codex Review Regressions (PR 122 Findings 1-5)

    func test_AutomaticModeMonotonicityCodexWeekendCaseAndRandomized() {
        // Finding 1 (exact Codex reproduction): 98 wake days ending Monday 2026-11-30, all starting 23:00,
        // all 420 m except Sat/Sun wake days in the oldest 49 days which are 480 m, no HRV/RHR.
        // Lengthening Saturday Nov 28 from 420 -> 480 must NOT raise target or increase shortfall.
        let endDay = RingDay(iso: "2026-11-30")!
        let satNov28 = RingDay(iso: "2026-11-28")!
        func run(satMinutes: Int) -> SleepDebtProfile {
            SleepDebtModel.compute(day: endDay) { d in
                let back = endDay.days(since: d)
                guard back >= 0 && back < 98 else { return SleepDebtDayInput() }
                if d == satNov28 {
                    return SleepDebtDayInput(sleep: self.night(on: d, bedHour: 23, bedMin: 0, minutes: satMinutes))
                }
                let isWeekend = d.weekday == 5 || d.weekday == 6
                let mins = (back >= 49 && isWeekend) ? 480 : 420
                return SleepDebtDayInput(sleep: self.night(on: d, bedHour: 23, bedMin: 0, minutes: mins))
            }
        }
        let before = run(satMinutes: 420)
        let after = run(satMinutes: 480)
        XCTAssertEqual(after.need.needMinutes, before.need.needMinutes)
        XCTAssertLessThanOrEqual(after.totalDebtMinutes ?? 0, before.totalDebtMinutes ?? 0)

        // Randomized Automatic-mode strict monotonicity: across 40 random 98-day histories,
        // increasing ANY night inside the 14-night window must NEVER raise needMinutes or totalDebtMinutes.
        var state: UInt64 = 0x5EED_CAFE_1234
        func nextInt(_ upper: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(upper))
        }
        for _ in 0..<40 {
            var baseLengths = (0..<98).map { _ in 360 + nextInt(181) }
            let baseProfile = SleepDebtModel.compute(day: endDay) { d in
                let back = endDay.days(since: d)
                guard back >= 0 && back < 98 else { return SleepDebtDayInput() }
                return SleepDebtDayInput(sleep: self.night(on: d, minutes: baseLengths[back]))
            }
            let pick = nextInt(14)
            baseLengths[pick] = min(900, baseLengths[pick] + 15 + nextInt(90))
            let longerProfile = SleepDebtModel.compute(day: endDay) { d in
                let back = endDay.days(since: d)
                guard back >= 0 && back < 98 else { return SleepDebtDayInput() }
                return SleepDebtDayInput(sleep: self.night(on: d, minutes: baseLengths[back]))
            }
            XCTAssertEqual(longerProfile.need.needMinutes, baseProfile.need.needMinutes)
            XCTAssertLessThanOrEqual(longerProfile.totalDebtMinutes ?? 0, baseProfile.totalDebtMinutes ?? 0)
        }
    }

    func test_NoDay56OvernightCliffAndNeedShiftTracked() {
        // Finding 2 (exact Codex reproduction): long 8h history followed by steady 7h nights with no body signals.
        // Between day 55 and day 56 of the 7h stretch, automatic need must transition smoothly (no 60 m cliff)
        // and shortfall must not drop overnight from 630 m to 0.
        let day55 = SleepDebtModel.compute(day: day) { d in
            let back = self.day.days(since: d)
            let mins = back < 55 ? 420 : 480
            return SleepDebtDayInput(sleep: self.night(on: d, minutes: mins))
        }
        let day56 = SleepDebtModel.compute(day: day) { d in
            let back = self.day.days(since: d)
            let mins = back < 56 ? 420 : 480
            return SleepDebtDayInput(sleep: self.night(on: d, minutes: mins))
        }
        XCTAssertLessThanOrEqual(abs(day55.need.automaticNeedMinutes - day56.need.automaticNeedMinutes), 5)
        XCTAssertGreaterThan(day56.totalDebtMinutes ?? 0, 200)
        // Previous-week target tracking captures the gradual downward shift.
        XCTAssertNotNil(day56.need.previousWeekNeedMinutes)
        XCTAssertLessThan(day56.need.needShiftMinutes, 0)
    }

    func test_SleepGateNeverOverlapsWakeMaintenanceZoneAcrossMidnight() {
        // Finding 3 (exact Codex reproduction): 14 nights starting 23:00, 420 m each, target 480 ->
        // recommended gate window must NOT overlap the Wake Maintenance Zone.
        let codexCase = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { d in
            let back = self.day.days(since: d)
            guard back >= 0 && back < 14 else { return SleepDebtDayInput() }
            return SleepDebtDayInput(sleep: self.night(on: d, bedHour: 23, bedMin: 0, minutes: 420))
        }
        let g = try! XCTUnwrap(codexCase.sleepGate)
        XCTAssertFalse(SleepDebtModel.intervalsOverlap(g.forbiddenZoneStartMinute, g.forbiddenZoneEndMinute,
                                                       g.gateStartMinute, g.gateEndMinute),
                       "Gate \(g.gateStartMinute)-\(g.gateEndMinute) overlaps WMZ \(g.forbiddenZoneStartMinute)-\(g.forbiddenZoneEndMinute)")

        // Sweep all 24 onset hours (including midnight wrap at 23:00, 00:00, 00:30, 01:00) and debt sizes.
        for bedHour in 0..<24 {
            for nightLen in [360, 420, 460, 480] {
                let p = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { d in
                    let back = self.day.days(since: d)
                    guard back >= 0 && back < 14 else { return SleepDebtDayInput() }
                    return SleepDebtDayInput(sleep: self.night(on: d, bedHour: bedHour, bedMin: 30, minutes: nightLen))
                }
                let gate = try! XCTUnwrap(p.sleepGate)
                XCTAssertFalse(SleepDebtModel.intervalsOverlap(gate.forbiddenZoneStartMinute,
                                                               gate.forbiddenZoneEndMinute,
                                                               gate.gateStartMinute,
                                                               gate.gateEndMinute),
                               "Overlap at bedHour=\(bedHour), nightLen=\(nightLen)")
            }
        }
    }

    func test_RecoveryForecastAccountsForOldestNightAgingOut() {
        // Finding 4 (exact Codex reproduction): target 480, oldest night (back=13) at 180 m, next 13 at 480 m.
        // Today's debt is 150 m (half weight of 300 m shortfall), and advancing 1 night drops the oldest
        // record out of the 14-night window -> recovery forecast must be 1 night, not 7.
        let p = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { d in
            let back = self.day.days(since: d)
            guard back >= 0 && back < 14 else { return SleepDebtDayInput() }
            let mins = (back == 13) ? 180 : 480
            return SleepDebtDayInput(sleep: self.night(on: d, minutes: mins))
        }
        XCTAssertEqual(p.totalDebtMinutes, 150)
        XCTAssertEqual(p.recoveryNightsEstimate, 1)
    }

    func test_SingleShortNightNeverTriggersMultiNightAdaptationBlindness() {
        // Finding 5a (exact Codex reproduction): all nights at 480 except the newest at 330 m (150 m short),
        // HRV 40 for last 3 vs 50 previously, and 3 Good check-ins -> single short night must NOT trigger.
        let p = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { d in
            let back = self.day.days(since: d)
            let mins = (back == 0) ? 330 : 480
            let hrv = back < 3 ? 40.0 : 50.0
            return SleepDebtDayInput(sleep: self.night(on: d, minutes: mins), restingHR: 55, hrvNight: hrv)
        }
        XCTAssertEqual(p.totalDebtMinutes, 150)
        let blind = SleepDebtModel.checkAdaptationBlindness(profile: p, recentFeelingScores: [3, 3, 3])
        XCTAssertFalse(blind.detected)
    }

    func test_AllSevenRecentNightsMissingNeverReportsCaughtUp() {
        // Finding 5b: all 7 recent nights missing and only 5 older nights (days 7..11) recorded at 480 m ->
        // must be insufficient (nil total/band), never 0 / "Caught up".
        let p = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { d in
            let back = self.day.days(since: d)
            guard back >= 7 && back <= 11 else { return SleepDebtDayInput() }
            return SleepDebtDayInput(sleep: self.night(on: d, minutes: 480))
        }
        XCTAssertEqual(p.recordedNights, 5)
        XCTAssertEqual(p.missingRecentNights, 7)
        XCTAssertEqual(p.coverage, .insufficient)
        XCTAssertNil(p.totalDebtMinutes)
        XCTAssertNil(p.band)
    }

    // MARK: - Review Round 2 Regressions (Zero-Night Coverage, L5 Tie Centering, Night Shift, Smooth IQM, Thresholds)

    func test_ZeroNightsWithFiveNoonStepDaysSuppressesCircadianAndSleepGate() {
        // Codex #1 exact regression: 5 days with noon steps only and 0 sleep/HR/HRV must never
        // report a body-clock midpoint, L5, sleep gate, or nap window.
        let sparseNoonSteps: [Int?] = (0..<24).map { $0 == 12 ? 500 : nil }
        let p = SleepDebtModel.compute(day: day) { d in
            let back = self.day.days(since: d)
            guard back >= 0 && back < 5 else { return SleepDebtDayInput() }
            return SleepDebtDayInput(hourlySteps: sparseNoonSteps)
        }
        XCTAssertEqual(p.recordedNights, 0)
        XCTAssertEqual(p.coverage, .insufficient)
        XCTAssertNil(p.totalDebtMinutes)
        XCTAssertNil(p.circadian.l5MidpointMinute)
        XCTAssertNil(p.circadian.biologicalMidpointMinute)
        XCTAssertNil(p.sleepGate)

        // Even with 24 observed step hours on all 14 days, insufficient sleep coverage (< 5 nights)
        // suppresses body-clock / sleep-gate recommendations.
        let stepsOnlyFullDay = SleepDebtModel.compute(day: day) { d in
            let back = self.day.days(since: d)
            guard back >= 0 && back < 14 else { return SleepDebtDayInput() }
            return SleepDebtDayInput(hourlySteps: self.activeDaySteps())
        }
        XCTAssertEqual(stepsOnlyFullDay.recordedNights, 0)
        XCTAssertEqual(stepsOnlyFullDay.coverage, .insufficient)
        XCTAssertNil(stepsOnlyFullDay.circadian.biologicalMidpointMinute)
        XCTAssertNil(stepsOnlyFullDay.sleepGate)
    }

    func test_EarlySleeper21To05ZeroStepPlateauCentersL5CircularlyAt0100() {
        // Early sleeper quiet 21:00..05:00 (hours 21,22,23,0,1,2,3,4 = 0 steps; hours 5..20 = 600 steps).
        // Tied 5-hour zero-step windows start at 21, 22, 23, 0 -> circular center is 01:00 (60 m), NOT 02:30 (150 m).
        let earlySteps: [Int] = (0..<24).map { h in
            (h >= 21 || h < 5) ? 0 : 600
        }
        let p = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { d in
            let back = self.day.days(since: d)
            guard back >= 0 && back < 14 else { return SleepDebtDayInput() }
            return SleepDebtDayInput(
                sleep: self.night(on: d, bedHour: 21, bedMin: 0, minutes: 480),
                hourlySteps: earlySteps
            )
        }
        XCTAssertEqual(p.circadian.l5MidpointMinute, 60)
        XCTAssertEqual(p.circadian.m10MidpointMinute, 13 * 60)
        XCTAssertEqual(p.circadian.anchorSource, .movement)
    }

    func test_NightShift0800SleeperNeverGetsDaytimeNapOverlappingSleep() {
        // Night-shift schedule: sleeps 08:00..14:40 (400 m vs 480 m target -> builds substantial debt).
        // Must NEVER offer an afternoon nap window overlapping daytime sleep or within 7 circular hours of gate.
        let nightShiftSteps: [Int] = (0..<24).map { h in
            (8...14).contains(h) ? 0 : 500
        }
        let p = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { d in
            let back = self.day.days(since: d)
            guard back >= 0 && back < 14 else { return SleepDebtDayInput() }
            return SleepDebtDayInput(
                sleep: self.night(on: d, bedHour: 32, bedMin: 0, minutes: 400),   // 08:00 -> 14:40 on wake day `d`
                hrNadirMinute: 11 * 60 + 30,
                hourlySteps: nightShiftSteps
            )
        }
        XCTAssertGreaterThanOrEqual(p.totalDebtMinutes ?? 0, 200)
        let gate = try! XCTUnwrap(p.sleepGate)
        XCTAssertNil(gate.napWindowStartMinute)
        XCTAssertNil(gate.napWindowEndMinute)
    }

    func test_ConstantHRVAndRHRDay56TransitionsSmoothlyWithoutStepJump() {
        // With constant HRV and RHR on every prior night, wellRestedLengths includes all 84 prior nights;
        // using interquartileMeanInt prevents a median step jump between day 55 and day 56.
        let day55 = SleepDebtModel.compute(day: day) { d in
            let back = self.day.days(since: d)
            let mins = back < 55 ? 420 : 480
            return SleepDebtDayInput(sleep: self.night(on: d, minutes: mins), restingHR: 55, hrvNight: 50)
        }
        let day56 = SleepDebtModel.compute(day: day) { d in
            let back = self.day.days(since: d)
            let mins = back < 56 ? 420 : 480
            return SleepDebtDayInput(sleep: self.night(on: d, minutes: mins), restingHR: 55, hrvNight: 50)
        }
        XCTAssertLessThanOrEqual(abs(day55.need.automaticNeedMinutes - day56.need.automaticNeedMinutes), 5)
    }

    func test_RaisedStatisticalThresholdsRejectSmallSamplesAnd30MinNadirStepNoise() {
        // 1. Nadir delay of 45 m alone (within 30-min HR sampling step noise) must NOT trigger blindness,
        // while 60 m delay does.
        let delay45 = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { d in
            let back = self.day.days(since: d)
            return SleepDebtDayInput(
                sleep: self.night(on: d, minutes: back < 7 ? 375 : 480),
                restingHR: 55,
                hrvNight: 50,
                hrNadirMinute: back < 3 ? 225 : 180
            )
        }
        XCTAssertFalse(SleepDebtModel.checkAdaptationBlindness(profile: delay45, recentFeelingScores: [4, 4, 4]).detected)

        let delay60 = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { d in
            let back = self.day.days(since: d)
            return SleepDebtDayInput(
                sleep: self.night(on: d, minutes: back < 7 ? 375 : 480),
                restingHR: 55,
                hrvNight: 50,
                hrNadirMinute: back < 3 ? 240 : 180
            )
        }
        XCTAssertTrue(SleepDebtModel.checkAdaptationBlindness(profile: delay60, recentFeelingScores: [4, 4, 4]).detected)

        // 2. Fewer than 28 nights keeps primaryDriver == .insufficientData even when correlation is perfect.
        let only24Nights = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { d in
            let back = self.day.days(since: d)
            guard back >= 0 && back < 24 else { return SleepDebtDayInput() }
            let long = back % 2 == 0
            return SleepDebtDayInput(
                sleep: self.night(on: d, minutes: long ? 510 : 390),
                restingHR: long ? 52 : 60,
                hrvNight: long ? 58 : 38
            )
        }
        XCTAssertEqual(only24Nights.recoveryProfile.primaryDriver, .insufficientData)

        // With >= 28 nights and strong duration correlation (r > 0.8), primaryDriver reports .duration.
        let strong40Nights = SleepDebtModel.compute(day: day, customNeedMinutes: 480) { d in
            let back = self.day.days(since: d)
            guard back >= 0 && back < 40 else { return SleepDebtDayInput() }
            let long = back % 2 == 0
            return SleepDebtDayInput(
                sleep: self.night(on: d, minutes: long ? 510 : 390),
                restingHR: long ? 52 : 60,
                hrvNight: long ? 58 : 38
            )
        }
        XCTAssertEqual(strong40Nights.recoveryProfile.primaryDriver, .duration)
    }
}
