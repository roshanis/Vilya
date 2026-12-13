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

    func testTheChartLeavesUnreadableSpansAsAGap() {
        // 200 min light, then 45 min of an unknown code, then deep: the unknown span is not drawn as light, and no
        // step line goes into or out of it.
        let stages = ["light", "0x05", "deep"]
        XCTAssertEqual(SleepStagesState.drawnSpans(stages), [0, 2])
        XCTAssertEqual(SleepStagesState.connectors(stages), [])
    }

    func testConnectorsJoinOnlyNeighbouringReadableStagesThatDiffer() {
        let stages = ["light", "deep", "deep", "0x07", "rem", "awake", "light"]
        XCTAssertEqual(SleepStagesState.drawnSpans(stages), [0, 1, 2, 4, 5, 6])
        XCTAssertEqual(SleepStagesState.connectors(stages), [1, 5, 6])
    }

    func testALaterReadOfTheSameNightDrawsEverySpan() {
        // The same night once the code is read as REM: every span is drawn, with its step lines.
        let before = ["light", "0x05", "deep"], after = ["light", "rem", "deep"]
        XCTAssertEqual(SleepStagesState.drawnSpans(before).count, 2)
        XCTAssertEqual(SleepStagesState.drawnSpans(after), [0, 1, 2])
        XCTAssertEqual(SleepStagesState.connectors(after), [1, 2])
        XCTAssertEqual(SleepStagesState.of(totals: ["light": 200, "rem": 45, "deep": 60]), .readable(unknownMinutes: 0))
    }
}
