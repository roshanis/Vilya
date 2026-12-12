// RingScoresTests: PR 910 exact numerical score contributor breakdown and data-confidence indicator.
import Foundation
import XCTest
@testable import RingScores

final class ScoreBreakdownTests: XCTestCase {
    func testReadinessDeltasAndPointsSumExactlyToScore() throws {
        let parts = [
            ScorePart(name: "resting_hr", value: 95),
            ScorePart(name: "hrv", value: 65),
            ScorePart(name: "temperature", value: 100),
            ScorePart(name: "sleep", value: 88),
            ScorePart(name: "activity_balance", value: 100),
        ]
        let b = try XCTUnwrap(ScoreBreakdown.compute(kind: .readiness, score: 87, parts: parts))
        XCTAssertEqual(b.coveragePercent, 100)
        XCTAssertEqual(b.missing, [])
        XCTAssertEqual(b.confidence.level, .high)
        XCTAssertNil(b.confidence.detail)
        XCTAssertEqual(b.contributors.reduce(0) { $0 + $1.maxPoints }, 100)
        XCTAssertEqual(b.contributors.reduce(0) { $0 + $1.points }, 87)
        XCTAssertEqual(b.baseline + b.contributors.reduce(0) { $0 + $1.delta }, 87)
        XCTAssertEqual(b.contributor(named: "hrv")?.delta, -5)
        XCTAssertEqual(b.contributor(named: "hrv")?.signedDeltaText, "\u{2212}5")
    }

    func testConfidenceLevelsCoverLearningModerateLowAndHigh() throws {
        // Learning (calibrating)
        let learning = try XCTUnwrap(ScoreBreakdown.compute(
            kind: .readiness, score: 82,
            parts: [ScorePart(name: "sleep", value: 82)],
            calibrating: true, nights: 2
        ))
        XCTAssertEqual(learning.confidence.level, .learning)
        XCTAssertEqual(learning.confidence.label, "Learning")
        XCTAssertTrue(learning.confidence.summaryLine.contains("2 of 3 nights"))

        // Low confidence (< 50% weight coverage: only sleep = 25% of Readiness)
        let low = try XCTUnwrap(ScoreBreakdown.compute(
            kind: .readiness, score: 78,
            parts: [ScorePart(name: "sleep", value: 78)],
            calibrating: false, nights: 10
        ))
        XCTAssertEqual(low.coveragePercent, 25)
        XCTAssertEqual(low.confidence.level, .low)
        XCTAssertEqual(low.confidence.label, "Limited data")
        XCTAssertTrue(low.confidence.detail?.contains("resting heart rate") == true)
        XCTAssertEqual(low.baseline + low.contributors.reduce(0) { $0 + $1.delta }, 78)

        // Moderate confidence (50-84% coverage: resting_hr + hrv + sleep = 75%)
        let mod = try XCTUnwrap(ScoreBreakdown.compute(
            kind: .readiness, score: 84,
            parts: [ScorePart(name: "resting_hr", value: 86), ScorePart(name: "hrv", value: 80), ScorePart(name: "sleep", value: 86)],
            calibrating: false, nights: 14
        ))
        XCTAssertEqual(mod.coveragePercent, 75)
        XCTAssertEqual(mod.confidence.level, .moderate)
        XCTAssertEqual(mod.confidence.label, "Moderate confidence")
        XCTAssertEqual(mod.missing, ["temperature", "activity_balance"])
        XCTAssertEqual(mod.baseline + mod.contributors.reduce(0) { $0 + $1.delta }, 84)
    }

    func testSleepAndActivityBreakdownsPreserveExactIdentitiesAcrossRange() throws {
        let sleepParts = [
            ScorePart(name: "total", value: 92),
            ScorePart(name: "efficiency", value: 88),
            ScorePart(name: "deep", value: 70),
            ScorePart(name: "rem", value: 76),
            ScorePart(name: "restfulness", value: 95),
            ScorePart(name: "timing", value: 100),
        ]
        let s = try XCTUnwrap(ScoreBreakdown.compute(kind: .sleep, score: 87, parts: sleepParts))
        XCTAssertEqual(s.coveragePercent, 100)
        XCTAssertEqual(s.contributors.reduce(0) { $0 + $1.maxPoints }, 100)
        XCTAssertEqual(s.contributors.reduce(0) { $0 + $1.points }, 87)
        XCTAssertEqual(s.baseline + s.contributors.reduce(0) { $0 + $1.delta }, 87)

        let actParts = [ScorePart(name: "steps", value: 42), ScorePart(name: "movement", value: 60)]
        let a = try XCTUnwrap(ScoreBreakdown.compute(kind: .activity, score: 49, parts: actParts))
        XCTAssertEqual(a.coveragePercent, 100)
        XCTAssertEqual(a.contributors.reduce(0) { $0 + $1.points }, 49)
        XCTAssertEqual(a.baseline + a.contributors.reduce(0) { $0 + $1.delta }, 49)

        // Nil score or empty parts -> nil breakdown.
        XCTAssertNil(ScoreBreakdown.compute(kind: .sleep, score: nil, parts: sleepParts))
        XCTAssertNil(ScoreBreakdown.compute(kind: .activity, score: 50, parts: []))
    }

    func testConfidenceTextHasNoEmDashesOrMedicalClaims() throws {
        let cases = [
            try XCTUnwrap(ScoreBreakdown.compute(kind: .readiness, score: 80, parts: [ScorePart(name: "sleep", value: 80)], calibrating: true, nights: 1)),
            try XCTUnwrap(ScoreBreakdown.compute(kind: .readiness, score: 80, parts: [ScorePart(name: "sleep", value: 80)], calibrating: false, nights: 10)),
            try XCTUnwrap(ScoreBreakdown.compute(kind: .readiness, score: 80, parts: [ScorePart(name: "sleep", value: 80), ScorePart(name: "hrv", value: 80), ScorePart(name: "resting_hr", value: 80)], calibrating: false, nights: 10)),
        ]
        for b in cases {
            let line = b.confidence.summaryLine
            XCTAssertFalse(line.contains("\u{2014}"), line)
            XCTAssertFalse(line.lowercased().contains("accura"), line)
            XCTAssertFalse(line.lowercased().contains("medical"), line)
        }
    }
}
