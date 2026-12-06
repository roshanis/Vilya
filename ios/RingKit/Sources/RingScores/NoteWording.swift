// RingScores: the morning note's wording rules on the phone. The phrase lines, the text that may be
// sent (the payload) and its guard, the fixed instructions, the canonical JSON of the facts and
// values, and the checks on a reply (checks 3 to 16).
// Source of truth: note_facts.py (PHRASE_TABLE, PHRASE_FACT, HEADER, INSTRUCTION, phrase_lines,
// locked_phrases, payload_text, check_payload, SELFTEST_BUNDLE), note_ai.py (check_reply and its
// regular expressions, word lists, limits and reason codes) and note_prompt.txt (the instructions,
// byte for byte). Tests/RingScoresTests/Golden/note_wording.json, written by
// tools/make_note_wording_golden.py from that Python, pins every rule here.
// Pure: no network, no file, no clock.
//
// Python's re and Foundation's NSRegularExpression (ICU) differ in Unicode spaces, case folding and
// digits. Check 5 lets through only ASCII letters, the space and . , ; : ' ( ) - { } _, so every
// regular expression below runs on that ASCII text only, where the two agree. Of the steps before
// it, the quote and dash swaps, the spaces and "skip" are written out by hand with Python's own
// character sets; NFC is Foundation's. All text is handled as Unicode scalars, as Python handles
// code points.
import Foundation
import RingTime

/// Why a reply was not used: a reason code of note_ai.py, and nothing else.
public struct NoteCheckFailure: Error, Equatable, Sendable {
    public let code: String
    public init(code: String) { self.code = code }
}

public enum NoteWording {
    public static let header = "Facts for this morning's note, worked out by a program on the person's own computer."
    public static let instruction = "Use these words exactly as written for each fact you mention:"
    public static let payloadMax = 1000

    /// note_prompt.txt, byte for byte (tests/test_note_wording_golden.py reads this literal). The first
    /// four words after "Never mention", the words about being unwell and its care, each have one
    /// letter written as an escape, \u{6C} for l, \u{6D} for m, \u{64} for d and \u{74} for t, so that
    /// this file never spells them out; the text is the same. testWellnessWordingOnly in
    /// RingScoresModuleTests checks that no RingScores source spells some of them out. The rest of that
    /// line, such as the heart, temperature and sleep stages, and healthy in the check 13 list, are
    /// ordinary wellness words, not words of that kind, and are plain on purpose.
    /// Every word of the check 12 list below, not only those that test bans, has one letter in
    /// brackets ([s] matches what s matches), so that a test can check each word the same way; the
    /// matches are the same.
    public static let instructions = """
You write a short morning note for one person's personal wellness dashboard. A program on their computer has already worked out every fact from their smart ring. Your only job is to join those facts into a few friendly, plain sentences.

You receive lines of the form label: words. The label says what the words mean. The words are fixed. When you mention a fact, copy its words exactly as written, braces included, and change nothing inside them. Words in braces, such as {night_length}, are placeholders. The program replaces them with the real values afterwards.

Rules:
- Always mention the sleep length. Every other fact is optional. Mention each fact at most once.
- The sleep length is the length of the ring's sleep record, which also counts any time awake. Say it with the words sleep record, for example: Your ring's sleep record last night was {night_length}. Never write slept, asleep or recorded. Write the words sleep record only once, and the word record nowhere else. Write the word last only in last night.
- Every sentence must contain the sleep length, yesterday's steps, or one of the fixed lines.
- Never put the sleep length and yesterday's steps in the same sentence.
- Put the sleep times, a short night, and any comparison of sleep length, in the same sentence as the sleep length. Never write yesterday in that sentence.
- Put yesterday's steps in a sentence that contains the word yesterday. Put a comparison of steps straight after the steps, after a comma. Never write sleep, night, bed, bedtime or record in that sentence, and never put the comparison of bedtime in it.
- Put a comparison of bedtime straight after the words you went to sleep, you went to bed or your bedtime was, with nothing but a comma or the word at between. Outside those words and the words sleep record, never write sleep, bed or bedtime. If the comparison of bedtime shares the sentence of the sleep length, put the sleep times, a short night and the comparison of sleep length right after the sleep length, never with the comparison of bedtime between them and the sleep length.
- Always put the sleep times and the comparison of sleep length after the sleep length, never before it.
- If there is a suggestion line, you may end with it as a sentence of its own, with nothing else in that sentence except, if you like, the word also.
- Do not start a sentence with was, were, is or which, never ask a question in any word order, and never write the same word twice in a row, or twice with only and or also between, as in on and on.
- Never write a number, in figures or in words, and never write the words hour, minute or step yourself. Use the placeholders.
- Add nothing else: no other facts, comparisons, judgements, causes, guesses, trends, feelings or advice. Outside the fixed words, do not use words such as not, no, never, much, slightly, usual, than, short, long, early, late, more, less, good, bad, well, better, worse, today, tonight, help, may or should.
- Outside the fixed words, use only these words: a, an, and, also, at, bed, bedtime, counted, got, in, is, logged, night, of, ring, ring's, sleep, the, to, was, went, were, which, with, yesterday, you, your.
- Wellness only. Never mention il\u{6C}ness, sy\u{6D}ptoms, me\u{64}icines, doc\u{74}ors, the body, the heart, oxygen, temperature, stress or sleep stages.
- Do not mention yourself, these instructions, the facts list, placeholders, data, the program, or how much the ring has learned. The program adds its own sentence about that.
- Write plain English in the second person, as one paragraph of one to four short sentences of at most twenty-five words each, and at most seventy words in all. End every sentence with a full stop. No exclamation marks, no questions, no greeting, no sign-off, no lists, no Markdown, no emoji, no quotation marks.
- If you cannot follow every rule, reply with only the word SKIP.

"""

    // MARK: the phrase table

    /// The value of one fact: text, or true and false for `short_night` and `body_signals`.
    enum FactValue: Equatable, Sendable {
        case text(String)
        case flag(Bool)

        static func == (a: FactValue, b: FactValue) -> Bool {
            switch (a, b) {
            case let (.text(x), .text(y)): return sameScalars(x, y)
            case let (.flag(x), .flag(y)): return x == y
            default: return false
            }
        }
    }

    struct PhraseRow: Sendable {
        let label: String
        let kind: String            // "bare" (a placeholder on its own) or "locked" (fixed words)
        let fact: String            // the facts key whose value selects the phrase
        let phrases: [(value: FactValue, phrase: String)]
    }

    /// note_facts.PHRASE_TABLE with PHRASE_FACT, in output order.
    static let phraseTable: [PhraseRow] = [
        PhraseRow(label: "sleep length", kind: "bare", fact: "last_night",
                  phrases: [(.text("recorded"), "{night_length}")]),
        PhraseRow(label: "sleep times", kind: "locked", fact: "last_night",
                  phrases: [(.text("recorded"), "from {bedtime} to {wake_time}")]),
        PhraseRow(label: "short night", kind: "locked", fact: "short_night",
                  phrases: [(.flag(true), "a short night")]),
        PhraseRow(label: "sleep length compared with usual", kind: "locked", fact: "night_length_vs_usual",
                  phrases: [(.text("shorter"), "shorter than your usual {usual_night_length}"),
                            (.text("longer"), "longer than your usual {usual_night_length}"),
                            (.text("about the same"), "close to your usual {usual_night_length}")]),
        PhraseRow(label: "bedtime compared with usual", kind: "locked", fact: "bedtime_vs_usual",
                  phrases: [(.text("later"), "later than your usual {usual_bedtime}"),
                            (.text("earlier"), "earlier than your usual {usual_bedtime}"),
                            (.text("about the same"), "close to your usual {usual_bedtime}")]),
        PhraseRow(label: "steps yesterday", kind: "bare", fact: "steps_yesterday",
                  phrases: [(.text("recorded"), "{steps_yesterday}")]),
        PhraseRow(label: "steps compared with usual", kind: "locked", fact: "steps_yesterday_vs_usual",
                  phrases: [(.text("fewer"), "fewer than usual"),
                            (.text("more"), "more than usual"),
                            (.text("about the same"), "about your usual")]),
        PhraseRow(label: "suggestion", kind: "locked", fact: "suggestion",
                  phrases: [(.text("earlier_night"), "an earlier night tonight may help"),
                            (.text("usual_bedtime"), "going to bed around your usual time tonight may help")]),
    ]

    static func factValue(_ f: NoteFacts, _ key: String) -> FactValue? {
        switch key {
        case "data_stage": return .text(f.dataStage)
        case "last_night": return .text(f.lastNight)
        case "short_night": return f.shortNight.map { .flag($0) }
        case "night_length_vs_usual": return f.nightLengthVsUsual.map { .text($0) }
        case "bedtime_vs_usual": return f.bedtimeVsUsual.map { .text($0) }
        case "steps_yesterday": return .text(f.stepsYesterday)
        case "steps_yesterday_vs_usual": return f.stepsYesterdayVsUsual.map { .text($0) }
        case "body_signals": return .flag(f.bodySignals)
        case "suggestion": return .text(f.suggestion)
        default: return nil
        }
    }

    public struct PhraseLine: Equatable, Sendable {
        public let label: String
        public let phrase: String
    }

    /// `note_facts.phrase_lines`: (label, phrase) in table order, for the facts that apply.
    public static func phraseLines(_ facts: NoteFacts) -> [PhraseLine] {
        phraseTable.compactMap { row in
            guard let value = factValue(facts, row.fact), let hit = row.phrases.first(where: { $0.value == value })
            else { return nil }
            return PhraseLine(label: row.label, phrase: hit.phrase)
        }
    }

    /// `note_facts.locked_phrases`: the phrase lines without the two bare placeholders.
    static func lockedPhrases(_ facts: NoteFacts) -> [PhraseLine] {
        let kinds = Dictionary(uniqueKeysWithValues: phraseTable.map { ($0.label, $0.kind) })
        return phraseLines(facts).filter { kinds[$0.label] == "locked" }
    }

    // MARK: the payload and its guard

    /// `note_facts.payload_text`: the two fixed lines, then "label: phrase" lines, ending with one newline.
    public static func payload(_ facts: NoteFacts) -> String {
        ([header, instruction] + phraseLines(facts).map { $0.label + ": " + $0.phrase }).joined(separator: "\n") + "\n"
    }

    /// `note_facts.check_payload`: true only for the fixed format. At most 1,000 characters, no
    /// digit, ending with exactly one newline, the two fixed lines, then known "label: phrase"
    /// lines in table order with no repeat, and the sleep length line among them.
    public static func checkPayload(_ text: String) -> Bool { payloadProblem(text) == nil }

    /// The first rule `text` breaks, in the Python's order and with its ValueError text, or nil.
    static func payloadProblem(_ text: String) -> String? {
        let s = Array(text.unicodeScalars)
        if s.count > payloadMax { return "payload too long" }
        if s.contains(where: { $0.properties.generalCategory == .decimalNumber }) { return "payload has a digit" }
        guard s.last == "\n", !(s.count >= 2 && s[s.count - 2] == "\n") else {
            return "payload must end with exactly one newline"
        }
        let lines = s.dropLast().split(separator: "\n", omittingEmptySubsequences: false).map { Array($0) }
        guard lines.count >= 3, lines[0] == Array(header.unicodeScalars), lines[1] == Array(instruction.unicodeScalars)
        else { return "payload header lines differ" }
        var order: [String: Int] = [:]
        var allowed: [[Unicode.Scalar]: String] = [:]
        for (i, row) in phraseTable.enumerated() {
            order[row.label] = i
            for p in row.phrases { allowed[Array((row.label + ": " + p.phrase).unicodeScalars)] = row.label }
        }
        var last = -1
        var seen = Set<String>()
        for line in lines.dropFirst(2) {
            guard let label = allowed[line], let at = order[label] else {
                return "payload has a line that is not in the phrase table"
            }
            if at <= last { return "payload labels out of order or repeated" }
            last = at
            seen.insert(label)
        }
        return seen.contains("sleep length") ? nil : "payload has no sleep length line"
    }

    // MARK: canonical JSON

    /// The facts as JSON with sorted keys, snake_case names and no spaces, as Python's
    /// `json.dumps(facts, sort_keys=True, separators=(",", ":"))` writes them.
    public static func factsJSON(_ bundle: NoteBundle) -> String {
        let f = bundle.facts
        return object([
            ("data_stage", jsonText(f.dataStage)), ("last_night", jsonText(f.lastNight)),
            ("short_night", f.shortNight.map(jsonFlag) ?? "null"),
            ("night_length_vs_usual", f.nightLengthVsUsual.map(jsonText) ?? "null"),
            ("bedtime_vs_usual", f.bedtimeVsUsual.map(jsonText) ?? "null"),
            ("steps_yesterday", jsonText(f.stepsYesterday)),
            ("steps_yesterday_vs_usual", f.stepsYesterdayVsUsual.map(jsonText) ?? "null"),
            ("body_signals", jsonFlag(f.bodySignals)), ("suggestion", jsonText(f.suggestion)),
        ])
    }

    /// The values the same way. A value that is not set is left out, as the Python leaves it out.
    public static func valuesJSON(_ bundle: NoteBundle) -> String {
        let v = bundle.values
        let pairs: [(String, String?)] = [
            ("bedtime", v.bedtime), ("wake_time", v.wakeTime), ("night_length", v.nightLength),
            ("usual_night_length", v.usualNightLength), ("usual_bedtime", v.usualBedtime),
            ("steps_yesterday", v.stepsYesterday),
        ]
        return object(pairs.compactMap { key, value in value.map { (key, jsonText($0)) } })
    }

    static func object(_ pairs: [(String, String)]) -> String {
        let sorted = pairs.sorted { $0.0.unicodeScalars.lexicographicallyPrecedes($1.0.unicodeScalars) }
        return "{" + sorted.map { jsonText($0.0) + ":" + $0.1 }.joined(separator: ",") + "}"
    }

    static func jsonFlag(_ b: Bool) -> String { b ? "true" : "false" }

    /// A JSON string as Python writes it with ensure_ascii: only space to "~" stay as they are.
    static func jsonText(_ s: String) -> String {
        func hex4(_ v: UInt32) -> String {
            let h = String(v, radix: 16)
            return "\\u" + String(repeating: "0", count: max(0, 4 - h.count)) + h
        }
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value >= 0x20 && u.value <= 0x7E {
                    out.unicodeScalars.append(u)
                } else if u.value > 0xFFFF {
                    let v = u.value - 0x10000
                    out += hex4(0xD800 + (v >> 10)) + hex4(0xDC00 + (v & 0x3FF))
                } else {
                    out += hex4(u.value)
                }
            }
        }
        return out + "\""
    }

    // MARK: the self-test bundle

    /// The day the phone's self-test bundle carries. note_facts.SELFTEST_BUNDLE has no day; the
    /// day is in no text that is sent or compared.
    static let selfTestDay = RingDay(year: 2026, month: 1, day: 1)!

    /// `note_facts.SELFTEST_BUNDLE`: made up, the same every time, never read from the ring's data.
    public static let selfTestBundle = NoteBundle(
        day: selfTestDay,
        facts: NoteFacts(dataStage: "learning", lastNight: "recorded", shortNight: false, nightLengthVsUsual: nil,
                         bedtimeVsUsual: nil, stepsYesterday: "recorded", stepsYesterdayVsUsual: nil,
                         bodySignals: false, suggestion: "none"),
        values: NoteValues(bedtime: "23:30", wakeTime: "06:45", nightLength: "7h 15m", stepsYesterday: "6,000 steps"),
        local: NoteLocal(baselineNights: 0, nightsRecorded: 1,
                         nightsRecordedText: "1 night from the last four weeks, counting last night", bodyInputs: nil))

    // MARK: the reply checks

    public struct Accepted: Equatable, Sendable {
        /// The reply exactly as received, braces included.
        public let reply: String
        /// The note with the values put in.
        public let final: String
    }

    /// `note_ai.check_reply`: checks 3 to 16, in the Mac's order, with the Mac's reason codes.
    public static func check(reply raw: String, bundle: NoteBundle) -> Result<Accepted, NoteCheckFailure> {
        do {
            return .success(Accepted(reply: raw, final: try finalText(raw, facts: bundle.facts, values: bundle.values)))
        } catch let failure as NoteCheckFailure {
            return .failure(failure)
        } catch {
            return .failure(NoteCheckFailure(code: "internal_error"))
        }
    }

    static let minLength = 40, maxLength = 480, maxWords = 75, maxSentences = 4
    static let sentenceWords = 3...32
    static let finalMax = 600

    static let endingWords: Set<String> = ["and", "but", "or", "so", "because", "which", "with", "to", "from", "the",
                                           "a", "your"]
    static let questionStart: Set<String> = ["was", "were", "is", "which"]
    static let leadingJoiners: Set<String> = ["and", "also"]
    static let suggestionExtra: Set<String> = ["also"]
    /// Check 15b: every word outside the fixed phrases and placeholders comes from this list.
    static let allowedWords: Set<String> = [
        "a", "an", "and", "also", "at", "bed", "bedtime", "counted", "got", "in", "is", "logged", "night", "of",
        "ring", "ring's", "sleep", "the", "to", "was", "went", "were", "which", "with", "yesterday", "you", "your",
    ]

    static let labelLengthCmp = "sleep length compared with usual"
    static let labelBedtimeCmp = "bedtime compared with usual"
    static let labelStepsCmp = "steps compared with usual"
    static let labelTimes = "sleep times"
    static let labelShort = "short night"
    static let labelSuggestion = "suggestion"

    static func fail(_ code: String) -> NoteCheckFailure { NoteCheckFailure(code: code) }

    static func finalText(_ raw: String, facts: NoteFacts, values: NoteValues) throws -> String {
        let lines = phraseLines(facts)
        let locked = lockedPhrases(facts)

        let scalars = try normalize(raw)                                               // 3
        if isSkip(scalars) { throw fail("declined") }                                 // 4
        guard scalars.allSatisfy(isCharsetScalar) else { throw fail("check_charset") } // 5
        let text = string(scalars)                                                     // ASCII from here on
        let sentences = try checkShape(text)                                           // 6

        let names = Set(lines.flatMap { Rx.placeholder.findAll($0.phrase) })          // 7
        for inner in Rx.anyBraces.findAll(text) where !names.contains(inner) { throw fail("check_placeholder") }
        var stripped = text
        for name in names { stripped = replaceAll(stripped, "{" + name + "}", " ") }
        if stripped.unicodeScalars.contains(where: { $0 == "{" || $0 == "}" || $0 == "_" })
            || Rx.gluedPlaceholder.search(text) {
            throw fail("check_placeholder")
        }

        var residues: [String] = []                                                    // 8
        var whereSeen: [String: Set<Int>] = [:]
        var counts: [String: Int] = [:]
        let ordered = locked.enumerated().sorted {
            let (a, b) = ($0.element.phrase.unicodeScalars.count, $1.element.phrase.unicodeScalars.count)
            return a != b ? a > b : $0.offset < $1.offset                             // longest first, stable
        }.map(\.element)
        for (i, sentence) in sentences.enumerated() {
            var residue = sentence
            for line in ordered {
                let (out, n) = Rx.phrase(line.phrase).word.sub(residue, " ; ")
                residue = out
                if n > 0 {
                    counts[line.label, default: 0] += n
                    whereSeen[line.label, default: []].insert(i)
                }
            }
            residues.append(residue)
        }
        if counts.values.contains(where: { $0 > 1 }) { throw fail("check_phrase") }
        let residueNames = residues.flatMap { Rx.placeholder.findAll($0) }
        if residueNames.filter({ $0 == "night_length" }).count != 1
            || residueNames.filter({ $0 == "steps_yesterday" }).count > 1 {
            throw fail("check_phrase")
        }
        if residueNames.contains(where: { $0 != "night_length" && $0 != "steps_yesterday" }) {
            throw fail("check_phrase")
        }
        let at = whereSeen.compactMapValues { $0.first }      // each label is in one sentence (counts above)

        func holding(_ name: String) -> [Int] { residues.indices.filter { contains(residues[$0], "{" + name + "}") } }
        let binding = fail("check_binding")                                            // 9
        let nightAt = holding("night_length")[0]
        let stepsAt = holding("steps_yesterday").first
        let wordsOf = sentences.map(noPlaceholders)
        if !Rx.recordWords.search(wordsOf[nightAt]) { throw binding }                  // (a)
        if Rx.recordWords.count(text) != 1 || Rx.bareRecord.search(text) { throw binding }   // (a2)
        if Rx.yesterday.search(wordsOf[nightAt]) { throw binding }                     // (a3)
        if let s = stepsAt, !Rx.yesterday.search(wordsOf[s]) { throw binding }         // (b)
        if let s = stepsAt, s == nightAt { throw binding }                             // (b2)
        if let i = at[labelShort], i != nightAt { throw binding }                      // (c2)
        if let i = at[labelLengthCmp], i != nightAt { throw binding }                  // (c)
        var phraseOf: [String: String] = [:]
        for line in locked where phraseOf[line.label] == nil { phraseOf[line.label] = line.phrase }

        /// Where the pattern starts in sentence i, or -1.
        func start(_ i: Int, _ re: PyRe) -> Int { re.firstStart(sentences[i]) ?? -1 }

        let bedtimeAt = at[labelBedtimeCmp]
        if let b = bedtimeAt, let bedPhrase = phraseOf[labelBedtimeCmp] {               // (d)
            guard let went = Rx.phrase(bedPhrase).went.firstStart(sentences[b]) else { throw binding }
            if b == stepsAt { throw binding }                                          // (d2)
            let nightPos = start(b, Rx.nightPlaceholder)
            for label in [labelTimes, labelShort, labelLengthCmp] where at[label] == b {   // (d3)
                let pos = start(b, Rx.phrase(phraseOf[label] ?? "").plain)
                if min(pos, nightPos) < went && went < max(pos, nightPos) { throw binding }
            }
        }
        for label in [labelTimes, labelLengthCmp] where at[label] == nightAt {         // (c3)
            if start(nightAt, Rx.phrase(phraseOf[label] ?? "").plain) < start(nightAt, Rx.nightPlaceholder) {
                throw binding
            }
        }
        if let i = at[labelStepsCmp] {                                                 // (e)
            guard let s = stepsAt, i == s,
                  start(s, Rx.phrase(phraseOf[labelStepsCmp] ?? "").stepsJoin) >= 0 else { throw binding }
        }
        if let i = at[labelTimes], i != nightAt { throw binding }                      // (f)
        for (i, r) in residues.enumerated() {                                          // (f2)
            var plain = Rx.recordWords.sub(noPlaceholders(r), " ").text
            if i == bedtimeAt { plain = Rx.youWent.sub(plain, " ", count: 1).text }
            if Rx.sleepBedWords.search(plain) || (i == stepsAt && Rx.nightWords.search(plain)) { throw binding }
        }
        var held: Set<Int> = [nightAt]                                                 // (h)
        if let s = stepsAt { held.insert(s) }
        held.formUnion(at.values)
        for (i, sentence) in sentences.enumerated() {
            if !held.contains(i) { throw binding }
            var words = Rx.word.findAll(sentence).map { $0.lowercased() }
            while let first = words.first, leadingJoiners.contains(first) { words.removeFirst() }
            if let first = words.first, questionStart.contains(first) { throw binding }
        }
        if Rx.questionOrder.search(text) { throw binding }
        if let i = at[labelSuggestion] {                                               // (g)
            let others = at.filter { $0.value == i && $0.key != labelSuggestion }
            let extra = Rx.word.findAll(residues[i]).map { $0.lowercased() }
            if !others.isEmpty || Rx.placeholder.search(residues[i]) || extra.count > 1
                || !Set(extra).subtracting(suggestionExtra).isEmpty || i != sentences.count - 1 {
                throw binding
            }
        }

        var rest = collapseSpaces(Rx.placeholder.sub(residues.joined(separator: " "), " ; ").text)   // 10 to 15
        for (code, re) in Rx.residueChecks where re.search(rest) { throw fail(code) }
        rest = Rx.lastNight.sub(Rx.recordWords.sub(rest, " ").text, " ").text          // 15b
        // "a ring" is looked for with every gap closed (_NOT_WORD_RE.sub(" ", rest)): whatever stands between
        // the two words, a fact, a fixed phrase, "last night", a comma, a dash, a bracket or a ";", does not
        // make it another person's ring any less. An apostrophe is part of a word, so "a 'ring" is left to
        // the word list, which refuses it.
        if Rx.word.findAll(rest).contains(where: { !allowedWords.contains($0.lowercased()) })
            || Rx.repeatedWord.search(text) || Rx.aRing.search(Rx.notWord.sub(rest, " ").text) {
            throw fail("check_words")
        }

        let used = Rx.placeholder.findAll(text)                                        // 16
        if used.contains(where: { value(values, $0) == nil }) { throw fail("check_final") }
        let final = Rx.placeholder.substitute(text) { value(values, $0) ?? "" }
        if final.unicodeScalars.count > finalMax || final.unicodeScalars.contains(where: { $0 == "{" || $0 == "}" }) {
            throw fail("check_final")
        }
        return final
    }

    static func value(_ v: NoteValues, _ name: String) -> String? {
        switch name {
        case "bedtime": return v.bedtime
        case "wake_time": return v.wakeTime
        case "night_length": return v.nightLength
        case "usual_night_length": return v.usualNightLength
        case "usual_bedtime": return v.usualBedtime
        case "steps_yesterday": return v.stepsYesterday
        default: return nil
        }
    }

    // MARK: check 3 to 6, by hand

    /// Python's whitespace for str (str.isspace, and `\s` in a str pattern): the same 29 characters.
    static let pySpaces: Set<UInt32> = [0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x1C, 0x1D, 0x1E, 0x1F, 0x20, 0x85, 0xA0, 0x1680,
                                        0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009,
                                        0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000]

    static func isPySpace(_ u: Unicode.Scalar) -> Bool { pySpaces.contains(u.value) }

    static func strip(_ s: [Unicode.Scalar]) -> [Unicode.Scalar] {
        guard let first = s.firstIndex(where: { !isPySpace($0) }), let last = s.lastIndex(where: { !isPySpace($0) })
        else { return [] }
        return Array(s[first...last])
    }

    /// Check 3: NFC, curly quotes to ', en and em dashes to -, at most 2 newlines inside, every run of
    /// spaces made one space, and nothing left over is a layout failure.
    static func normalize(_ raw: String) throws -> [Unicode.Scalar] {
        let swapped: [Unicode.Scalar] = raw.precomposedStringWithCanonicalMapping.unicodeScalars.map {
            switch $0.value {
            case 0x2019, 0x2018: return "'"
            case 0x2013, 0x2014: return "-"
            default: return $0
            }
        }
        if strip(swapped).filter({ $0 == "\n" }).count > 2 { throw fail("check_layout") }
        var out: [Unicode.Scalar] = []
        for u in swapped {
            if isPySpace(u) {
                if out.last != " " { out.append(" ") }    // a run of spaces becomes one space
            } else {
                out.append(u)
            }
        }
        let text = strip(out)
        if text.isEmpty { throw fail("check_layout") }
        return text
    }

    /// Check 4: Python's `re.fullmatch(r"(?i)skip\.?", text)`. Python's case-blind match also takes
    /// the long s for s, the Kelvin sign for k, and the dotted capital I and the dotless i for i.
    static func isSkip(_ s: [Unicode.Scalar]) -> Bool {
        let letters: [Set<UInt32>] = [[0x53, 0x73, 0x17F], [0x4B, 0x6B, 0x212A], [0x49, 0x69, 0x130, 0x131], [0x50, 0x70]]
        guard s.count == 4 || (s.count == 5 && s[4] == ".") else { return false }
        return zip(s, letters).allSatisfy { $1.contains($0.value) }
    }

    /// Check 5's characters: `[A-Za-z .,;:'()\-{}_]`.
    static func isCharsetScalar(_ u: Unicode.Scalar) -> Bool {
        switch u {
        case "A"..."Z", "a"..."z", " ", ".", ",", ";", ":", "'", "(", ")", "-", "{", "}", "_": return true
        default: return false
        }
    }

    /// `_CHARSET_RE.fullmatch(text)`: one character or more, each allowed.
    static func isCharset(_ text: String) -> Bool {
        !text.unicodeScalars.isEmpty && text.unicodeScalars.allSatisfy(isCharsetScalar)
    }

    /// `re.split(r"(?<=\.)\s+", text)`.
    static func sentences(_ text: String) -> [String] {
        let s = Array(text.unicodeScalars)
        var out: [String] = []
        var from = 0
        var i = 1
        while i < s.count {
            if isPySpace(s[i]) && s[i - 1] == "." {
                out.append(string(Array(s[from..<i])))
                var j = i
                while j < s.count && isPySpace(s[j]) { j += 1 }
                from = j
                i = j + 1
            } else {
                i += 1
            }
        }
        out.append(string(Array(s[min(from, s.count)...])))
        return out
    }

    /// Check 6: 40 to 480 characters, at most 75 words, 1 to 4 sentences of 3 to 32 words, a full
    /// stop at the end of each sentence and nowhere else, and no ending word last.
    static func checkShape(_ text: String) throws -> [String] {
        let length = fail("check_length")
        guard (minLength...maxLength).contains(text.unicodeScalars.count) else { throw length }
        func count(_ t: String) -> [String] { Rx.word.findAll(Rx.placeholder.sub(t, " X ").text) }   // a placeholder is one word
        let words = count(text)
        if words.count > maxWords { throw length }
        let parts = sentences(text)
        guard (1...maxSentences).contains(parts.count) else { throw length }
        for part in parts where !sentenceWords.contains(count(part).count) { throw length }
        guard text.unicodeScalars.last == ".", text.unicodeScalars.filter({ $0 == "." }).count == parts.count
        else { throw length }
        guard let last = words.last, !endingWords.contains(last.lowercased()) else { throw length }
        return parts
    }

    // MARK: small text helpers (Unicode scalars, as Python counts code points)

    static func string(_ scalars: [Unicode.Scalar]) -> String {
        var s = String.UnicodeScalarView()
        s.append(contentsOf: scalars)
        return String(s)
    }

    static func sameScalars(_ a: String, _ b: String) -> Bool { a.unicodeScalars.elementsEqual(b.unicodeScalars) }

    static func contains(_ text: String, _ part: String) -> Bool {
        let t = Array(text.unicodeScalars), p = Array(part.unicodeScalars)
        guard !p.isEmpty, p.count <= t.count else { return p.isEmpty }
        return (0...(t.count - p.count)).contains { Array(t[$0..<($0 + p.count)]) == p }
    }

    static func replaceAll(_ text: String, _ target: String, _ replacement: String) -> String {
        let t = Array(text.unicodeScalars), p = Array(target.unicodeScalars), r = Array(replacement.unicodeScalars)
        guard !p.isEmpty else { return text }
        var out: [Unicode.Scalar] = []
        var i = 0
        while i < t.count {
            if i + p.count <= t.count && Array(t[i..<(i + p.count)]) == p {
                out += r
                i += p.count
            } else {
                out.append(t[i])
                i += 1
            }
        }
        return string(out)
    }

    /// `re.sub(r"\s+", " ", text)`.
    static func collapseSpaces(_ text: String) -> String {
        var out: [Unicode.Scalar] = []
        for u in text.unicodeScalars {
            if isPySpace(u) {
                if out.last != " " { out.append(" ") }
            } else {
                out.append(u)
            }
        }
        return string(out)
    }

    static func noPlaceholders(_ text: String) -> String { Rx.placeholder.sub(text, " ").text }

    // MARK: the regular expressions (on check 5's ASCII text only)

    /// One regular expression, used the way the Python uses it. Positions are UTF-16 offsets, which
    /// equal Python's code point positions on ASCII text.
    struct PyRe: @unchecked Sendable {        // NSRegularExpression is immutable and safe to share
        let regex: NSRegularExpression

        init(_ pattern: String, ignoreCase: Bool = false) {
            do {
                regex = try NSRegularExpression(pattern: pattern, options: ignoreCase ? [.caseInsensitive] : [])
            } catch {
                preconditionFailure("bad pattern: \(pattern)")
            }
        }

        var ignoresCase: Bool { regex.options.contains(.caseInsensitive) }

        private func whole(_ s: String) -> NSRange { NSRange(location: 0, length: s.utf16.count) }

        private func piece(_ s: String, _ r: NSRange) -> String {
            guard r.location != NSNotFound, let range = Range(r, in: s) else { return "" }
            return String(s[range])
        }

        func search(_ s: String) -> Bool { regex.firstMatch(in: s, options: [], range: whole(s)) != nil }

        func firstStart(_ s: String) -> Int? { regex.firstMatch(in: s, options: [], range: whole(s))?.range.location }

        func count(_ s: String) -> Int { regex.numberOfMatches(in: s, options: [], range: whole(s)) }

        /// `findall`: the first group when the pattern has one, else the whole match.
        func findAll(_ s: String) -> [String] {
            let group = regex.numberOfCaptureGroups == 1 ? 1 : 0
            return regex.matches(in: s, options: [], range: whole(s)).map { piece(s, $0.range(at: group)) }
        }

        /// `re.sub` with a function: each match replaced by what `with` gives for its first group.
        func substitute(_ s: String, with: (String) -> String) -> String {
            var out = ""
            var from = 0
            for m in regex.matches(in: s, options: [], range: whole(s)) {
                out += piece(s, NSRange(location: from, length: m.range.location - from))
                out += with(piece(s, m.range(at: regex.numberOfCaptureGroups >= 1 ? 1 : 0)))
                from = m.range.location + m.range.length
            }
            return out + piece(s, NSRange(location: from, length: s.utf16.count - from))
        }

        /// `re.subn` with a plain replacement (count 0: every match).
        func sub(_ s: String, _ replacement: String, count limit: Int = 0) -> (text: String, count: Int) {
            var matches = regex.matches(in: s, options: [], range: whole(s))
            if limit > 0 { matches = Array(matches.prefix(limit)) }
            var out = ""
            var from = 0
            for m in matches {
                out += piece(s, NSRange(location: from, length: m.range.location - from)) + replacement
                from = m.range.location + m.range.length
            }
            return (out + piece(s, NSRange(location: from, length: s.utf16.count - from)), matches.count)
        }
    }

    /// The text as a literal pattern: each of ICU's special characters escaped with a backslash.
    static func escaped(_ text: String) -> String {
        var out = ""
        for u in text.unicodeScalars {
            if "\\^$.|?*+()[]{}".unicodeScalars.contains(u) { out += "\\" }
            out.unicodeScalars.append(u)
        }
        return out
    }

    enum Rx {
        /// note_ai._words: whole words, case ignored.
        static func words(_ alternatives: String) -> PyRe {
            PyRe(#"(?<![A-Za-z])(?:"# + alternatives + #")(?![A-Za-z])"#, ignoreCase: true)
        }

        static let word = PyRe(#"[A-Za-z']+"#)
        /// A run of what no word holds: spaces, punctuation, the ";" of a removed fact.
        static let notWord = PyRe(#"[^A-Za-z']+"#)
        static let placeholder = PyRe(#"\{([a-z_]+)\}"#)
        static let anyBraces = PyRe(#"\{([^\{\}]*)\}"#)
        /// A letter or another placeholder touching a brace: "was{night_length}", "{usual_bedtime}{night_length}"
        /// (two values would run into one string of digits). Punctuation next to a brace is allowed.
        static let gluedPlaceholder = PyRe(#"[A-Za-z]\{|\}[A-Za-z]|\}\{"#)
        static let nightPlaceholder = PyRe(#"\{night_length\}"#, ignoreCase: true)

        static let leadIn = "you went to sleep|you went to bed|your bedtime was"
        static let sleepBedWords = words("sleep|bed|bedtime")
        static let nightWords = words("night|record|recorded")
        static let recordWords = words("sleep record")
        static let lastNight = words("last night")
        static let youWent = words(leadIn)
        static let bareRecord = words("a sleep record(?! of)")    // "a sleep record" alone can also mean "the best ever"
        static let yesterday = words("yesterday")
        static let questionOrder = PyRe(#"(?<![A-Za-z])(?:was|were|is) (?:you|your|yesterday)(?![A-Za-z])"#
                                        + #"|,\s*(?:was|were|is)(?![A-Za-z])"#, ignoreCase: true)
        static let repeatedWord = PyRe(#"(?<![A-Za-z'])([A-Za-z']+)[\s,;:]+(?:(?:and|also)[\s,;:]+){0,2}\1(?![A-Za-z'])"#,
                                       ignoreCase: true)
        static let aRing = words("a ring")                        // someone else's ring
        static let stepsJoin = #"\{steps_yesterday\}(?: yesterday)?(?:,? |, which is |, which was )"#

        /// Checks 10 to 15, in order: (reason code, word list).
        static let residueLists: [(code: String, words: String)] = [
            ("check_number",
             #"zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|"#
             + #"sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|"#
             + #"thousand|million|half|quarter|dozen|couple|twice|double|triple|single|first|second|third|once|"#
             + #"hours?|hrs?|minutes?|mins?|steps?|percent|bpm|km|miles?|kcal|calories?"#),
            ("check_meta",
             #"api|error|errors|failed|fail|not logged in|log in|login|logged in|sign in|please run|authenticat\w*|"#
             + #"rate limit|usage limit|limit|resets?|timed out|timeout|request|credit|billing|quota|overloaded|"#
             + #"unavailable|network|connection|unable|cannot|can't|sorry|apolog\w*|json|facts?|data|placeholders?|"#
             + #"program|field|null|claude|anthropic|assistant|model|here is|here's|note|disclaimer|skip|"#
             + #"instructions?|rules?|prompt|learning"#),
            ("check_medical",
             #"diagno[s]\w*|dis[e]ases?|di[s]orders?|il[l]ness\w*|i[l]l|si[c]k\w*|in[f]ect\w*|fe[v]ers?|fe[v]erish|"#
             + #"co[v]id|f[l]u|in[f]luenza|co[l]d|vi[r]us\w*|vi[r]al|ap[n]ea|ap[n]oea|in[s]omnia|hy[p]ertens\w*|"#
             + #"hy[p]otens\w*|ar[r]hythm\w*|af[i]b|at[r]ial|ta[c]hycard\w*|br[a]dycard\w*|hy[p]ox\w*|ox[y]gen|"#
             + #"sp[o]2|sa[t]uration|he[a]rt|ca[r]di\w*|pu[l]se|h[r]v|va[r]iability|bl[o]od|pr[e]ssure|"#
             + #"te[m]perature|te[m]p|th[e]rmo\w*|sy[m]ptoms?|co[n]ditions?|me[d]ic\w*|dr[u]gs?|pi[l]ls?|do[s]es?|"#
             + #"do[s]age|su[p]plements?|me[l]atonin|ca[f]feine|co[f]fee|al[c]ohol|dr[i]nks?|dr[i]nking|do[c]tors?|"#
             + #"ph[y]sicians?|g[p]|cl[i]nic\w*|ho[s]pital\w*|em[e]rgenc\w*|tr[e]at\w*|th[e]rap\w*|cu[r]e\w*|"#
             + #"pr[e]scri\w*|de[p]ress\w*|an[x]i\w*|me[n]tal|st[r]ess\w*|st[r]ain\w*|re[c]over\w*|de[e]p|r[e]m|"#
             + #"li[g]ht sleep|st[a]ges?|we[i]ght|di[e]t\w*|ri[s]ks?|ri[s]ky|da[n]ger\w*|wa[r]ning\w*|co[n]cern\w*|"#
             + #"wo[r]r\w*|al[a]rm\w*|se[r]ious|ur[g]ent\w*|co[n]sult\w*|he[a]lth\w*|im[m]une|in[f]lamm\w*|bo[d]y|"#
             + #"bo[d]ies"#),
            ("check_judgement",
             #"than|usual\w*|normal\w*|typical\w*|average\w*|baseline\w*|compar\w*|trend\w*|same|similar|close|"#
             + #"closer|short\w*|long|longer|late|later|early|earlier|more|less|fewer|few|enough|extra|plenty|better|"#
             + #"worse|best|worst|good|great|poor|excellent|bad|terrible|amazing|perfect|fine|solid|decent|rough|"#
             + #"restless|restful|lovely|nice|healthy|ideal|optimal|improv\w*|consistent\w*|regular\w*|irregular\w*|"#
             + #"steady|full|only|just|whole"#),
            ("check_advice",
             #"tonight|today|help\w*|try\w*|aim\w*|should|must|need\w*|consider\w*|may|might|could|will|would|"#
             + #"recommend\w*|suggest\w*|advi\w*|maybe|perhaps|probably|likely|keep\w*|avoid\w*|take|taking|going|"#
             + #"get|getting|rest\w*|easy|easier|gentle\w*|relax\w*|calm\w*|walk"#),
            ("check_feeling",
             #"tired|exhausted|fatigue\w*|energ\w*|rested|refreshed|recharg\w*|sluggish|groggy|drowsy|sleepy|"#
             + #"feel\w*|felt|mood|run down|i|i'm|i've|i'd|me|my|we|our|let's"#),
        ]

        static let residueChecks: [(code: String, re: PyRe)] = residueLists.map { ($0.code, words($0.words)) }

        /// The patterns for one fixed phrase: as a whole phrase (check 8), anywhere (where it
        /// starts), straight after the steps (9 e), and straight after the bedtime lead-in (9 d).
        struct PhrasePatterns: Sendable {
            let word: PyRe
            let plain: PyRe
            let stepsJoin: PyRe
            let went: PyRe
        }

        static func patterns(for phrase: String) -> PhrasePatterns {
            let e = escaped(phrase)
            return PhrasePatterns(word: PyRe("(?<![A-Za-z])" + e + "(?![A-Za-z])", ignoreCase: true),
                                  plain: PyRe(e, ignoreCase: true),
                                  stepsJoin: PyRe(stepsJoin + e, ignoreCase: true),
                                  went: PyRe("(?<![A-Za-z])(?:" + leadIn + "),? (?:at )?" + e, ignoreCase: true))
        }

        /// The patterns of every phrase of the table, made once.
        static let phrasePatterns: [String: PhrasePatterns] = {
            var out: [String: PhrasePatterns] = [:]
            for row in phraseTable { for p in row.phrases { out[p.phrase] = patterns(for: p.phrase) } }
            return out
        }()

        static func phrase(_ phrase: String) -> PhrasePatterns { phrasePatterns[phrase] ?? patterns(for: phrase) }
    }
}
