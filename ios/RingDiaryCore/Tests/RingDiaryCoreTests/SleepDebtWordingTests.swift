import Foundation
import XCTest
@testable import RingDiaryCore

final class SleepDebtWordingTests: XCTestCase {
    func test_WordsOnlyModeHidesExactHoursAndAlignsTrailingSummary() {
        let withHours = SleepDebtWording.headline(totalMinutes: 195, band: "moderate", wordsOnly: false)
        XCTAssertTrue(withHours.contains(DashboardWording.shortDuration(195)), withHours)

        let wordsOnly = SleepDebtWording.headline(totalMinutes: 195, band: "moderate", wordsOnly: true)
        XCTAssertNil(wordsOnly.rangeOfCharacter(from: .decimalDigits), wordsOnly)
        XCTAssertEqual(wordsOnly, "Moderate shortfall")

        let breakdown = SleepDebtWording.breakdownLine(acuteMinutes: 120, chronicMinutes: 75,
                                                       recoveryNights: 5, wordsOnly: true)
        XCTAssertTrue(!breakdown.contains("120") && !breakdown.contains("75") && !breakdown.contains("5 "), breakdown)

        let week = SleepDebtWording.weekComparisonLine(weeksLower: 5, weeksHigher: 5, weeksCompared: 12,
                                                       medianMinutes: 180, wordsOnly: true)
        XCTAssertFalse(week.contains(DashboardWording.shortDuration(180)), week)

        // LastNightCard trailing summary aligns with "At updated target" when totalDebt == 0 and needShift <= -10.
        XCTAssertEqual(
            SleepDebtWording.trailingSummary(totalMinutes: 0, band: "none", wordsOnly: true,
                                             needShiftMinutes: -15, isManual: false),
            "At updated target"
        )
        XCTAssertEqual(
            SleepDebtWording.trailingSummary(totalMinutes: 0, band: "none", wordsOnly: true,
                                             needShiftMinutes: 0, isManual: false),
            "Caught up"
        )
        XCTAssertEqual(
            SleepDebtWording.trailingSummary(totalMinutes: 0, band: "none", wordsOnly: true,
                                             needShiftMinutes: -15, isManual: true),
            "Caught up"
        )
        XCTAssertNil(SleepDebtWording.trailingSummary(totalMinutes: nil, band: nil, wordsOnly: true))
    }

    func test_CircadianLineNamesOnlyInputsActuallyUsed() {
        let both = SleepDebtWording.circadianLine(bioMidpoint: 180, usesMovement: true, usesHeartRate: true,
                                                  socialJetlag: nil, lastShift: nil)
        XCTAssertTrue(both.contains("movement hours") && both.contains("heart rate low point"), both)

        let moveOnly = SleepDebtWording.circadianLine(bioMidpoint: 180, usesMovement: true, usesHeartRate: false,
                                                      socialJetlag: nil, lastShift: nil)
        XCTAssertTrue(moveOnly.contains("movement hours"), moveOnly)
        XCTAssertFalse(moveOnly.contains("heart rate"), moveOnly)

        let hrOnly = SleepDebtWording.circadianLine(bioMidpoint: 180, usesMovement: false, usesHeartRate: true,
                                                    socialJetlag: nil, lastShift: nil)
        XCTAssertTrue(hrOnly.contains("heart rate low point"), hrOnly)
        XCTAssertFalse(hrOnly.contains("movement"), hrOnly)

        let sleepOnly = SleepDebtWording.circadianLine(bioMidpoint: 180, usesMovement: false, usesHeartRate: false,
                                                       socialJetlag: nil, lastShift: nil)
        XCTAssertTrue(sleepOnly.contains("recorded sleep midpoints"), sleepOnly)
        XCTAssertFalse(sleepOnly.contains("movement"), sleepOnly)
        XCTAssertFalse(sleepOnly.contains("heart rate"), sleepOnly)
    }

    func test_allSleepDebtWordingStaysPlainPersonSpecificAndJargonFree() throws {
        var lines: [String] = SleepDebtWording.allStaticTexts
        for band in ["none", "low", "moderate", "high", "unknown"] {
            lines.append(SleepDebtWording.bandLabel(band))
            for wordsOnly in [false, true] {
                lines.append(SleepDebtWording.headline(totalMinutes: 210, band: band, wordsOnly: wordsOnly))
                lines.append(SleepDebtWording.headline(totalMinutes: 0, band: band, wordsOnly: wordsOnly))
                lines.append(SleepDebtWording.headline(totalMinutes: 0, band: band, wordsOnly: wordsOnly,
                                                       needShiftMinutes: -15, isManual: false))
                lines.append(SleepDebtWording.headline(totalMinutes: nil, band: nil, wordsOnly: wordsOnly))
                if let trail = SleepDebtWording.trailingSummary(totalMinutes: 210, band: band, wordsOnly: wordsOnly) {
                    lines.append(trail)
                }
            }
        }
        if let shiftDown = SleepDebtWording.needShiftLine(shiftMinutes: -15, isManual: false) { lines.append(shiftDown) }
        if let shiftUp = SleepDebtWording.needShiftLine(shiftMinutes: 20, isManual: false) { lines.append(shiftUp) }
        XCTAssertNil(SleepDebtWording.needShiftLine(shiftMinutes: -15, isManual: true))
        XCTAssertNil(SleepDebtWording.needShiftLine(shiftMinutes: -5, isManual: false))
        if let recAuto = SleepDebtWording.targetReconciliationLine(shortWindowNeed: 420, twoWeekNeed: 480, isManual: false) {
            lines.append(recAuto)
        }
        if let recManual = SleepDebtWording.targetReconciliationLine(shortWindowNeed: 420, twoWeekNeed: 495, isManual: true) {
            lines.append(recManual)
        }
        XCTAssertNil(SleepDebtWording.targetReconciliationLine(shortWindowNeed: 480, twoWeekNeed: 485, isManual: false))
        for manual in [false, true] {
            for drift in [false, true] {
                for prior in [3, 40] {
                    lines.append(SleepDebtWording.methodLine(recordedNights: 12, needMinutes: 465,
                                                             isManual: manual, driftProtected: drift,
                                                             priorNights: prior))
                }
            }
        }
        for wordsOnly in [false, true] {
            lines.append(SleepDebtWording.breakdownLine(acuteMinutes: 0, chronicMinutes: 0, recoveryNights: 0, wordsOnly: wordsOnly))
            lines.append(SleepDebtWording.breakdownLine(acuteMinutes: 120, chronicMinutes: 90, recoveryNights: 6, wordsOnly: wordsOnly))
            lines.append(SleepDebtWording.weekComparisonLine(weeksLower: 10, weeksHigher: 1, weeksCompared: 12, medianMinutes: 90, wordsOnly: wordsOnly))
            lines.append(SleepDebtWording.weekComparisonLine(weeksLower: 1, weeksHigher: 10, weeksCompared: 12, medianMinutes: 240, wordsOnly: wordsOnly))
            lines.append(SleepDebtWording.weekComparisonLine(weeksLower: 5, weeksHigher: 5, weeksCompared: 12, medianMinutes: 150, wordsOnly: wordsOnly))
        }
        if let gap = SleepDebtWording.freeDayGapLine(gapMinutes: 75) { lines.append(gap) }
        XCTAssertNil(SleepDebtWording.freeDayGapLine(gapMinutes: 20))
        for usesMove in [false, true] {
            for usesHR in [false, true] {
                lines.append(SleepDebtWording.circadianLine(bioMidpoint: 180, usesMovement: usesMove,
                                                            usesHeartRate: usesHR, socialJetlag: 90, lastShift: 45))
            }
        }
        lines.append(SleepDebtWording.circadianLine(bioMidpoint: 180, socialJetlag: 10, lastShift: -35))
        lines.append(SleepDebtWording.circadianLine(bioMidpoint: 180, socialJetlag: nil, lastShift: 5))
        lines.append(SleepDebtWording.circadianLine(bioMidpoint: nil, socialJetlag: nil, lastShift: nil))
        for driver in ["duration", "timing", "both", "insufficientData"] {
            if let rec = SleepDebtWording.recoveryProfileLine(hrvDeltaPct: -14.0, rhrDeltaBpm: 3.2,
                                                              typicalRecoveryNights: 3, driver: driver) {
                lines.append(rec)
            }
        }
        lines.append(SleepDebtWording.adaptationBlindnessLine(positiveCheckIns: 4, recentCheckIns: 5,
                                                              hrvDeltaPct: -12.0, rhrDeltaBpm: 2.8,
                                                              nadirDelayMinutes: 60))
        lines.append(SleepDebtWording.adaptationBlindnessLine(positiveCheckIns: 3, recentCheckIns: 4,
                                                              hrvDeltaPct: nil, rhrDeltaBpm: nil,
                                                              nadirDelayMinutes: 45))

        let banned = try NSRegularExpression(pattern:
            #"(?i)\b(diag[n]os\w*|disease\w*|illness\w*|ill|sick\w*|infect\w*|fever|covid|flu|treat\w*|symptom\w*|abnormal|insomn\w*|apne\w*|diabet\w*|mortal\w*|docto[r]|sleep deprived|sleep gate|wake maintenance|sleep pressure|adaptation blindness)\b"#)
        for text in lines {
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(text.contains("\u{2014}"), "Em dash forbidden: \(text)")
            XCTAssertNil(banned.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                         "Banned clinical/jargon word in: \(text)")
            XCTAssertFalse(text.contains("often levels off"), "General claim forbidden: \(text)")
            XCTAssertFalse(text.contains("often feels harder"), "General claim forbidden: \(text)")
        }
    }

    func test_PreferencesDefaultsStartOffAndPresetsCoverSevenToNineHours() {
        XCTAssertEqual(SleepDebtPreferences.customChoices.first, 420)
        XCTAssertEqual(SleepDebtPreferences.customChoices.last, 540)
        XCTAssertEqual(SleepDebtPreferences.customChoices.count, 9)
    }

    func test_PickerStateRetriesOnUnchangedSyncCompletionSeparatesFailuresAndIgnoresStaleRequests() {
        // When automatic target moved down recently, 0 debt says "At updated target", not "Caught up".
        let shifted = SleepDebtWording.headline(totalMinutes: 0, band: "none", wordsOnly: false,
                                                needShiftMinutes: -15, isManual: false)
        XCTAssertTrue(shifted.contains("At updated target"), shifted)
        XCTAssertFalse(shifted.contains("Caught up"), shifted)

        // 1. Sync-busy attempt queues retry and rolls displayed selection back to screen's persisted value.
        var picker = SleepNeedPickerState(displayedMinutes: 0, persistedMinutes: 0)
        let req1 = picker.beginRequest()
        XCTAssertTrue(picker.applyOutcome(requestID: req1, requestedMinutes: 495, outcome: .busy))
        XCTAssertEqual(picker.displayedMinutes, 0)
        XCTAssertEqual(picker.persistedMinutes, 0)
        XCTAssertEqual(picker.pendingMinutes, 495)
        XCTAssertTrue(picker.syncBusy)
        XCTAssertFalse(picker.updateFailed)

        // Sync finishes (`true -> false`) WITHOUT changing initialProfile: `retryTargetOnSyncChange` returns 495.
        XCTAssertNil(picker.retryTargetOnSyncChange(wasSyncing: false, isSyncing: true))
        XCTAssertEqual(picker.retryTargetOnSyncChange(wasSyncing: true, isSyncing: false), 495)

        let req2 = picker.beginRequest()
        XCTAssertTrue(picker.applyOutcome(requestID: req2, requestedMinutes: 495, outcome: .updated))
        XCTAssertEqual(picker.displayedMinutes, 495)
        XCTAssertEqual(picker.persistedMinutes, 495)
        XCTAssertNil(picker.pendingMinutes)
        XCTAssertFalse(picker.syncBusy)
        XCTAssertFalse(picker.updateFailed)

        // 2. Non-busy read failure sets `.failed` (updateFailed == true), NOT `syncBusy`, with no queued sync retry.
        let req3 = picker.beginRequest()
        XCTAssertTrue(picker.applyOutcome(requestID: req3, requestedMinutes: 450, outcome: .failed))
        XCTAssertEqual(picker.displayedMinutes, 495)
        XCTAssertEqual(picker.persistedMinutes, 495)
        XCTAssertNil(picker.pendingMinutes)
        XCTAssertFalse(picker.syncBusy)
        XCTAssertTrue(picker.updateFailed)

        // 3. Out-of-order stale completion from an older request is ignored.
        let staleID = picker.beginRequest()
        let latestID = picker.beginRequest()
        XCTAssertFalse(picker.applyOutcome(requestID: staleID, requestedMinutes: 420, outcome: .updated))
        XCTAssertEqual(picker.displayedMinutes, 495)
        XCTAssertTrue(picker.applyOutcome(requestID: latestID, requestedMinutes: 510, outcome: .updated))
        XCTAssertEqual(picker.displayedMinutes, 510)
        XCTAssertEqual(picker.persistedMinutes, 510)
        XCTAssertFalse(picker.updateFailed)
    }
}
