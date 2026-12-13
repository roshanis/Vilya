import XCTest
@testable import RingDiaryCore

final class ScorePointsTests: XCTestCase {
    private let readiness: [(name: String, value: Int)] = [
        ("resting_hr", 100), ("hrv", 76), ("temperature", 100), ("sleep", 76), ("activity_balance", 60),
    ]

    func testRowsAddUpToTheScoreAndTo100() {
        // 25 + 19 + 15 + 19 + 6 = 84
        let p = ScorePoints.compute(score: 84, parts: readiness)!
        XCTAssertEqual(p.rows.reduce(0) { $0 + $1.earned }, 84)
        XCTAssertEqual(p.rows.reduce(0) { $0 + $1.available }, 100)
        let byName = Dictionary(uniqueKeysWithValues: p.rows.map { ($0.name, $0) })
        XCTAssertEqual(byName["resting_hr"]?.available, 25)
        XCTAssertEqual(byName["resting_hr"]?.earned, 25)
        XCTAssertEqual(byName["hrv"]?.earned, 19)
        XCTAssertEqual(byName["sleep"]?.earned, 19)
        XCTAssertEqual(byName["temperature"]?.earned, 15)
        XCTAssertEqual(byName["activity_balance"]?.available, 10)
        XCTAssertEqual(byName["activity_balance"]?.earned, 6)
        XCTAssertEqual(p.totalLine, "84 of 100 points")
    }

    func testThePartThatHeldBackMostComesFirstAndTiesKeepTheScoresOrder() {
        let p = ScorePoints.compute(score: 84, parts: readiness)!
        XCTAssertEqual(p.rows.map(\.name), ["hrv", "sleep", "activity_balance", "resting_hr", "temperature"])
        XCTAssertEqual(p.summary, "Most of the missing 16 points came from HRV balance and previous night.")
    }

    func testLinesAndSpokenText() {
        let p = ScorePoints.compute(score: 84, parts: readiness)!
        XCTAssertEqual(p.rows[0].line, "19 of 25 points")
        XCTAssertEqual(p.rows[0].spoken, "HRV balance, 19 of 25 points")
        XCTAssertEqual(p.rows[3].line, "All 25 points")
        XCTAssertEqual(p.rows[3].spoken, "Resting heart rate, all 25 points")
    }

    func testAFullScoreSaysSo() {
        let p = ScorePoints.compute(score: 100, parts: readiness.map { ($0.name, 100) })!
        XCTAssertTrue(p.rows.allSatisfy { $0.lost == 0 })
        XCTAssertEqual(p.summary, "Every part gave all its points.")
    }

    func testMissingPartsShareTheirWeightAmongTheRest() {
        // Calibrating: only last night's sleep. All 100 points rest on it.
        let p = ScorePoints.compute(score: 76, parts: [("sleep", 76)])!
        XCTAssertEqual(p.rows.count, 1)
        XCTAssertEqual(p.rows[0].available, 100)
        XCTAssertEqual(p.rows[0].earned, 76)
        // Without temperature: 25, 25, 25, 10 of 85.
        let q = ScorePoints.compute(score: 90, parts: [("resting_hr", 100), ("hrv", 80), ("sleep", 90),
                                                      ("activity_balance", 90)])!
        XCTAssertEqual(q.rows.reduce(0) { $0 + $1.available }, 100)
        XCTAssertEqual(q.rows.reduce(0) { $0 + $1.earned }, 90)
        XCTAssertTrue(q.rows.allSatisfy { $0.earned <= $0.available && $0.earned >= 0 })
    }

    func testEveryScoreFromEveryMixOfValuesAddsUp() {
        // The score a real day would show is the rounded weighted mean; a point either way must still add up.
        let names = ["total", "efficiency", "deep", "rem", "restfulness", "timing"]
        var seed: UInt64 = 42
        func next() -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % 101)
        }
        for _ in 0..<500 {
            let parts = names.map { (name: $0, value: next()) }
            let exact = parts.reduce(0.0) { $0 + Double(ScorePoints.weights[$1.name]! * $1.value) } / 100
            for score in [Int(exact.rounded()), max(0, Int(exact.rounded()) - 1), min(100, Int(exact.rounded()) + 1)] {
                let p = ScorePoints.compute(score: score, parts: parts)!
                XCTAssertEqual(p.rows.reduce(0) { $0 + $1.earned }, score)
                XCTAssertEqual(p.rows.reduce(0) { $0 + $1.available }, 100)
                XCTAssertTrue(p.rows.allSatisfy { $0.earned >= 0 && $0.earned <= $0.available })
            }
        }
    }

    func testNothingToShow() {
        XCTAssertNil(ScorePoints.compute(score: nil, parts: readiness))
        XCTAssertNil(ScorePoints.compute(score: 84, parts: []))
        XCTAssertNil(ScorePoints.compute(score: 84, parts: [("unknown", 50)]))
        XCTAssertNil(ScorePoints.compute(score: 84, parts: [("sleep", 50), ("sleep", 60)]))
        XCTAssertNil(ScorePoints.compute(score: 101, parts: readiness))
    }

    func testOnePointAndActivityWording() {
        let p = ScorePoints.compute(score: 99, parts: [("steps", 100), ("movement", 98)])!
        XCTAssertEqual(p.summary, "The missing point came from move every hour.")
        XCTAssertEqual(p.rows[0].line, "39 of 40 points")
        XCTAssertEqual(ScorePoints.inSentence("REM sleep and Deep sleep"), "REM sleep and deep sleep")
    }

    func testEveryWeightHasAPlainLabelAndEachScoresWeightsAddTo100() {
        for name in ScorePoints.weights.keys {
            XCTAssertNotEqual(DashboardWording.partLabel(name), name, name)
        }
        let groups = [["total", "efficiency", "deep", "rem", "restfulness", "timing"], ["steps", "movement"],
                      ["resting_hr", "hrv", "temperature", "sleep", "activity_balance"]]
        for group in groups {
            XCTAssertEqual(group.reduce(0) { $0 + ScorePoints.weights[$1]! }, 100)
        }
        XCTAssertEqual(Set(groups.flatMap { $0 }), Set(ScorePoints.weights.keys))
    }
}
