import Foundation
import XCTest
@testable import RingDiaryCore

final class CardioStrainTests: XCTestCase {
    func testEmptySamplesYieldRestZero() {
        let s = CardioStrain.compute(samples: [])
        XCTAssertEqual(s.score, 0.0)
        XCTAssertEqual(s.band, "Rest")
        XCTAssertEqual(s.cardioMinutes, 0)
        XCTAssertNil(s.peakBPM)
    }

    func testWorkoutRaisesStrainIntoHighBandLogarithmically() {
        // 45 minutes of tempo/threshold effort (9 five-minute samples at 155 bpm, RHR 60, max 185)
        // %HRR = (155 - 60) / 125 = 0.76 -> Zone 3 Tempo (2.1/min * 45 = 94.5 impulse -> ~13.3 strain)
        // Plus 20 minutes at 168 bpm -> %HRR = 0.864 -> Zone 4 Threshold (3.6/min * 20 = 72 impulse)
        var samples: [CardioHRSample] = []
        for i in 0..<9 {
            samples.append(CardioHRSample(minuteOfDay: 10 * 60 + i * 5, bpm: 155))
        }
        for i in 0..<4 {
            samples.append(CardioHRSample(minuteOfDay: 11 * 60 + i * 5, bpm: 168))
        }
        let s = CardioStrain.compute(samples: samples, restingHR: 60, maxHR: 185)
        XCTAssertGreaterThan(s.score, 16.0)
        XCTAssertLessThanOrEqual(s.score, 21.0)
        XCTAssertEqual(s.cardioMinutes, 65)
        XCTAssertEqual(s.peakBPM, 168)
        XCTAssertEqual(s.band, "High")
    }

    func testDynamicDailyTargetScalesWithReadinessAndFlags() {
        let push = DynamicDailyTarget.forDay(readiness: 90, flagged: false, baselineSteps: 9_000)
        XCTAssertEqual(push.tier, .push)
        XCTAssertEqual(push.stepGoal, 11_000)

        let steadyBecauseFlagged = DynamicDailyTarget.forDay(readiness: 88, flagged: true, baselineSteps: 9_000)
        XCTAssertEqual(steadyBecauseFlagged.tier, .steady)
        XCTAssertEqual(steadyBecauseFlagged.stepGoal, 9_000)

        let recovery = DynamicDailyTarget.forDay(readiness: 62, flagged: false, baselineSteps: 9_000)
        XCTAssertEqual(recovery.tier, .recovery)
        XCTAssertEqual(recovery.stepGoal, 6_000)
        XCTAssertLessThan(recovery.strainHigh, steadyBecauseFlagged.strainLow)
    }

    func testWordingIsCleanWellnessLanguage() {
        let s = CardioStrain.compute(samples: [CardioHRSample(minuteOfDay: 600, bpm: 145, durationMinutes: 30)])
        let t = DynamicDailyTarget.forDay(readiness: 86)
        let line = CardioStrainWording.summaryLine(strain: s, target: t)
        XCTAssertTrue(line.contains("Cardio load"))
        XCTAssertTrue(line.contains("Push day"))
        XCTAssertTrue(line.contains("load 14 to 17.5."))
        XCTAssertFalse(line.contains("\u{2014}"))

        let rec = DynamicDailyTarget.forDay(readiness: 62)
        XCTAssertTrue(CardioStrainWording.summaryLine(strain: s, target: rec).contains("load 4 to 8.5."))
        let steady = DynamicDailyTarget.forDay(readiness: 78)
        XCTAssertTrue(CardioStrainWording.summaryLine(strain: s, target: steady).contains("load 10 to 13.5."))
    }

    func testNonFiniteInputsAreGuarded() {
        XCTAssertNil(CardioStrain.zone(bpm: .nan, restingHR: 60, maxHR: 185))
        XCTAssertNil(CardioStrain.zone(bpm: 150, restingHR: .nan, maxHR: 185))
        XCTAssertNil(CardioStrain.zone(bpm: 150, restingHR: 60, maxHR: .infinity))
        let inf = CardioStrain.compute(samples: [CardioHRSample(minuteOfDay: 600, bpm: 150, durationMinutes: .infinity)])
        XCTAssertEqual(inf.score, 0.0)
        XCTAssertEqual(inf.band, "Rest")
        let nanResting = CardioStrain.compute(samples: [CardioHRSample(minuteOfDay: 600, bpm: 150, durationMinutes: 10)],
                                              restingHR: .nan, maxHR: 185)
        XCTAssertEqual(nanResting.score, 0.0)
    }
}
