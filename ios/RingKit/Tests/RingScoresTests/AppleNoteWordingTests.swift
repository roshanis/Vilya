// RingScoresTests: the instructions for Apple's on-device model. Its examples must pass the phone's
// own checks, and the text must hold no digit, no sensitive topic and nothing outside plain ASCII.
// All data here is made up.
import Foundation
import RingTime
import XCTest
@testable import RingScores

final class AppleNoteWordingTests: XCTestCase {
    let values = NoteValues(bedtime: "23:40", wakeTime: "06:30", nightLength: "6h 50m", usualNightLength: "7h 25m",
                            usualBedtime: "23:05", stepsYesterday: "4,210 steps")

    func bundle(_ facts: NoteFacts) -> NoteBundle {
        NoteBundle(day: RingDay(year: 2026, month: 3, day: 4)!, facts: facts, values: values,
                   local: NoteLocal(baselineNights: 16, nightsRecorded: 17, nightsRecordedText: "", bodyInputs: nil))
    }

    func testEveryExamplePassesEveryCheck() {
        XCTAssertEqual(AppleNoteWording.exampleReplies.count, 2)
        for (facts, reply) in AppleNoteWording.exampleReplies {
            switch NoteWording.check(reply: reply, bundle: bundle(facts)) {
            case .success(let accepted):
                XCTAssertFalse(accepted.final.contains("{"), accepted.final)
                XCTAssertTrue(accepted.final.contains("6h 50m"), accepted.final)
            case .failure(let failure):
                XCTFail("example rejected with \(failure.code): \(reply)")
            }
        }
    }

    func testExamplesAreInTheInstructionsWithTheirPhraseLines() {
        let text = AppleNoteWording.instructions + "\n"   // the literal ends without a newline
        for (facts, reply) in AppleNoteWording.exampleReplies {
            XCTAssertTrue(text.contains("You reply:\n" + reply + "\n"), reply)
            let lines = NoteWording.phraseLines(facts).map { $0.label + ": " + $0.phrase }.joined(separator: "\n")
            XCTAssertTrue(text.contains("You receive:\n" + lines + "\nYou reply:\n" + reply), lines)
        }
    }

    func testExamplePayloadsAreValid() {
        for (facts, _) in AppleNoteWording.exampleReplies {
            XCTAssertTrue(NoteWording.checkPayload(NoteWording.payload(facts)))
        }
    }

    func testInstructionsHoldNoDigitAndOnlyPlainASCII() {
        for s in (AppleNoteWording.instructions + AppleNoteWording.focusedInstructions).unicodeScalars {
            XCTAssertFalse(s.properties.generalCategory == .decimalNumber, "digit in the instructions")
            XCTAssertTrue(s == "\n" || (0x20...0x7E).contains(s.value), "character \(s.value) in the instructions")
        }
    }

    /// Apple's model can refuse a prompt that only names a sensitive topic, so the instructions name none,
    /// not even to forbid it (the checks keep that rule).
    func testInstructionsNameNoSensitiveTopic() {
        let text = (AppleNoteWording.instructions + AppleNoteWording.focusedInstructions).lowercased()
        let words = ["heart", "oxygen", "temperature", "stress", "stages", "body", "health", "wellness",
                     "doc" + "tor", "med" + "ic", "ill" + "ness", "symp" + "tom", "pain", "weight", "mood"]
        for word in words { XCTAssertFalse(text.contains(word), "the instructions name \(word)") }
    }

    func testInstructionsStartWithTheAppsRole() {
        XCTAssertTrue(AppleNoteWording.instructions.hasPrefix("You are the writing helper inside a personal sleep"))
        XCTAssertTrue(AppleNoteWording.focusedInstructions.hasPrefix("You are the writing helper inside a personal sleep"))
        XCTAssertEqual(AppleNoteWording.chosen, AppleNoteWording.focusedInstructions)
    }

    /// The model's context is a few thousand tokens on the smallest phones: instructions plus the longest
    /// payload must stay far below it (about four characters a token).
    func testInstructionsAndPayloadFitTheSmallestContext() {
        let longest = NoteFacts(dataStage: "settled", lastNight: "recorded", shortNight: true, nightLengthVsUsual: "shorter",
                                bedtimeVsUsual: "later", stepsYesterday: "recorded", stepsYesterdayVsUsual: "fewer",
                                bodySignals: false, suggestion: "usual_bedtime")
        let chars = max(AppleNoteWording.instructions.count, AppleNoteWording.focusedInstructions.count)
            + NoteWording.payload(longest).count
        XCTAssertLessThan(chars, 6_000)
    }

    func testAuthorLineNamesThePhone() {
        XCTAssertEqual(AppleNoteWording.authorLine, "Worded on this phone by Apple Intelligence")
    }

    /// The focused instructions name every label of the phrase table exactly, so the model can find each line.
    func testFocusedInstructionsNameEveryLabel() {
        for label in ["sleep length", "sleep times", "short night", "sleep length compared with usual",
                      "bedtime compared with usual", "steps yesterday", "steps compared with usual", "suggestion"] {
            XCTAssertTrue(AppleNoteWording.focusedInstructions.contains(label), label)
        }
    }

    /// A note built exactly as the focused instructions describe passes every check, for many sets of facts.
    func testTheFocusedRecipePassesEveryCheck() {
        func recipe(_ facts: NoteFacts) -> String {
            var phrase: [String: String] = [:]
            for line in NoteWording.phraseLines(facts) { phrase[line.label] = line.phrase }
            var first = "Your ring's sleep record last night was " + (phrase["sleep length"] ?? "")
            for label in ["sleep times", "short night", "sleep length compared with usual"] {
                if let p = phrase[label] { first += ", " + p }
            }
            var out = [first + "."]
            if let p = phrase["bedtime compared with usual"] { out.append("You went to bed " + p + ".") }
            if let p = phrase["steps yesterday"] {
                out.append("Yesterday you logged " + p + (phrase["steps compared with usual"].map { ", " + $0 } ?? "") + ".")
            }
            if let p = phrase["suggestion"] { out.append(p.prefix(1).uppercased() + p.dropFirst() + ".") }
            return out.joined(separator: " ")
        }
        var tried = 0
        for short in [false, true] {
            for length in [nil, "shorter", "longer", "about the same"] {
                for bed in [nil, "later", "earlier", "about the same"] {
                    for steps in [nil, "fewer", "more", "about the same"] {
                        for suggestion in ["none", "earlier_night", "usual_bedtime"] {
                            let facts = NoteFacts(dataStage: "settled", lastNight: "recorded", shortNight: short,
                                                  nightLengthVsUsual: length, bedtimeVsUsual: bed,
                                                  stepsYesterday: "recorded", stepsYesterdayVsUsual: steps,
                                                  bodySignals: false, suggestion: suggestion)
                            let reply = recipe(facts)
                            if case .failure(let f) = NoteWording.check(reply: reply, bundle: bundle(facts)) {
                                XCTFail("\(f.code): \(reply)")
                            }
                            tried += 1
                        }
                    }
                }
            }
        }
        XCTAssertEqual(tried, 384)
    }
}
