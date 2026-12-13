import XCTest
@testable import RingDiaryCore

final class SleepStagesStateTests: XCTestCase {
    func testNoMinutesIsEmpty() {
        XCTAssertEqual(SleepStagesState.of(totals: [:]), .empty)
        XCTAssertEqual(SleepStagesState.of(totals: ["light": 0, "0x05": 0]), .empty)
        XCTAssertNil(SleepStagesState.empty.line)
    }

    func testOnlyUnknownCodesIsUnreadableNotAwakeOrAsleep() {
        let s = SleepStagesState.of(totals: ["0x05": 300, "0x07": 180])
        XCTAssertEqual(s, .unreadable(unknownMinutes: 480))
        XCTAssertEqual(s.line?.hasPrefix("The ring recorded a session, but the sleep stages could not be read."), true)
    }

    func testAwakeOnlyIsAKnownNightWithNoSleep() {
        XCTAssertEqual(SleepStagesState.of(totals: ["awake": 40]), .awakeOnly)
        XCTAssertNil(SleepStagesState.awakeOnly.line)
    }

    func testAwakePlusUnknownIsStillUnreadable() {
        XCTAssertEqual(SleepStagesState.of(totals: ["awake": 20, "0x09": 60]), .unreadable(unknownMinutes: 60))
    }

    func testKnownSleepWithoutUnknownHasNoLine() {
        let s = SleepStagesState.of(totals: ["light": 200, "deep": 60, "rem": 90, "awake": 15])
        XCTAssertEqual(s, .readable(unknownMinutes: 0))
        XCTAssertNil(s.line)
    }

    func testMixedNamesTheUnreadMinutesWithoutCountingThem() {
        let s = SleepStagesState.of(totals: ["light": 200, "0x05": 45])
        XCTAssertEqual(s, .readable(unknownMinutes: 45))
        XCTAssertEqual(s.line, "\(Wording.duration(minutes: 45)!) had a sleep stage the app can't read yet and is not counted as sleep.")
    }

    func testNegativeMinutesCountAsZero() {
        XCTAssertEqual(SleepStagesState.of(totals: ["0x05": -10]), .empty)
        XCTAssertEqual(SleepStagesState.of(totals: ["rem": -5, "awake": 10]), .awakeOnly)
    }

    func testKnownStagesMatchTheScores() {
        XCTAssertEqual(SleepStagesState.known, ["light", "deep", "rem", "awake"])
    }
}
