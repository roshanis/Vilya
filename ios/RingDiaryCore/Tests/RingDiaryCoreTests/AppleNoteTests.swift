import RingDiaryCore
import XCTest

/// The Apple on-device note's rules: when the phone asks the model, what Today shows, and the texts.
/// All data here is made up.
final class AppleNoteTests: XCTestCase {
    let today = AppleNoteToday(day: "2026-03-04", facts: "{\"f\":1}", values: "{\"v\":1}",
                               plain: "Your ring's sleep record last night was 7h 5m.", lastNight: "recorded",
                               bodySignals: false)

    func decide(_ state: AppleNoteState = AppleNoteState(), switchOn: Bool = true, sampleMode: Bool = false,
                onScreen: Bool = true, inFlight: Bool = false, modelReady: Bool = true,
                today: AppleNoteToday?) -> AppleNoteDecision {
        state.decide(switchOn: switchOn, sampleMode: sampleMode, onScreen: onScreen, inFlight: inFlight,
                     modelReady: modelReady, today: today)
    }

    func testRulesInOrder() {
        XCTAssertEqual(decide(switchOn: false, sampleMode: true, today: today), .wait(.off))
        XCTAssertEqual(decide(sampleMode: true, onScreen: false, today: today), .wait(.sampleMode))
        XCTAssertEqual(decide(onScreen: false, inFlight: true, today: today), .wait(.notOnScreen))
        XCTAssertEqual(decide(inFlight: true, modelReady: false, today: today), .wait(.inFlight))
        XCTAssertEqual(decide(modelReady: false, today: today), .wait(.modelNotReady))
        XCTAssertEqual(decide(today: nil), .wait(.noNoteToday))
        var missing = today
        missing.lastNight = "missing"
        XCTAssertEqual(decide(today: missing), .wait(.nothingToWord))
        var body = today
        body.bodySignals = true
        XCTAssertEqual(decide(today: body), .wait(.bodySignals))
        XCTAssertEqual(decide(today: today), .word)
    }

    func testOneTryPerSetOfFacts() {
        let failed = AppleNoteState().recording(AppleNoteTry(facts: today.facts, values: today.values,
                                                             reason: "check_words"), day: today.day)
        XCTAssertEqual(decide(failed, today: today), .wait(.alreadyWorded))
        var changed = today
        changed.values = "{\"v\":2}"
        XCTAssertEqual(decide(failed, today: changed), .word)
    }

    func testTriesAreCappedEachDayAndANewDayStartsAgain() {
        var state = AppleNoteState()
        for i in 0..<AppleNoteState.maxTriesPerDay {
            state = state.recording(AppleNoteTry(facts: "{\"f\":\(i + 10)}", values: today.values, reason: "timeout"),
                                    day: today.day)
        }
        XCTAssertEqual(decide(state, today: today), .wait(.tooManyTries))
        var tomorrow = today
        tomorrow.day = "2026-03-05"
        XCTAssertEqual(decide(state, today: tomorrow), .word)
        XCTAssertTrue(state.on(day: tomorrow.day).tries.isEmpty)
    }

    func testShownUsesTheModelsNoteOnlyForTheSameFacts() {
        let worded = "Your ring's sleep record last night was 7h 5m, from 23:10 to 06:15."
        let state = AppleNoteState().recording(AppleNoteTry(facts: today.facts, values: today.values, reason: "ok",
                                                            aiText: worded), day: today.day)
        let shown = state.shown(today, switchOn: true)
        XCTAssertEqual(shown.text, worded)
        XCTAssertEqual(shown.author, TodaySummary.Note.phoneAppleAuthor)
        XCTAssertEqual(Wording.noteAuthor(shown), "Worded on this phone by Apple Intelligence")

        XCTAssertEqual(state.shown(today, switchOn: false).text, today.plain)
        var changed = today
        changed.facts = "{\"f\":2}"
        XCTAssertEqual(state.shown(changed, switchOn: true).text, today.plain)
        XCTAssertEqual(state.shown(changed, switchOn: true).author, TodaySummary.Note.phoneAuthor)
        var body = today
        body.bodySignals = true
        XCTAssertEqual(state.shown(body, switchOn: true).text, today.plain)
        var tomorrow = today
        tomorrow.day = "2026-03-05"
        XCTAssertEqual(state.shown(tomorrow, switchOn: true).text, today.plain)
    }

    func testPlainNoteIsReadyBeforeAIAnswersAndIfItBecomesUnavailable() {
        let state = AppleNoteState()
        XCTAssertEqual(decide(state, modelReady: false, today: today), .wait(.modelNotReady))
        XCTAssertEqual(state.shown(today, switchOn: true).text, today.plain)

        XCTAssertEqual(decide(state, today: today), .word)
        XCTAssertEqual(decide(state, inFlight: true, today: today), .wait(.inFlight))
        let pending = state.shown(today, switchOn: true)
        XCTAssertEqual(pending.text, today.plain)
        XCTAssertEqual(pending.author, TodaySummary.Note.phoneAuthor)

        let failure = AppleNoteTry(facts: today.facts, values: today.values, reason: "model_unavailable")
        let fallback = state.recording(failure, day: today.day).shown(today, switchOn: true)
        XCTAssertEqual(fallback, pending)
    }

    func testAFailedTryShowsThePlainNote() {
        let state = AppleNoteState().recording(AppleNoteTry(facts: today.facts, values: today.values,
                                                            reason: "model_refused"), day: today.day)
        XCTAssertEqual(state.shown(today, switchOn: true).text, today.plain)
        XCTAssertEqual(state.lastReason(day: today.day), "model_refused")
        XCTAssertNil(state.lastReason(day: "2026-03-05"))
    }

    func testStateRoundTripsThroughJSON() throws {
        let state = AppleNoteState().recording(AppleNoteTry(facts: today.facts, values: today.values, reason: "ok",
                                                            aiText: "x", seconds: 1.5), day: today.day)
        let back = try JSONDecoder().decode(AppleNoteState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(back, state)
    }

    func testStatusTexts() {
        XCTAssertEqual(AppleNoteTexts.status(availability: .notEnabled, switchOn: true, lastReason: nil),
                       "Turn on Apple Intelligence in Settings to use this. Until then the plain note is shown.")
        XCTAssertNil(AppleNoteTexts.status(availability: .available, switchOn: true, lastReason: nil))
        XCTAssertNil(AppleNoteTexts.status(availability: .available, switchOn: false, lastReason: "ok"))
        XCTAssertEqual(AppleNoteTexts.status(availability: .available, switchOn: true, lastReason: "ok"),
                       "Today's note was worded on this phone.")
        for code in AppleNoteState.modelReasons.union(["check_words", "declined"]) {
            let text = AppleNoteTexts.reasonText(code)
            XCTAssertTrue(text.hasSuffix("the plain note is shown."), text)
        }
        for availability in [AppleModelAvailability.needsNewerSystem, .deviceNotEligible, .notEnabled, .notReady,
                             .unknown] {
            XCTAssertNotNil(AppleNoteTexts.status(availability: availability, switchOn: false, lastReason: nil))
        }
    }

    func testFooterPromisesNothingLeavesThePhone() {
        XCTAssertTrue(AppleNoteTexts.footer.contains("nothing is sent anywhere"))
        XCTAssertTrue(AppleNoteTexts.footer.hasSuffix(Wording.notMedical))
    }
}
