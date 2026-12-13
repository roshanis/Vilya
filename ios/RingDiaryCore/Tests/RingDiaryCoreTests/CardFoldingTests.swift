import XCTest
@testable import RingDiaryCore

final class CardFoldingTests: XCTestCase {
    func testEveryCardStartsFoldedAndOpensAndFoldsAgain() {
        for card in CardFolding.cards { XCTAssertFalse(CardFolding.isOpen(card.key, stored: "")) }
        var stored = CardFolding.toggled("night", stored: "")
        XCTAssertEqual(stored, "night")
        stored = CardFolding.toggled("Readiness", stored: stored)
        XCTAssertEqual(stored, "Readiness,night")   // the page's order, whatever order they were opened in
        XCTAssertTrue(CardFolding.isOpen("night", stored: stored))
        stored = CardFolding.toggled("night", stored: stored)
        XCTAssertEqual(stored, "Readiness")
        XCTAssertEqual(CardFolding.toggled("Readiness", stored: stored), "")
    }

    func testUnknownNamesAreIgnored() {
        XCTAssertEqual(CardFolding.open(in: "night,nonsense,,vitals"), ["night", "vitals"])
        XCTAssertEqual(CardFolding.toggled("nonsense", stored: "night"), "night")
        XCTAssertEqual(CardFolding.toggled("vitals", stored: "nonsense"), "vitals")
    }

    func testTheNineCardsOfTodayAllFoldAndNoneIsListedTwice() {
        XCTAssertEqual(CardFolding.cards.map(\.key),
                       ["Readiness", "Sleep", "Activity", "night", "vitals", "activity", "day", "timeline", "tags"])
        XCTAssertEqual(Set(CardFolding.cards.map(\.key)).count, 9)
        XCTAssertEqual(Set(CardFolding.cards.map(\.title)).count, 9)
        XCTAssertEqual(CardFolding.title("vitals"), "Readings")
    }

    func testSummariesAndSpokenLines() {
        XCTAssertEqual(CardFolding.scoreSummary(score: 98, label: "Good"), "98 · Good")
        XCTAssertEqual(CardFolding.scoreSummary(score: nil, label: ""), "No score")
        XCTAssertEqual(CardFolding.scoreSummary(score: 7, label: "In progress"), "7 · In progress")
        XCTAssertEqual(CardFolding.stepsSummary(5340), "5,340 steps")
        XCTAssertEqual(CardFolding.stepsSummary(1), "1 step")
        XCTAssertNil(CardFolding.stepsSummary(nil))
        XCTAssertEqual(CardFolding.spoken(key: "night", summary: nil), "Last night, folded")
        XCTAssertEqual(CardFolding.spoken(key: "Readiness", summary: "98 · Good"), "Readiness details, 98 · Good, folded")
    }

    func testTheStoredListHoldsOnlyCardNames() {
        var stored = ""
        for card in CardFolding.cards { stored = CardFolding.toggled(card.key, stored: stored) }
        XCTAssertEqual(stored, CardFolding.cards.map(\.key).joined(separator: ","))
        XCTAssertNil(stored.rangeOfCharacter(from: .decimalDigits))
    }

    func testAnActivityStillInProgressShowsNoScoreOnItsFoldedLine() {
        XCTAssertEqual(CardFolding.scoreSummary(score: 7, label: "In progress", inProgress: true), "In progress")
        XCTAssertEqual(CardFolding.scoreSummary(score: 7, label: "", inProgress: true), "No score")
        XCTAssertEqual(CardFolding.scoreSummary(score: 72, label: "Fair"), "72 · Fair")
    }
}
