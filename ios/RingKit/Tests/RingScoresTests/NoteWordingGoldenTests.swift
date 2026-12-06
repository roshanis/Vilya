// RingScoresTests: the phone's morning note wording rules give what the Mac's do. Golden/note_wording.json
// is synthetic (made-up bundles and replies, and the reply fixtures of tests/test_note_checks.py) and
// was written by tools/make_note_wording_golden.py from note_facts.py, note_ai.py and note_prompt.txt.
// Every text must be equal scalar for scalar, and every reply must give the same reason code or the
// same final text.
import Foundation
import RingTime
import XCTest
@testable import RingScores

final class NoteWordingGoldenTests: XCTestCase {
    static let golden: GoldenJSON = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Golden").appendingPathComponent("note_wording.json")
        guard let data = try? Data(contentsOf: url), let json = try? GoldenJSON.parse(data) else { return .null }
        return json
    }()

    var golden: GoldenJSON { Self.golden }

    func same(_ a: String, _ b: String) -> Bool { a.unicodeScalars.elementsEqual(b.unicodeScalars) }

    // MARK: reading the golden's bundles

    func facts(_ j: GoldenJSON) -> NoteFacts {
        NoteFacts(dataStage: j["data_stage"].string ?? "?", lastNight: j["last_night"].string ?? "?",
                  shortNight: j["short_night"].bool, nightLengthVsUsual: j["night_length_vs_usual"].string,
                  bedtimeVsUsual: j["bedtime_vs_usual"].string, stepsYesterday: j["steps_yesterday"].string ?? "?",
                  stepsYesterdayVsUsual: j["steps_yesterday_vs_usual"].string,
                  bodySignals: j["body_signals"].bool ?? false, suggestion: j["suggestion"].string ?? "?")
    }

    func values(_ j: GoldenJSON) -> NoteValues {
        NoteValues(bedtime: j["bedtime"].string, wakeTime: j["wake_time"].string, nightLength: j["night_length"].string,
                   usualNightLength: j["usual_night_length"].string, usualBedtime: j["usual_bedtime"].string,
                   stepsYesterday: j["steps_yesterday"].string)
    }

    func local(_ j: GoldenJSON) -> NoteLocal {
        let b = j["body_inputs"]
        let inputs = b.isNull ? nil : NoteBodyInputs(restingHR: b["resting_hr"].double ?? .nan,
                                                     restingHRUsual: b["resting_hr_usual"].double ?? .nan,
                                                     tempNight: b["temp_night"].double ?? .nan,
                                                     tempNightUsual: b["temp_night_usual"].double ?? .nan)
        return NoteLocal(baselineNights: j["baseline_nights"].int ?? -1, nightsRecorded: j["nights_recorded"].int ?? -1,
                         nightsRecordedText: j["nights_recorded_text"].string ?? "?", bodyInputs: inputs)
    }

    func bundle(_ j: GoldenJSON) -> NoteBundle {
        let day = j["day"].string.flatMap { RingDay(iso: $0) } ?? NoteWording.selfTestDay
        let loc = j["local"].isNull ? NoteLocal(baselineNights: 0, nightsRecorded: 0, nightsRecordedText: "",
                                                bodyInputs: nil) : local(j["local"])
        return NoteBundle(day: day, facts: facts(j["facts"]), values: values(j["values"]), local: loc)
    }

    func entries() -> [GoldenJSON] {
        let list = golden["bundles"].array
        XCTAssertGreaterThan(list.count, 30, "golden file missing or empty")
        return list
    }

    // MARK: the tests

    func testGoldenIsSynthetic() {
        XCTAssertTrue(golden["about"].string?.hasPrefix("Synthetic data only") ?? false)
        XCTAssertEqual(entries().filter { $0["send"].bool == true }.count, 30)
    }

    func testPhraseTableMatchesPython() {
        let table = golden["phrase_table"].array
        XCTAssertEqual(table.count, NoteWording.phraseTable.count)
        for (row, j) in zip(NoteWording.phraseTable, table) {
            let parts = j.array
            XCTAssertEqual(row.label, parts[0].string)
            XCTAssertEqual(row.kind, parts[1].string)
            XCTAssertEqual(row.fact, parts[2].string)
            let phrases = parts[3].array
            XCTAssertEqual(row.phrases.count, phrases.count, row.label)
            for (p, q) in zip(row.phrases, phrases) {
                let pair = q.array
                let value: NoteWording.FactValue? = pair[0].bool.map { .flag($0) } ?? pair[0].string.map { .text($0) }
                XCTAssertEqual(p.value, value, row.label)
                XCTAssertTrue(same(p.phrase, pair[1].string ?? ""), row.label)
            }
        }
    }

    func testPayloadMatchesPythonForEveryCase() {
        var sent = 0
        for e in entries() {
            let name = e["name"].string ?? "?"
            let b = bundle(e["bundle"])
            let lines = NoteWording.phraseLines(b.facts).map { [$0.label, $0.phrase] }
            let expected = e["phrase_lines"].array.map { $0.array.compactMap(\.string) }
            XCTAssertEqual(lines, expected, name)
            let payload = NoteWording.payload(b.facts)
            XCTAssertTrue(same(payload, e["payload"].string ?? ""), name)
            XCTAssertEqual(NoteWording.checkPayload(payload), e["payload_ok"].bool, name)
            if e["send"].bool == true {
                sent += 1
                XCTAssertTrue(NoteWording.checkPayload(payload), name)
            }
        }
        XCTAssertEqual(sent, 30)
    }

    func testCheckPayloadAgreesWithPython() {
        let cases = golden["payload_checks"].array
        XCTAssertGreaterThanOrEqual(cases.count, 15)
        let names = Set(cases.compactMap { $0["name"].string })
        for needed in ["a digit", "1,001 characters", "a wrong order", "a repeated label", "no sleep length line",
                       "two final newlines"] {
            XCTAssertTrue(names.contains(needed), needed)
        }
        for c in cases {
            let text = c["text"].string ?? "", name = c["name"].string ?? "?"
            XCTAssertEqual(NoteWording.checkPayload(text), c["ok"].bool, name)
            XCTAssertEqual(NoteWording.payloadProblem(text), c["reason"].string, name)   // the first rule broken
        }
        let long = cases.first { $0["name"].string == "1,001 characters" }
        XCTAssertEqual(long?["text"].string?.unicodeScalars.count, 1001)
        XCTAssertEqual(long?["reason"].string, "payload too long")
    }

    func testInstructionsEqualPromptFile() {
        XCTAssertTrue(same(NoteWording.instructions, golden["instructions"].string ?? ""))
        XCTAssertTrue(NoteWording.instructions.hasSuffix("SKIP.\n"))
        XCTAssertTrue(same(NoteWording.header, golden["header"].string ?? ""))
        XCTAssertTrue(same(NoteWording.instruction, golden["instruction"].string ?? ""))
        XCTAssertEqual(NoteWording.payloadMax, golden["payload_max"].int)
        XCTAssertFalse(NoteWording.instructions.unicodeScalars.contains { $0.properties.numericType != nil })
    }

    func testReplyChecksAgreeWithPython() {
        let bundles = golden["reply_bundles"].array.map(bundle)
        let sources = golden["reply_sources"].array.compactMap(\.string)
        let replies = golden["replies"].array
        XCTAssertGreaterThan(replies.count, 6000)
        var codes = Set<String>()
        var accepted = 0
        var wrong: [String] = []
        for r in replies {
            guard let raw = r["raw"].string, let i = r["bundle"].int, i < bundles.count else {
                XCTFail("bad reply entry")
                continue
            }
            let source = r["source"].int.map { sources[$0] } ?? "?"
            let got = NoteWording.check(reply: raw, bundle: bundles[i])
            if let code = r["code"].string {
                codes.insert(code)
                if got != .failure(NoteCheckFailure(code: code)) { wrong.append("\(source): \(raw) -> \(got), Python \(code)") }
            } else if let final = r["final"].string {
                accepted += 1
                guard case .success(let a) = got, same(a.final, final), same(a.reply, raw) else {
                    wrong.append("\(source): \(raw) -> \(got), Python accepted")
                    continue
                }
            } else {
                XCTFail("reply without a verdict: \(source)")
            }
        }
        XCTAssertTrue(wrong.isEmpty, "\(wrong.count) replies differ from Python, first: \(wrong.prefix(5))")
        XCTAssertGreaterThan(accepted, 100)
        XCTAssertEqual(codes, ["declined", "check_layout", "check_charset", "check_length", "check_placeholder",
                               "check_phrase", "check_binding", "check_number", "check_meta", "check_medical",
                               "check_judgement", "check_advice", "check_feeling", "check_words", "check_final"])
    }

    /// The golden's py_spaces are the code points for which Python's str.isspace() is true; the
    /// generator checks that they are the ones Python's \s matches.
    func testPythonSpacesEqualPython() {
        let spaces = golden["py_spaces"].array.compactMap(\.int)
        XCTAssertFalse(spaces.isEmpty, "golden file missing py_spaces")
        XCTAssertEqual(NoteWording.pySpaces, Set(spaces.map { UInt32($0) }))
        XCTAssertEqual(NoteWording.pySpaces.count, spaces.count)
    }

    func testSelfTestBundleMatchesPython() {
        guard let e = entries().first(where: { $0["name"].string == "self-test" }) else {
            return XCTFail("no self-test bundle in the golden file")
        }
        let b = bundle(e["bundle"])
        XCTAssertTrue(e["bundle"]["day"].isNull)
        XCTAssertEqual(NoteWording.selfTestBundle.facts, b.facts)
        XCTAssertEqual(NoteWording.selfTestBundle.values, b.values)
        XCTAssertEqual(NoteWording.selfTestBundle.local, b.local)
        XCTAssertTrue(same(NoteWording.payload(NoteWording.selfTestBundle.facts), e["payload"].string ?? ""))
        XCTAssertTrue(NoteWording.checkPayload(NoteWording.payload(NoteWording.selfTestBundle.facts)))
    }

    func testCanonicalJSONIsStable() {
        for e in entries() {
            let name = e["name"].string ?? "?"
            let b = bundle(e["bundle"])
            XCTAssertTrue(same(NoteWording.factsJSON(b), e["facts_json"].string ?? ""), name)
            XCTAssertTrue(same(NoteWording.valuesJSON(b), e["values_json"].string ?? ""), name)
            let again = bundle(e["bundle"])
            XCTAssertEqual(b, again)
            XCTAssertEqual(NoteWording.factsJSON(b), NoteWording.factsJSON(again), name)
            XCTAssertEqual(NoteWording.valuesJSON(b), NoteWording.valuesJSON(again), name)
        }
    }

    /// Each of note_ai's regular expressions on its own: Python's re and NSRegularExpression agree on
    /// every input, matches and near misses alike.
    func testRegularExpressionsAgreeWithPython() {
        let rx = NoteWording.Rx.self
        let byName: [String: NoteWording.PyRe] = [
            "_SLEEP_BED_WORDS": rx.sleepBedWords, "_NIGHT_WORDS": rx.nightWords, "_RECORD_WORDS": rx.recordWords,
            "_LAST_NIGHT": rx.lastNight, "_YOU_WENT": rx.youWent, "_BARE_RECORD": rx.bareRecord,
            "_YESTERDAY": rx.yesterday, "_QUESTION_ORDER": rx.questionOrder, "_REPEATED_WORD": rx.repeatedWord,
            "_A_RING": rx.aRing, "_WORD_RE": rx.word, "_PLACEHOLDER_RE": rx.placeholder, "_ANY_BRACES_RE": rx.anyBraces,
            "_GLUED_PLACEHOLDER_RE": rx.gluedPlaceholder, "_NOT_WORD_RE": rx.notWord,
        ].merging(rx.residueChecks.map { ($0.code, $0.re) }, uniquingKeysWith: { a, _ in a })
        let groups = golden["regex_cases"].array
        XCTAssertEqual(groups.count, byName.count + 1)
        for g in groups {
            guard let name = g["name"].string, let kind = g["kind"].string else { XCTFail("bad regex entry"); continue }
            let cases = g["cases"].array
            XCTAssertTrue(cases.contains { $0.array[1] == .bool(true) || !$0.array[1].array.isEmpty }, "\(name): no match")
            XCTAssertTrue(cases.contains { $0.array[1] == .bool(false) || $0.array[1] == .array([]) },
                          "\(name): no near miss")
            if name == "_CHARSET_RE" {
                for c in cases { XCTAssertEqual(NoteWording.isCharset(c.array[0].string ?? ""), c.array[1].bool, name) }
                continue
            }
            guard let re = byName[name] else { XCTFail("no Swift pattern for \(name)"); continue }
            XCTAssertEqual(re.ignoresCase, g["ignore_case"].bool, name)
            for c in cases {
                let text = c.array[0].string ?? ""
                switch kind {
                case "search": XCTAssertEqual(re.search(text), c.array[1].bool, "\(name): \(text)")
                case "findall": XCTAssertEqual(re.findAll(text), c.array[1].array.compactMap(\.string), "\(name): \(text)")
                default: XCTFail("unknown kind \(kind)")
                }
            }
        }
    }
}
