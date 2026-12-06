// RingScoresTests: NoteWording rules that the golden file pins too, written out here so that each one
// reads on its own. All replies are made up.
import Foundation
import RingTime
import XCTest
@testable import RingScores

final class NoteWordingTests: XCTestCase {
    let bundle = NoteBundle(
        day: RingDay(year: 2026, month: 3, day: 2)!,
        facts: NoteFacts(dataStage: "learning", lastNight: "recorded", shortNight: false, nightLengthVsUsual: nil,
                         bedtimeVsUsual: nil, stepsYesterday: "recorded", stepsYesterdayVsUsual: nil,
                         bodySignals: false, suggestion: "none"),
        values: NoteValues(bedtime: "23:52", wakeTime: "06:47", nightLength: "6h 55m", stepsYesterday: "6,912 steps"),
        local: NoteLocal(baselineNights: 0, nightsRecorded: 1, nightsRecordedText: "1 night", bodyInputs: nil))

    /// A second made-up morning: a short and late night, with usual values to compare it with.
    let settled = NoteBundle(
        day: RingDay(year: 2026, month: 12, day: 4)!,
        facts: NoteFacts(dataStage: "settled", lastNight: "recorded", shortNight: true, nightLengthVsUsual: "shorter",
                         bedtimeVsUsual: "later", stepsYesterday: "recorded", stepsYesterdayVsUsual: "about the same",
                         bodySignals: false, suggestion: "earlier_night"),
        values: NoteValues(bedtime: "01:55", wakeTime: "06:45", nightLength: "4h 50m", usualNightLength: "7h 15m",
                           usualBedtime: "23:35", stepsYesterday: "7,940 steps"),
        local: NoteLocal(baselineNights: 14, nightsRecorded: 20, nightsRecordedText: "20 nights", bodyInputs: nil))

    func code(_ raw: String) -> String? {
        if case .failure(let f) = NoteWording.check(reply: raw, bundle: bundle) { return f.code }
        return nil
    }

    func final(_ raw: String) -> String? {
        if case .success(let a) = NoteWording.check(reply: raw, bundle: bundle) { return a.final }
        return nil
    }

    func testSkipIsDeclined() {
        for raw in ["SKIP", "skip", "Skip.", "  skip \n", "\u{017F}kip", "SK\u{0130}P", "sk\u{0131}p.", "S\u{212A}IP"] {
            XCTAssertEqual(code(raw), "declined", raw)
        }
        for raw in ["skip..", "Skipped.", "SKIP SKIP", "skip!"] {
            XCTAssertNotEqual(code(raw), "declined", raw)
            XCTAssertNotNil(code(raw), raw)
        }
    }

    func testCurlyQuotesAndDashesAreNormalized() {
        let raw = "Your ring\u{2019}s sleep record last night was {night_length} \u{2013} from {bedtime} to {wake_time}.\n"
        XCTAssertEqual(final(raw), "Your ring's sleep record last night was 6h 55m - from 23:52 to 06:47.")
        let em = "Your ring\u{2018}s sleep record last night was {night_length} \u{2014} from {bedtime} to {wake_time}."
        XCTAssertEqual(final(em), "Your ring's sleep record last night was 6h 55m - from 23:52 to 06:47.")
        // NFC first: the Greek question mark is a semicolon, and e with a combining accent is one letter.
        XCTAssertEqual(final("Your ring's sleep record last night was {night_length}\u{037E} from {bedtime} to {wake_time}."),
                       "Your ring's sleep record last night was 6h 55m; from 23:52 to 06:47.")
        XCTAssertEqual(code("Your ring's sleep record last night was {night_length}, cafe\u{0301}."), "check_charset")
        // Python's spaces, and only those: U+0085 and U+2028 are spaces, U+200B is not.
        let steps = "Yesterday your ring counted {steps_yesterday}."
        XCTAssertNotNil(final("Your ring's sleep record last night was {night_length}.\u{85}" + steps))
        XCTAssertNotNil(final("Your ring's sleep record last night was {night_length}.\u{2028}\u{2028}\u{2028}" + steps))
        XCTAssertEqual(code("Your ring's sleep record last night was {night_length}.\u{200B} " + steps), "check_charset")
        XCTAssertEqual(code("Your ring's sleep record last night was {night_length}.\r\n\r\n\r\n" + steps), "check_layout")
        XCTAssertNotNil(final("Your ring's sleep record last night was {night_length}.\r\r\r" + steps))
        // The reply is kept exactly as received.
        if case .success(let a) = NoteWording.check(reply: raw, bundle: bundle) {
            XCTAssertTrue(a.reply.unicodeScalars.elementsEqual(raw.unicodeScalars))
        } else {
            XCTFail("not accepted")
        }
    }

    /// The look-behinds and look-aheads of the Mac's patterns work in NSRegularExpression on Linux and
    /// on the phone: a listed word inside a longer word never counts, and the word itself always does.
    func testNoLookBehindRegression() {
        let rx = NoteWording.Rx.self
        func residueCode(_ text: String) -> String? { rx.residueChecks.first { $0.re.search(text) }?.code }
        XCTAssertEqual(residueCode("ill"), "check_medical")
        XCTAssertNil(residueCode("still"))
        XCTAssertNil(residueCode("pillow"))
        XCTAssertEqual(residueCode("Heart"), "check_medical")
        XCTAssertNil(residueCode("sweetheart"))
        XCTAssertEqual(residueCode("i"), "check_feeling")
        XCTAssertNil(residueCode("with it in"))
        XCTAssertEqual(residueCode("can't"), "check_meta")
        XCTAssertNil(residueCode("cant"))
        XCTAssertTrue(rx.bareRecord.search("a sleep record"))
        XCTAssertFalse(rx.bareRecord.search("a sleep record of"))
        XCTAssertFalse(rx.sleepBedWords.search("asleep"))
        XCTAssertTrue(rx.repeatedWord.search("The the"))
        XCTAssertFalse(rx.repeatedWord.search("ring ring's"))
        XCTAssertEqual(rx.questionOrder.firstStart("so, was"), 2)
        XCTAssertEqual(rx.recordWords.count("sleep record and sleep records and sleep record"), 2)
        // The same rules on whole replies.
        XCTAssertNotNil(final("Your ring logged a sleep record of {night_length} last night. Yesterday your ring counted {steps_yesterday}."))
        XCTAssertEqual(code("Your ring logged {night_length} last night, a sleep record. Yesterday your ring counted {steps_yesterday}."),
                       "check_binding")
        XCTAssertNotNil(final("Yesterday your ring counted {steps_yesterday}. Your ring's sleep record last night was {night_length}."))
    }

    /// Two facts that touch would run two values into one string of digits ("23:354h 50m"). A letter of
    /// either case next to a brace is glue as well; punctuation next to a brace is not.
    func testFactsThatTouchALetterOrAnotherFactAreRefused() {
        let rx = NoteWording.Rx.self
        for glued in ["was{night_length}", "WAS{night_length}", "{night_length}in", "{night_length}In",
                      "{usual_bedtime}{night_length}"] {
            XCTAssertTrue(rx.gluedPlaceholder.search(glued), glued)
        }
        for apart in ["was {night_length} in", "{night_length}-from", "({night_length})", "{usual_bedtime}-{night_length}"] {
            XCTAssertFalse(rx.gluedPlaceholder.search(apart), apart)
        }
        XCTAssertEqual(code("Your ring's sleep record last night WAS{night_length}."), "check_placeholder")
        XCTAssertEqual(code("Your ring's sleep record last night was {night_length}In bed."), "check_placeholder")
        let touching = "Your ring's sleep record: you went to bed later than your usual {usual_bedtime}{night_length}."
        if case .failure(let f) = NoteWording.check(reply: touching, bundle: settled) {
            XCTAssertEqual(f.code, "check_placeholder")
        } else {
            XCTFail("two facts that touch were accepted")
        }
        XCTAssertEqual(final("Your ring's sleep record last night was {night_length}-from {bedtime} to {wake_time}."),
                       "Your ring's sleep record last night was 6h 55m-from 23:52 to 06:47.")
    }

    /// "a ring" is another person's ring whatever stands between the two words: every run of characters
    /// that no word holds is one gap. An apostrophe is part of a word, so the word list refuses "a 'ring'".
    func testARingIsRefusedAcrossPunctuation() {
        let base = "Your ring's sleep record last night was {night_length}"
        for tail in [", a ring.", ", a, ring.", ", a - ring.", ", a (ring).", ", a-ring.", ", a: ring.", ", a 'ring'.",
                     ", a. Ring counted {steps_yesterday} yesterday."] {
            XCTAssertEqual(code(base + tail), "check_words", tail)
        }
        XCTAssertEqual(code("Your ring's sleep record of {night_length} was logged with a, (last night) - ring."),
                       "check_words")
        XCTAssertEqual(NoteWording.Rx.notWord.sub("a, ( ) - ring's; x", " ").text, "a ring's x")
        // "a" before another word stays allowed, also with a fact and a comma before that word.
        XCTAssertEqual(final("Your ring logged a {night_length} sleep record last night."),
                       "Your ring logged a 6h 55m sleep record last night.")
        XCTAssertEqual(final("Your ring logged a {night_length} sleep record last night, with your ring."),
                       "Your ring logged a 6h 55m sleep record last night, with your ring.")
    }
}
