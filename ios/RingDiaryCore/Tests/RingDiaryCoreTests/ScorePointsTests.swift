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

    func testTheSummarySaysMostOnlyForMoreThanHalfTheLoss() {
        // Codex's case: 85 from 88, 88, 80, 88, 70 loses 3 points from each part.
        let even = ScorePoints.compute(score: 85, parts: [("resting_hr", 88), ("hrv", 88), ("temperature", 80),
                                                         ("sleep", 88), ("activity_balance", 70)])!
        XCTAssertEqual(even.rows.map(\.lost), [3, 3, 3, 3, 3])
        XCTAssertEqual(even.summary, "The missing 15 points were spread evenly across 5 parts.")
        // One part holds back more than half.
        let one = ScorePoints.compute(score: 88, parts: [("resting_hr", 60), ("hrv", 100), ("temperature", 100),
                                                        ("sleep", 96), ("activity_balance", 90)])!
        XCTAssertEqual(one.summary, "Most of the missing 12 points came from resting heart rate.")
        // No one or two parts pass half: the largest share, never "most".
        let spread = ScorePoints.compute(score: 80, parts: [("resting_hr", 76), ("hrv", 80), ("temperature", 80),
                                                           ("sleep", 84), ("activity_balance", 80)])!
        XCTAssertEqual(spread.rows.map(\.lost), [6, 5, 4, 3, 2])
        XCTAssertEqual(spread.summary, "Most of the missing 20 points came from resting heart rate and HRV balance.")
        let flat = ScorePoints.compute(score: 85, parts: [("resting_hr", 84), ("hrv", 88), ("temperature", 80),
                                                         ("sleep", 88), ("activity_balance", 80)])!
        XCTAssertEqual(flat.rows.map(\.lost), [4, 3, 3, 3, 2])
        XCTAssertEqual(flat.summary, "The largest share of the missing 15 points came from resting heart rate.")
        // Whatever it names with "most" really is more than half.
        var seed: UInt64 = 7
        func next() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % 101) }
        for _ in 0..<500 {
            let parts = ["resting_hr", "hrv", "temperature", "sleep", "activity_balance"].map { (name: $0, value: next()) }
            let exact = parts.reduce(0.0) { $0 + Double(ScorePoints.weights[$1.name]! * $1.value) } / 100
            let p = ScorePoints.compute(score: Int(exact.rounded()), parts: parts)!
            guard p.summary.hasPrefix("Most of") else { continue }
            let named = p.rows.filter { p.summary.contains(ScorePoints.inSentence($0.label)) }
            XCTAssertGreaterThan(named.reduce(0) { $0 + $1.lost } * 2, 100 - p.score, p.summary)
        }
    }

    func testTiesForTheMostAreAllNamed() {
        // Antigravity's cases. Three tied at 4 of 15: no single "largest share".
        let three = ScorePoints.compute(score: 85, parts: [("resting_hr", 84), ("hrv", 84), ("temperature", 80),
                                                          ("sleep", 84), ("activity_balance", 100)])!
        XCTAssertEqual(three.rows.map(\.lost), [4, 4, 4, 3, 0])
        XCTAssertEqual(three.summary, "The missing 15 points were split across 4 parts, led by resting heart rate, "
                                      + "HRV balance and previous night.")
        // Two tied at 4 of 16: exactly half is not "most", and neither is dropped.
        let two = ScorePoints.compute(score: 84, parts: [("resting_hr", 84), ("hrv", 84), ("temperature", 80),
                                                        ("sleep", 88), ("activity_balance", 80)])!
        XCTAssertEqual(two.rows.map(\.lost), [4, 4, 3, 3, 2])
        XCTAssertEqual(two.summary, "The missing 16 points were split across 5 parts, led by resting heart rate "
                                    + "and HRV balance.")
        // "The largest share" always names a part that alone held back the most.
        var seed: UInt64 = 5
        func next() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return 60 + Int((seed >> 33) % 41) }
        for _ in 0..<800 {
            let parts = ["resting_hr", "hrv", "temperature", "sleep", "activity_balance"].map { (name: $0, value: next()) }
            let exact = parts.reduce(0.0) { $0 + Double(ScorePoints.weights[$1.name]! * $1.value) } / 100
            let p = ScorePoints.compute(score: Int(exact.rounded()), parts: parts)!
            if p.summary.hasPrefix("The largest share") {
                XCTAssertGreaterThan(p.rows[0].lost, p.rows[1].lost, p.summary)
            }
            let top = p.rows[0].lost
            for row in p.rows where row.lost == top && top > 0 && !p.summary.contains("evenly") {
                XCTAssertTrue(p.summary.contains(ScorePoints.inSentence(row.label)), "\(p.summary) \(p.rows.map(\.lost))")
            }
        }
    }

    func testAPartAt100NeverPaysForAnotherPartsShortfall() {
        // Antigravity's case: no temperature, 100 / 98 / 98 / 100, Readiness 99.
        let q = ScorePoints.compute(score: 99, parts: [("resting_hr", 100), ("hrv", 98), ("sleep", 98),
                                                      ("activity_balance", 100)])!
        for row in q.rows where row.value == 100 { XCTAssertEqual(row.lost, 0, row.name) }
        XCTAssertEqual(q.rows.reduce(0) { $0 + $1.lost }, 1)
        XCTAssertTrue(["hrv", "sleep"].contains(q.rows[0].name))

        // Codex's case: no activity balance, Readiness 99, only temperature below 100.
        let p = ScorePoints.compute(score: 99, parts: [("resting_hr", 100), ("hrv", 100), ("temperature", 96),
                                                      ("sleep", 100)])!
        let byName = Dictionary(uniqueKeysWithValues: p.rows.map { ($0.name, $0) })
        XCTAssertEqual(byName["temperature"]?.lost, 1)
        for name in ["resting_hr", "hrv", "sleep"] { XCTAssertEqual(byName[name]?.lost, 0, name) }
        XCTAssertEqual(p.rows.first?.name, "temperature")
        XCTAssertEqual(p.summary, "The missing point came from skin temperature.")
    }

    func testEveryMixOfMissingPartsKeepsFullPartsFull() {
        let all = ["resting_hr", "hrv", "temperature", "sleep", "activity_balance"]
        var seed: UInt64 = 99
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        for mask in 1..<32 {
            let names = all.indices.filter { mask & (1 << $0) != 0 }.map { all[$0] }
            for _ in 0..<60 {
                // About half the parts at 100, the rest anywhere.
                let parts = names.map { (name: $0, value: next(2) == 0 ? 100 : next(101)) }
                let weight = parts.reduce(0) { $0 + ScorePoints.weights[$1.name]! }
                let exact = parts.reduce(0.0) { $0 + Double(ScorePoints.weights[$1.name]! * $1.value) } / Double(weight)
                let score = Int(exact.rounded())
                let p = ScorePoints.compute(score: score, parts: parts)!
                XCTAssertEqual(p.rows.reduce(0) { $0 + $1.earned }, score)
                XCTAssertEqual(p.rows.reduce(0) { $0 + $1.available }, 100)
                XCTAssertTrue(p.rows.allSatisfy { $0.lost >= 0 && $0.earned >= 0 })
                let shortfall = parts.contains { $0.value < 100 }
                for row in p.rows where row.value == 100 && shortfall {
                    XCTAssertEqual(row.lost, 0, "\(parts) \(score)")
                }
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
