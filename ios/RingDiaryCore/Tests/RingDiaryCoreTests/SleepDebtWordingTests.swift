import Foundation
import XCTest
@testable import RingDiaryCore

final class SleepDebtWordingTests: XCTestCase {
    func test_WordsOnlyModeHidesExactHours() {
        let withHours = SleepDebtWording.headline(totalMinutes: 195, band: "moderate", wordsOnly: false)
        XCTAssertTrue(withHours.contains(DashboardWording.shortDuration(195)), withHours)

        let wordsOnly = SleepDebtWording.headline(totalMinutes: 195, band: "moderate", wordsOnly: true)
        XCTAssertNil(wordsOnly.rangeOfCharacter(from: .decimalDigits), wordsOnly)
        XCTAssertEqual(wordsOnly, "Moderate shortfall")

        let breakdown = SleepDebtWording.breakdownLine(acuteMinutes: 120, chronicMinutes: 75,
                                                       recoveryNights: 5, wordsOnly: true)
        XCTAssertNil(breakdown.rangeOfCharacter(from: .decimalDigits), breakdown)

        let week = SleepDebtWording.weekComparisonLine(weeksLower: 5, weeksHigher: 5, weeksCompared: 12,
                                                       medianMinutes: 180, wordsOnly: true)
        XCTAssertFalse(week.contains(DashboardWording.shortDuration(180)), week)
    }

    func test_allSleepDebtWordingStaysOnWellnessSideWithNoEmDash() throws {
        var lines: [String] = SleepDebtWording.allStaticTexts
        for band in ["none", "low", "moderate", "high", "unknown"] {
            lines.append(SleepDebtWording.bandLabel(band))
            for wordsOnly in [false, true] {
                lines.append(SleepDebtWording.headline(totalMinutes: 210, band: band, wordsOnly: wordsOnly))
                lines.append(SleepDebtWording.headline(totalMinutes: 0, band: band, wordsOnly: wordsOnly))
                lines.append(SleepDebtWording.headline(totalMinutes: nil, band: nil, wordsOnly: wordsOnly))
            }
        }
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
        lines.append(SleepDebtWording.sleepGateLine(gateStart: 22 * 60 + 30, gateEnd: 23 * 60, advanceMinutes: 25,
                                                    wmzStart: 20 * 60 + 30, wmzEnd: 22 * 60 + 45))
        lines.append(SleepDebtWording.sleepGateLine(gateStart: 22 * 60 + 45, gateEnd: 23 * 60 + 15, advanceMinutes: 0,
                                                    wmzStart: 20 * 60 + 30, wmzEnd: 22 * 60 + 45))
        if let nap = SleepDebtWording.napWindowLine(start: 13 * 60, end: 15 * 60) { lines.append(nap) }
        lines.append(SleepDebtWording.circadianLine(bioMidpoint: 180, socialJetlag: 90, lastShift: 45))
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
                                                              nadirDelayMinutes: nil))

        let banned = try NSRegularExpression(pattern:
            #"(?i)\b(diag[n]os\w*|disease\w*|illness\w*|ill|sick\w*|infect\w*|fever|covid|flu|treat\w*|symptom\w*|abnormal|insomn\w*|apne\w*|diabet\w*|mortal\w*|docto[r]|sleep deprived)\b"#)
        for text in lines {
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(text.contains("\u{2014}"), "Em dash forbidden: \(text)")
            XCTAssertNil(banned.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                         "Banned clinical/alarm word in: \(text)")
        }
    }

    func test_PreferencesDefaultsStartOffAndPresetsCoverSevenToNineHours() {
        XCTAssertEqual(SleepDebtPreferences.customChoices.first, 420)
        XCTAssertEqual(SleepDebtPreferences.customChoices.last, 540)
        XCTAssertEqual(SleepDebtPreferences.customChoices.count, 9)
    }
}
