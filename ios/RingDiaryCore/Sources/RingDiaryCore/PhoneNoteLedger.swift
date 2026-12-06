import Foundation

// The phone's note ledger (the morning note spec, sections 3.6 and 3.10): one JSON file,
// phone-notes.json, next to ring.db, with a record per wake day, the time of the last send and the
// last 20 switch-on tests. The app writes it on the main actor, never through the phone's ring store,
// so a running sync never blocks it, and it never reads or writes the notes in ring.db (a Mac import's
// rows stay as they are). Pure apart from reading and writing that one file, and the copy of a damaged
// one (`damagedCopyURL`).

/// What the phone did about one wake day's note. Facts and values are canonical JSON text
/// (`NoteWording.factsJSON` and `valuesJSON` in RingKit), so equal facts give equal text.
public struct PhoneNoteRecord: Codable, Equatable, Sendable {
    /// The reason code of a reply that passed every check (the Mac's code for it).
    public static let accepted = "ok"
    /// The reason code while the request runs, and after an app that was ended mid-request.
    public static let started = "started"

    public var day: String
    public var facts: String
    public var values: String
    public var plain: String
    public var reason: String
    /// The exact phrases sent (the payload). Not nil once a request was started: the day's one try.
    public var sent: String?
    /// The exact instructions sent.
    public var sentInstructions: String?
    /// When the request started, local time, "YYYY-MM-DDTHH:MM".
    public var sentAt: String?
    /// The model id sent.
    public var model: String?
    /// The reply as it came back, braces included. Only a reply that passed every check.
    public var reply: String?
    /// Claude's note with the values put in. Only from a reply that passed every check.
    public var aiText: String?
    public var httpStatus: Int?
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var seconds: Double?

    public init(day: String, facts: String, values: String, plain: String, reason: String,
                sent: String? = nil, sentInstructions: String? = nil, sentAt: String? = nil, model: String? = nil,
                reply: String? = nil, aiText: String? = nil, httpStatus: Int? = nil, inputTokens: Int? = nil,
                outputTokens: Int? = nil, seconds: Double? = nil) {
        self.day = day
        self.facts = facts
        self.values = values
        self.plain = plain
        self.reason = reason
        self.sent = sent
        self.sentInstructions = sentInstructions
        self.sentAt = sentAt
        self.model = model
        self.reply = reply
        self.aiText = aiText
        self.httpStatus = httpStatus
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.seconds = seconds
    }
}

/// One switch-on test. It never sends the person's own data and never touches the day records.
public struct SelfTestRecord: Codable, Equatable, Sendable {
    /// Local time, "YYYY-MM-DDTHH:MM".
    public var at: String
    public var reason: String
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var seconds: Double?

    public init(at: String, reason: String, inputTokens: Int? = nil, outputTokens: Int? = nil, seconds: Double? = nil) {
        self.at = at
        self.reason = reason
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.seconds = seconds
    }
}

/// The note Today shows (spec 3.6). `author` is the note's author code (`TodaySummary.Note.phoneAuthor`
/// or `phoneClaudeAuthor`; `Wording.noteAuthor` says it). `reason` is the code the "What was sent" sheet
/// explains, or nil when there is nothing to explain.
public struct ShownNote: Equatable, Sendable {
    public let text: String
    public let author: String
    public let reason: String?

    public init(text: String, author: String, reason: String?) {
        self.text = text
        self.author = author
        self.reason = reason
    }

    /// The note for Today's card. `newerData` stays false for the phone's notes.
    public func note(day: String) -> TodaySummary.Note {
        TodaySummary.Note(day: day, text: text, author: author, newerData: false)
    }
}

public struct PhoneNoteLedger: Codable, Equatable, Sendable {
    public static let fileName = "phone-notes.json"
    public static let currentVersion = 1
    public static let maxSelfTests = 20

    /// Why the file could not give a ledger (spec 3.10). Kept in memory only, never in the file.
    public enum LoadProblem: Equatable, Sendable {
        /// The file is there but reading it failed (for example the phone was not yet unlocked after a
        /// restart). `save` throws `SaveError.unreadableAtLoad` and does not write over it; load again later.
        case unreadable
        /// The file was read but is not a ledger of this version. The bytes as read: the next `save`
        /// keeps them in the sibling file `damagedCopyURL(for:)` when it can, then writes the new ledger.
        case damaged(Data)
    }

    /// Why `save` wrote nothing (spec 3.10).
    public enum SaveError: Error, Equatable {
        /// The ledger was loaded from a file that is there but could not be read (`.unreadable`). That file
        /// may still be good, so it is not written over. The app starts no request and loads again.
        case unreadableAtLoad
    }

    public var version: Int
    /// The start of the last request on any day. The switch-on tests never set it.
    public var lastSentAt: Date?
    /// One record per wake day, "YYYY-MM-DD". Kept, never pruned.
    public var days: [String: PhoneNoteRecord]
    /// The last `maxSelfTests` switch-on tests, oldest first.
    public var selfTests: [SelfTestRecord]
    /// Set only by `load` when the file was there but gave no ledger. Not encoded.
    public private(set) var loadProblem: LoadProblem? = nil

    private enum CodingKeys: String, CodingKey {
        case version, lastSentAt, days, selfTests
    }

    public init(lastSentAt: Date? = nil, days: [String: PhoneNoteRecord] = [:], selfTests: [SelfTestRecord] = []) {
        self.version = PhoneNoteLedger.currentVersion
        self.lastSentAt = lastSentAt
        self.days = days
        self.selfTests = selfTests
    }

    // MARK: the file

    /// The ledger in the file at `url` (spec 3.10), in one of three ways:
    /// - no file yet: an empty ledger, `lastSentAt` nil;
    /// - a file that is there but cannot be read: an empty ledger whose last send is `now`, marked
    ///   `.unreadable`, so `save` throws and does not write over the file; load again later;
    /// - a file that was read but cannot be decoded, or is of another version: an empty ledger whose last
    ///   send is `now`, marked `.damaged` with the bytes read; the next `save` keeps them in
    ///   `damagedCopyURL(for:)` when it can, then writes the new ledger.
    /// With `lastSentAt = now`, rule 7 of `NoteWordingPolicy.decide` waits for the rest of that local day,
    /// so a file that gave no ledger can never cause an extra request that day.
    public static func load(from url: URL, now: Date) -> PhoneNoteLedger {
        load(from: url, now: now, read: { try Data(contentsOf: $0) })
    }

    /// `load(from:now:)` with the read itself passed in, so a test can make it fail.
    static func load(from url: URL, now: Date, read: (URL) throws -> Data) -> PhoneNoteLedger {
        guard FileManager.default.fileExists(atPath: url.path) else { return PhoneNoteLedger() }
        var empty = PhoneNoteLedger(lastSentAt: now)
        guard let data = try? read(url) else {
            empty.loadProblem = .unreadable
            return empty
        }
        guard let ledger = try? decoder().decode(PhoneNoteLedger.self, from: data),
              ledger.version == currentVersion else {
            empty.loadProblem = .damaged(data)
            return empty
        }
        return ledger
    }

    /// Where `save` keeps a damaged file's bytes: the ledger's own name with ".damaged" added, next to it.
    public static func damagedCopyURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".damaged")
    }

    /// Write the ledger to `url` in one step (sorted keys; times in UTC, to the second), making its
    /// folder if needed. The file gets the system's default protection. Throws
    /// `SaveError.unreadableAtLoad`, before touching anything (no folder, no copy, no write), when this
    /// ledger was loaded from a file that could not be read (`.unreadable`): that file may still be good.
    /// After a `.damaged` load it first keeps the bytes read in `damagedCopyURL(for: url)`, replacing an
    /// earlier copy, then writes the ledger. The copy is best effort: it is not written again when an
    /// identical copy is already there, and a copy that cannot be written never stops the ledger write.
    /// Any other failure to write throws.
    public func save(to url: URL) throws {
        if loadProblem == .unreadable { throw SaveError.unreadableAtLoad }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if case .damaged(let old) = loadProblem {
            let copy = PhoneNoteLedger.damagedCopyURL(for: url)
            if (try? Data(contentsOf: copy)) != old {
                try? old.write(to: copy, options: .atomic)
            }
        }
        try PhoneNoteLedger.encoder().encode(self).write(to: url, options: .atomic)
    }

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    // MARK: recording

    /// Whether `day`'s request was started (its one try is spent).
    public func sentToday(day: String) -> Bool { days[day]?.sent != nil }

    /// A skip (spec 3.5 rules 13 to 16): `day`'s record with that reason and nothing sent. Not a try, so
    /// the day may still send if its facts change. Does nothing when `day`'s request was started.
    public mutating func recordSkip(day: String, facts: String, values: String, plain: String, reason: String) {
        guard !sentToday(day: day) else { return }
        days[day] = PhoneNoteRecord(day: day, facts: facts, values: values, plain: plain, reason: reason)
    }

    /// The send, right before the request starts: `day`'s record with reason `started`, the exact
    /// payload, instructions and model id, and `sentAt`; and `lastSentAt = now`. So a request cut off
    /// midway still counts. Returns false, and changes nothing, when `day`'s request was already started;
    /// the app then starts no request. The result is not discardable, so the caller has to check it.
    public mutating func recordSending(day: String, facts: String, values: String, plain: String,
                                       payload: String, instructions: String, model: String, sentAt: String,
                                       now: Date) -> Bool {
        guard !sentToday(day: day) else { return false }
        days[day] = PhoneNoteRecord(day: day, facts: facts, values: values, plain: plain, reason: PhoneNoteRecord.started,
                                    sent: payload, sentInstructions: instructions, sentAt: sentAt, model: model)
        lastSentAt = now
        return true
    }

    /// How `day`'s request ended. Only a request that was started and has no result yet (reason still
    /// `started`) is updated, so the day's first result is final whatever order the app reports in.
    /// Returns false, and changes nothing, otherwise. The reply and Claude's note are kept only when the
    /// reason is `accepted` and both are given: a rejected reply is never stored, only its reason code.
    @discardableResult
    public mutating func recordResult(day: String, reason: String, reply: String?, aiText: String?,
                                      httpStatus: Int?, inputTokens: Int?, outputTokens: Int?, seconds: Double?) -> Bool {
        guard var record = days[day], record.sent != nil, record.reason == PhoneNoteRecord.started else { return false }
        let keep = reason == PhoneNoteRecord.accepted && reply != nil && aiText != nil
        record.reason = keep || reason != PhoneNoteRecord.accepted ? reason : "internal_error"
        record.reply = keep ? reply : nil
        record.aiText = keep ? aiText : nil
        record.httpStatus = httpStatus
        record.inputTokens = inputTokens
        record.outputTokens = outputTokens
        record.seconds = seconds
        days[day] = record
        return true
    }

    /// One switch-on test, keeping the last `maxSelfTests`. Never touches `lastSentAt` or the days.
    public mutating func recordTest(_ test: SelfTestRecord) {
        selfTests.append(test)
        if selfTests.count > PhoneNoteLedger.maxSelfTests {
            selfTests.removeFirst(selfTests.count - PhoneNoteLedger.maxSelfTests)
        }
    }

    // MARK: what Today shows

    /// The note Today shows for `day` (spec 3.6), from the current facts, values, body-signals flag and
    /// plain text:
    /// 1. no record, or no Claude note in it: the plain note, from this phone;
    /// 2. Claude's note, when the record's facts and values equal the current ones and there are no body
    ///    signals: Claude's note, worded by Claude from this phone's facts;
    /// 3. otherwise the plain note, from this phone, with reason `recomputed`. The record is not changed.
    /// A record still `started` while no request is in flight (the app was ended mid-request) shows the
    /// `started` reason; while the request runs there is no reason yet.
    public func shown(day: String, facts: String, values: String, bodySignals: Bool, plain: String,
                      inFlight: Bool) -> ShownNote {
        let phone = TodaySummary.Note.phoneAuthor
        guard let record = days[day] else { return ShownNote(text: plain, author: phone, reason: nil) }
        guard let aiText = record.aiText else {
            let reason = record.reason == PhoneNoteRecord.started && inFlight ? nil : record.reason
            return ShownNote(text: plain, author: phone, reason: reason)
        }
        if record.facts == facts && record.values == values && !bodySignals {
            return ShownNote(text: aiText, author: TodaySummary.Note.phoneClaudeAuthor, reason: record.reason)
        }
        return ShownNote(text: plain, author: phone, reason: "recomputed")
    }
}
