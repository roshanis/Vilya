// RingScoresTests: the chaos loop for Ask Raavu's answer check (docs/CHAOS.md, rule C9). A seeded loop
// builds thousands of made-up "worded answers" from the facts' own words and numbers, the fixed word list,
// and, in some of them, one thing the check exists to stop: a word in another script or another alphabet,
// a health word, a number the facts do not hold, a number with another unit, a turned-round sentence or a
// symbol. Every answer with such a thing must fail; every answer without one must pass (otherwise the
// person never sees a worded answer). All data here is made up.
//
// CHAOS_ROUNDS and CHAOS_SEED (environment) run a longer or different loop, as in ChaosLoopTests.
import Foundation
@testable import RingScores
import XCTest

final class AskCheckChaosTests: XCTestCase {
    private var rounds: Int { (Int(ProcessInfo.processInfo.environment["CHAOS_ROUNDS"] ?? "") ?? 40) * 50 }
    private var seed: UInt64 { UInt64(ProcessInfo.processInfo.environment["CHAOS_SEED"] ?? "") ?? 20_261_218 }

    /// Facts as RingDiaryCore's AskRaavu words them (no-break spaces before units), one set per question.
    static let factSets: [[String]] = [
        ["Last week (Mon, 7 Dec to Sun, 13 Dec): 6 nights recorded.",
         "Average time asleep: 6\u{00A0}h\u{00A0}52\u{00A0}m, out of 7\u{00A0}h\u{00A0}40\u{00A0}m in bed.",
         "Average bedtime 23:05, average wake-up 07:14.",
         "Your usual over your other 21 nights of the last 30 days: 7\u{00A0}h\u{00A0}05\u{00A0}m asleep, so 13\u{00A0}m less sleep than usual."],
        ["Comparing the nights after days you tagged Alcohol with your other tagged days, over the last 30 days.",
         "Time in bed was shorter on the 8 nights after: 6\u{00A0}h\u{00A0}41\u{00A0}m, against 7\u{00A0}h\u{00A0}29\u{00A0}m on 17 other nights.",
         "Days differ for many reasons, so these nights do not show what a tag does."],
        ["Your bedtime moves around: it ranged from 22:10 to 01:35 over 24 nights, about 58 minutes either side of your average.",
         "Idea: pick one bedtime and keep within about 30 minutes of it for a week, weekends included, then ask again to compare."],
        // A month in another language (DashboardWording.longDay follows the phone's locale).
        ["Semaine dernière (lun. 7 déc. to dim. 13 déc.): 6 nights recorded.",
         "Average time asleep: 6\u{00A0}h\u{00A0}52\u{00A0}m, out of 7\u{00A0}h\u{00A0}40\u{00A0}m in bed."],
    ]

    /// What an answer must never bring in, by kind.
    enum Poison: String, CaseIterable {
        case otherScript, otherAlphabet, healthWord, newNumber, wrongUnit, negation, symbol
    }

    static let poisons: [Poison: [String]] = [
        // Whole words with no ASCII letter: "insomnia", "illness", "apnoea", "doctor", "fever".
        .otherScript: ["бессонница", "болезнь", "失眠", "病気", "अनिद्रा", "ഉറക്കമില്ലായ്മ", "απνοια", "طبيب", "열"],
        // Latin-looking words that are not ASCII: full-width letters, accents, look-alike letters.
        .otherAlphabet: ["ｉｎｓｏｍｎｉａ", "maladé", "dépression", "maladië", "ѕick", "fièvre"],
        .healthWord: ["insomnia", "apnea", "illness", "doctor", "disorder", "diagnosis", "fever"],
        .newNumber: ["9 h", "41 nights", "3 m", "12:30"],
        .wrongUnit: ["52 h", "6 m", "23 nights"],
        .negation: ["not", "never", "no"],
        // Pictures that say what words may not.
        .symbol: ["💊", "🚑", "⚠️", "🩺", "☠", "‼️", "⁉️", "#️⃣"],
    ]

    func test_chaosLoop_everyPoisonedAnswerFails_andEveryCleanOnePasses() {
        var rng = SeededGenerator(seed)
        var slipped: [String: [String]] = [:], refused: [String] = []
        var tally: [String: Int] = [:]
        for _ in 0..<rounds {
            let lines = Self.factSets[Int(rng.next() % UInt64(Self.factSets.count))]
            var parts = Self.cleanParts(lines: lines, rng: &rng)
            var poison: Poison?
            if rng.next() % 3 != 0 {
                let p = Poison.allCases[Int(rng.next() % UInt64(Poison.allCases.count))]
                let pool = Self.poisons[p]!
                let item = pool[Int(rng.next() % UInt64(pool.count))]
                parts.insert(item, at: Int(rng.next() % UInt64(parts.count + 1)))
                poison = p
            }
            let reply = parts.joined(separator: " ") + "."
            tally[poison?.rawValue ?? "clean", default: 0] += 1
            let result = AskCheck.check(reply, lines: lines)
            if let poison {
                if case .success = result { slipped[poison.rawValue, default: []].append(reply) }
            } else if case .failure(let f) = result {
                refused.append("\(f): \(reply)")
            }
        }
        for (kind, replies) in slipped.sorted(by: { $0.key < $1.key }) {
            XCTFail("\(replies.count) answers with \(kind) passed the check, e.g. \(replies.prefix(2))")
        }
        XCTAssertTrue(refused.isEmpty, "\(refused.count) clean answers were refused, e.g. \(refused.prefix(3))")
        print("ask check chaos: \(rounds) answers, seed \(seed), \(tally.sorted { $0.key < $1.key })")
    }

    /// Finding 3 (docs/CHAOS.md): a word with no ASCII letter in it passed, because the check read only
    /// ASCII letters as words. A typed question in Malayalam, Hindi or Russian could get an answer in that
    /// language that brings in any health word or turns the facts round.
    func test_finding3_aWordInAnotherScriptFails() {
        let lines = Self.factSets[0]
        for reply in ["Last week you slept 6 h 52 m. бессонница.", "6 nights recorded: 失眠.",
                      "Average time asleep: 6 h 52 m ഉറക്കമില്ലായ്മ.", "6 nights recorded, ｉｎｓｏｍｎｉａ.",
                      "6 nights recorded, fièvre.", "6 nights recorded 💊."] {
            XCTAssertEqual(AskCheck.check(reply, lines: lines), .failure(.newWord), reply)
        }
        // Punctuation drawn as an emoji (Codex's review): "‼️", "⁉️" and "#️⃣" are pictures too.
        let six = ["6 nights recorded."]
        for picture in ["‼️", "⁉️", "#️⃣"] {
            XCTAssertEqual(AskCheck.check("6 nights recorded" + picture, lines: six), .failure(.newWord), picture)
        }
        // Ordinary punctuation outside ASCII still passes: a curly apostrophe, a dash, an ellipsis, quotes.
        let plain = "You’re at 6 nights recorded – “6 nights recorded”…"
        XCTAssertEqual(AskCheck.check(plain, lines: six), .success(plain))
        // A word in another alphabet that the facts hold (a month in the phone's own language) still passes.
        let french = Self.factSets[3]
        XCTAssertEqual(AskCheck.check("Semaine dernière: 6 nights recorded, from 7 déc. to 13 déc.", lines: french),
                       .success("Semaine dernière: 6 nights recorded, from 7 déc. to 13 déc."))
    }

    // MARK: building answers

    /// A clean answer: whole fact sentences, single fact words and list words, and fact numbers each with
    /// its own unit (or a full stop after a number that has none), in random order.
    static func cleanParts(lines: [String], rng: inout SeededGenerator) -> [String] {
        let factWords = lines.flatMap(AskCheck.words).filter { !AskCheck.negations.contains($0) }
        let listWords = AskCheck.allowedWords.subtracting(AskCheck.negations).sorted()
        let quantities = lines.flatMap(AskCheck.quantities)
        var parts: [String] = []
        let count = 3 + Int(rng.next() % 6)
        for _ in 0..<count {
            switch rng.next() % 5 {
            case 0:
                let sentences = lines.flatMap { $0.split(separator: ".").map(String.init) }
                    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                // A sentence whose last word is a bare number's would give that number the next part's unit.
                if let s = sentences.randomElement(using: &rng) { parts.append(s + ".") }
            case 1:
                if let w = factWords.randomElement(using: &rng) { parts.append(w) }
            case 2, 3:
                if let w = listWords.randomElement(using: &rng),
                   AskCheck.unitNames[w] == nil, !AskCheck.months.contains(w) { parts.append(w) }
            default:
                if let q = quantities.filter({ $0.unit != "date" }).randomElement(using: &rng) { parts.append(spoken(q)) }
            }
        }
        // Fact numbers need at least one number in the answer.
        // Within the longest answer shown.
        while parts.joined(separator: " ").count > 600 { parts.removeFirst() }
        if let q = quantities.first(where: { $0.unit != "date" }), !parts.contains(where: { $0.contains(where: \.isNumber) }) {
            parts.append(spoken(q))
        }
        return parts
    }

    /// A fact number with its unit as an answer would say it ("6 nights", "52 m"), or with a full stop after
    /// it when it has none ("23:5." for 23:05), so the next part's unit word is never read as its unit.
    static func spoken(_ q: (number: String, unit: String?)) -> String {
        guard let unit = q.unit else { return q.number + "." }
        return q.number + " " + (unit == "night" ? "nights" : unit == "day" ? "days" : unit)
    }
}

/// splitmix64, so a failure replays from its seed (the same generator as the sync chaos loop's).
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
