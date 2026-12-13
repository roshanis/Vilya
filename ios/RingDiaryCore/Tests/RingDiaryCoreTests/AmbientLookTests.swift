import XCTest
@testable import RingDiaryCore

final class AmbientLookTests: XCTestCase {
    private func points(_ scores: [Int?], endingBefore day: Int = 29) -> [TrendScorePoint] {
        scores.enumerated().map { i, s in
            TrendScorePoint(iso: String(format: "2026-11-%02d", day - scores.count + i), score: s)
        }
    }

    func testStoredLook() {
        XCTAssertEqual(AmbientLook.look(stored: nil), .ambient)
        XCTAssertEqual(AmbientLook.look(stored: "plain"), .plain)
        XCTAssertEqual(AmbientLook.look(stored: "sparkly"), .ambient)
        XCTAssertEqual(AmbientLook.Look.allCases.map(\.label), ["Ambient", "Plain"])
    }

    func testPlainHasNoBackdropAtAll() {
        for standing in [UsualComparison.Standing.above, .below, .atUsual, nil] {
            XCTAssertNil(AmbientLook.mood(look: .plain, standing: standing, minuteOfDay: nil))
            XCTAssertNil(AmbientLook.mood(look: .plain, standing: standing, minuteOfDay: 20 * 60))
        }
    }

    func testTheTintFollowsTheStandingNotTheScore() {
        XCTAssertEqual(AmbientLook.mood(look: .ambient, standing: .above, minuteOfDay: 7 * 60), .warm)
        XCTAssertEqual(AmbientLook.mood(look: .ambient, standing: .below, minuteOfDay: 7 * 60), .calm)
        XCTAssertEqual(AmbientLook.mood(look: .ambient, standing: .atUsual, minuteOfDay: 7 * 60), .soft)
        XCTAssertEqual(AmbientLook.mood(look: .ambient, standing: nil, minuteOfDay: nil), .soft)
    }

    func testEveningIsTodayFrom18Only() {
        XCTAssertEqual(AmbientLook.mood(look: .ambient, standing: .above, minuteOfDay: 18 * 60), .evening)
        XCTAssertEqual(AmbientLook.mood(look: .ambient, standing: .above, minuteOfDay: 18 * 60 - 1), .warm)
        // A past day has no clock: it keeps its own morning tint whatever the time now.
        XCTAssertEqual(AmbientLook.mood(look: .ambient, standing: .below, minuteOfDay: nil), .calm)
    }

    func testPersonalBestIsStrictlyTheHighestOfTheWindow() {
        let earlier = points([70, 72, 75, 80, 81, 79, 84])
        XCTAssertTrue(AmbientLook.isPersonalBest(day: "2026-11-29", score: 85, points: earlier))
        XCTAssertFalse(AmbientLook.isPersonalBest(day: "2026-11-29", score: 84, points: earlier))
        XCTAssertFalse(AmbientLook.isPersonalBest(day: "2026-11-29", score: nil, points: earlier))
        // Too little history: no best yet.
        XCTAssertFalse(AmbientLook.isPersonalBest(day: "2026-11-29", score: 99, points: points([70, 72, nil, 75])))
        // The day's own row and later days never count.
        let withSelf = earlier + [TrendScorePoint(iso: "2026-11-29", score: 85), TrendScorePoint(iso: "2026-11-30", score: 99)]
        XCTAssertTrue(AmbientLook.isPersonalBest(day: "2026-11-29", score: 85, points: withSelf))
    }

    func testEveningRecap() {
        let usual = UsualComparison(usual: 79, delta: 5, days: 28)
        XCTAssertEqual(AmbientLook.eveningRecap(steps: 6240, readiness: 84, usual: usual),
                       "Today so far: 6,240 steps. This morning's Readiness was 84, 5 above your usual.")
        XCTAssertEqual(AmbientLook.eveningRecap(steps: nil, readiness: 84, usual: nil),
                       "This morning's Readiness was 84.")
        XCTAssertEqual(AmbientLook.eveningRecap(steps: 1, readiness: nil, usual: nil), "Today so far: 1 step.")
        XCTAssertNil(AmbientLook.eveningRecap(steps: nil, readiness: nil, usual: usual))
    }

    func testWordingStaysWellness() {
        for text in [AmbientLook.bestLine, AmbientLook.pickerNote,
                     AmbientLook.eveningRecap(steps: 10, readiness: 60, usual: UsualComparison(usual: 79, delta: -19, days: 28))!] {
            for word in ["diagnos", "treat", "normal", "should", "warning"] {
                XCTAssertFalse(text.lowercased().contains(word), text)
            }
        }
    }
}
