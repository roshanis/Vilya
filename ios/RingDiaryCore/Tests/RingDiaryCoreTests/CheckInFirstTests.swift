import XCTest
@testable import RingDiaryCore

final class CheckInFirstTests: XCTestCase {
    private func waits(enabled: Bool = true, isToday: Bool = true, sample: Bool = false,
                       answer: CheckInFirst.Answer = .notYet, skipped: String = "") -> Bool {
        CheckInFirst.waits(enabled: enabled, isToday: isToday, sample: sample, answer: answer,
                           skippedDay: skipped, day: "2026-12-13")
    }

    func testOffUnlessTurnedOn() {
        XCTAssertFalse(waits(enabled: false))
        XCTAssertTrue(waits())
    }

    func testOnlyTodayAndNeverInSampleMode() {
        XCTAssertFalse(waits(isToday: false))
        XCTAssertFalse(waits(sample: true))
    }

    func testAnAnswerOrASkipShowsThePage() {
        XCTAssertFalse(waits(answer: .answered))
        XCTAssertFalse(waits(skipped: "2026-12-13"))
        // Yesterday's skip does not carry over.
        XCTAssertTrue(waits(skipped: "2026-12-12"))
    }

    func testAnUnreadableFileNeverHoldsThePageBack() {
        XCTAssertFalse(waits(answer: .unreadable))
        // Before the file is read the numbers stay covered, so they never flash first.
        XCTAssertTrue(waits(answer: .unknown))
    }

    func testAnAnswerCountsOnlyForTheDayItWasReportedFor() {
        XCTAssertEqual(CheckInFirst.answer(for: "2026-12-13", reportedDay: "2026-12-13", reported: .answered), .answered)
        // Yesterday's answer never uncovers today, not even for one frame.
        XCTAssertEqual(CheckInFirst.answer(for: "2026-12-13", reportedDay: "2026-12-12", reported: .answered), .unknown)
        XCTAssertEqual(CheckInFirst.answer(for: "2026-12-13", reportedDay: nil, reported: .answered), .unknown)
        XCTAssertTrue(waits(answer: CheckInFirst.answer(for: "2026-12-13", reportedDay: "2026-12-12", reported: .answered)))
    }

    func testClearingAnAnswerDoesNotCoverNumbersAlreadySeen() {
        XCTAssertTrue(CheckInFirst.clearedAfterAnswer(was: .answered, now: .notYet))
        XCTAssertFalse(CheckInFirst.clearedAfterAnswer(was: .unknown, now: .notYet))
        XCTAssertFalse(CheckInFirst.clearedAfterAnswer(was: .answered, now: .answered))
    }

    func testWordingStaysPlain() {
        for text in [CheckInFirst.prompt, CheckInFirst.waitingLine, CheckInFirst.skip, CheckInFirst.spokenCovered,
                     CheckInFirst.switchTitle, CheckInFirst.switchNote] {
            for word in ["diagnos", "treat", "normal", "must"] {
                XCTAssertFalse(text.lowercased().contains(word), text)
            }
        }
    }
}
