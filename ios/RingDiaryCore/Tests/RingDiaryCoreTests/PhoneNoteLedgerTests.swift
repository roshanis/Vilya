import Foundation
import XCTest
@testable import RingDiaryCore

// The phone's note ledger (PhoneNoteLedger, the morning note spec's 3.6 and 3.10). Made-up facts,
// values, phrases and notes; the model id is "test-model".

private let day = "2026-11-19"
private let facts = #"{"bedtime_vs_usual":null,"body_signals":false,"data_stage":"learning","last_night":"recorded"}"#
private let sampleValues = #"{"bedtime":"23:30","night_length":"7h 15m","wake_time":"06:45"}"#
private let plain = "Your ring's sleep record last night was 7h 15m."
private let worded = "Your ring's sleep record last night was 7h 15m, from 23:30 to 06:45."
private let now = Date(timeIntervalSince1970: 1_795_000_000)   // 2026-11-18T11:06:40Z

private func sending(_ ledger: inout PhoneNoteLedger, at: Date = now) {
    _ = ledger.recordSending(day: day, facts: facts, values: sampleValues, plain: plain, payload: "Phrases.\n",
                             instructions: "Instructions.", model: "test-model", sentAt: "2026-11-19T08:21", now: at)
}

private func accepted(_ ledger: inout PhoneNoteLedger) {
    ledger.recordResult(day: day, reason: PhoneNoteRecord.accepted,
                        reply: "Your ring's sleep record last night was {night_length}, from {bedtime} to {wake_time}.",
                        aiText: worded, httpStatus: 200, inputTokens: 1150, outputTokens: 120, seconds: 3.5)
}

private func utcCalendar() -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("phone-notes-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

final class PhoneNoteLedgerTests: XCTestCase {
    func testSkipNeverOverwritesASentRecord() {
        var ledger = PhoneNoteLedger()
        ledger.recordSkip(day: day, facts: facts, values: sampleValues, plain: plain, reason: "nothing_to_send")
        XCTAssertEqual(ledger.days[day]?.reason, "nothing_to_send")
        XCTAssertNil(ledger.days[day]?.sent)
        XCTAssertNil(ledger.lastSentAt)
        XCTAssertFalse(ledger.sentToday(day: day))
        // A later skip of the same day replaces it.
        ledger.recordSkip(day: day, facts: facts, values: sampleValues, plain: plain, reason: "key_missing")
        XCTAssertEqual(ledger.days[day]?.reason, "key_missing")
        sending(&ledger)
        let sent = ledger.days[day]
        ledger.recordSkip(day: day, facts: "{}", values: "{}", plain: "Other.", reason: "body_signals")
        XCTAssertEqual(ledger.days[day], sent)
        accepted(&ledger)
        let done = ledger.days[day]
        ledger.recordSkip(day: day, facts: "{}", values: "{}", plain: "Other.", reason: "nothing_to_send")
        XCTAssertEqual(ledger.days[day], done)
    }

    func testSendingWritesStartedAndLastSentAt() {
        var ledger = PhoneNoteLedger()
        ledger.recordSkip(day: day, facts: facts, values: sampleValues, plain: plain, reason: "key_missing")
        sending(&ledger)
        let r = ledger.days[day]
        XCTAssertEqual(r?.reason, "started")
        XCTAssertEqual(r?.sent, "Phrases.\n")
        XCTAssertEqual(r?.sentInstructions, "Instructions.")
        XCTAssertEqual(r?.model, "test-model")
        XCTAssertEqual(r?.sentAt, "2026-11-19T08:21")
        XCTAssertEqual(r?.facts, facts)
        XCTAssertEqual(r?.values, sampleValues)
        XCTAssertEqual(r?.plain, plain)
        XCTAssertNil(r?.reply)
        XCTAssertNil(r?.aiText)
        XCTAssertEqual(ledger.lastSentAt, now)
        XCTAssertTrue(ledger.sentToday(day: day))
        // A second send the same day changes nothing and says so.
        let before = ledger
        XCTAssertFalse(ledger.recordSending(day: day, facts: "{}", values: "{}", plain: "Other.", payload: "Other.\n",
                                            instructions: "Other.", model: "test-model", sentAt: "2026-11-19T15:00",
                                            now: now.addingTimeInterval(7 * 3600)))
        XCTAssertEqual(ledger, before)
    }

    func testResultIsKeptOnlyForASentRecord() {
        var ledger = PhoneNoteLedger()
        accepted(&ledger)
        XCTAssertNil(ledger.days[day])
        ledger.recordSkip(day: day, facts: facts, values: sampleValues, plain: plain, reason: "key_missing")
        accepted(&ledger)
        XCTAssertEqual(ledger.days[day]?.reason, "key_missing")
        XCTAssertNil(ledger.days[day]?.aiText)
        sending(&ledger)
        accepted(&ledger)
        let r = ledger.days[day]
        XCTAssertEqual(r?.reason, "ok")
        XCTAssertEqual(r?.aiText, worded)
        XCTAssertEqual(r?.httpStatus, 200)
        XCTAssertEqual(r?.inputTokens, 1150)
        XCTAssertEqual(r?.outputTokens, 120)
        XCTAssertEqual(r?.seconds, 3.5)
        XCTAssertEqual(r?.sent, "Phrases.\n")
    }

    /// A reply that failed a check is never stored: only its reason code.
    func testRejectedReplyIsNeverStored() {
        var ledger = PhoneNoteLedger()
        sending(&ledger)
        ledger.recordResult(day: day, reason: "check_words", reply: "A made-up reply.", aiText: "A made-up note.",
                            httpStatus: 200, inputTokens: 1150, outputTokens: 90, seconds: 2)
        XCTAssertEqual(ledger.days[day]?.reason, "check_words")
        XCTAssertNil(ledger.days[day]?.reply)
        XCTAssertNil(ledger.days[day]?.aiText)
        XCTAssertEqual(ledger.days[day]?.outputTokens, 90)
        // "ok" without both texts is the app's own mistake.
        var other = PhoneNoteLedger()
        sending(&other)
        XCTAssertTrue(other.recordResult(day: day, reason: "ok", reply: nil, aiText: worded, httpStatus: 200,
                                         inputTokens: nil, outputTokens: nil, seconds: nil))
        XCTAssertEqual(other.days[day]?.reason, "internal_error")
        XCTAssertNil(other.days[day]?.reply)
        XCTAssertNil(other.days[day]?.aiText)
    }

    /// The day's first result is final, whatever order the app reports in: a late "interrupted" after
    /// "ok", or a second "ok" after a failure, changes nothing and says so.
    func testFirstResultIsFinal() {
        var ledger = PhoneNoteLedger()
        sending(&ledger)
        XCTAssertEqual(ledger.days[day]?.reason, PhoneNoteRecord.started)
        accepted(&ledger)
        let done = ledger
        XCTAssertFalse(ledger.recordResult(day: day, reason: "interrupted", reply: nil, aiText: nil, httpStatus: nil,
                                           inputTokens: nil, outputTokens: nil, seconds: 25))
        XCTAssertEqual(ledger, done)
        XCTAssertEqual(ledger.days[day]?.aiText, worded)

        var failed = PhoneNoteLedger()
        sending(&failed)
        XCTAssertTrue(failed.recordResult(day: day, reason: "interrupted", reply: nil, aiText: nil, httpStatus: nil,
                                          inputTokens: nil, outputTokens: nil, seconds: 4))
        let interrupted = failed
        XCTAssertFalse(failed.recordResult(day: day, reason: PhoneNoteRecord.accepted, reply: "A made-up reply.",
                                           aiText: worded, httpStatus: 200, inputTokens: 1150, outputTokens: 120,
                                           seconds: 3.5))
        XCTAssertEqual(failed, interrupted)
        XCTAssertEqual(failed.days[day]?.reason, "interrupted")
        XCTAssertNil(failed.days[day]?.aiText)
        // A day with no started request is never given a result.
        XCTAssertFalse(failed.recordResult(day: "2026-11-20", reason: PhoneNoteRecord.accepted, reply: "A made-up reply.",
                                           aiText: worded, httpStatus: 200, inputTokens: nil, outputTokens: nil,
                                           seconds: nil))
        XCTAssertNil(failed.days["2026-11-20"])
    }

    func testStartedWithoutFlightShowsStartedReason() {
        var ledger = PhoneNoteLedger()
        sending(&ledger)
        let running = ledger.shown(day: day, facts: facts, values: sampleValues, bodySignals: false, plain: plain, inFlight: true)
        XCTAssertEqual(running, ShownNote(text: plain, author: TodaySummary.Note.phoneAuthor, reason: nil))
        let ended = ledger.shown(day: day, facts: facts, values: sampleValues, bodySignals: false, plain: plain, inFlight: false)
        XCTAssertEqual(ended, ShownNote(text: plain, author: TodaySummary.Note.phoneAuthor, reason: "started"))
        XCTAssertEqual(Wording.noteReason(ended.reason!), "The request did not finish, so the plain note is shown.")
    }

    func testShownClaudeOnlyWhenFactsAndValuesMatch() {
        var ledger = PhoneNoteLedger()
        // No record: the plain note, as today.
        XCTAssertEqual(ledger.shown(day: day, facts: facts, values: sampleValues, bodySignals: false, plain: plain, inFlight: false),
                       ShownNote(text: plain, author: TodaySummary.Note.phoneAuthor, reason: nil))
        sending(&ledger)
        accepted(&ledger)
        let shown = ledger.shown(day: day, facts: facts, values: sampleValues, bodySignals: false, plain: plain, inFlight: false)
        XCTAssertEqual(shown, ShownNote(text: worded, author: TodaySummary.Note.phoneClaudeAuthor, reason: "ok"))
        let note = shown.note(day: day)
        XCTAssertEqual(Wording.noteAuthor(note), "Worded by Claude from this phone's facts")
        XCTAssertFalse(note.writtenByClaude)   // that means the Mac's
        XCTAssertFalse(note.newerData)
        // Facts changed: the plain note.
        let other = facts.replacingOccurrences(of: "learning", with: "comparing")
        XCTAssertEqual(ledger.shown(day: day, facts: other, values: sampleValues, bodySignals: false, plain: plain, inFlight: false),
                       ShownNote(text: plain, author: TodaySummary.Note.phoneAuthor, reason: "recomputed"))
        // Another day: nothing of this record.
        XCTAssertEqual(ledger.shown(day: "2026-11-20", facts: facts, values: sampleValues, bodySignals: false, plain: "Next.",
                                    inFlight: false),
                       ShownNote(text: "Next.", author: TodaySummary.Note.phoneAuthor, reason: nil))
    }

    func testShownPlainWhenValuesChanged() {
        var ledger = PhoneNoteLedger()
        sending(&ledger)
        accepted(&ledger)
        let newer = sampleValues.replacingOccurrences(of: "7h 15m", with: "7h 40m")
        let newPlain = "Your ring's sleep record last night was 7h 40m."
        let shown = ledger.shown(day: day, facts: facts, values: newer, bodySignals: false, plain: newPlain, inFlight: false)
        XCTAssertEqual(shown, ShownNote(text: newPlain, author: TodaySummary.Note.phoneAuthor, reason: "recomputed"))
        XCTAssertEqual(Wording.noteReason("recomputed"),
                       "The data for this day changed after Claude worded the note, so the plain note is shown.")
        XCTAssertEqual(ledger.days[day]?.aiText, worded)   // the record is not rewritten
    }

    func testShownPlainWhenBodySignalsAppeared() {
        var ledger = PhoneNoteLedger()
        sending(&ledger)
        accepted(&ledger)
        XCTAssertEqual(ledger.shown(day: day, facts: facts, values: sampleValues, bodySignals: true, plain: plain, inFlight: false),
                       ShownNote(text: plain, author: TodaySummary.Note.phoneAuthor, reason: "recomputed"))
    }

    func testFailedRequestShowsItsReason() {
        var ledger = PhoneNoteLedger()
        sending(&ledger)
        ledger.recordResult(day: day, reason: "credit_needed", reply: nil, aiText: nil, httpStatus: 402,
                            inputTokens: nil, outputTokens: nil, seconds: 0.4)
        let shown = ledger.shown(day: day, facts: facts, values: sampleValues, bodySignals: false, plain: plain, inFlight: false)
        XCTAssertEqual(shown, ShownNote(text: plain, author: TodaySummary.Note.phoneAuthor, reason: "credit_needed"))
        XCTAssertTrue(Wording.noteReasonIsActionable("credit_needed"))
    }

    func testSelfTestNeverTouchesLastSentAtOrDays() {
        var ledger = PhoneNoteLedger()
        ledger.recordTest(SelfTestRecord(at: "2026-11-19T08:02", reason: "ok", inputTokens: 1100, outputTokens: 80, seconds: 2.5))
        XCTAssertNil(ledger.lastSentAt)
        XCTAssertTrue(ledger.days.isEmpty)
        XCTAssertEqual(ledger.selfTests.count, 1)
        sending(&ledger)
        let before = (ledger.lastSentAt, ledger.days)
        ledger.recordTest(SelfTestRecord(at: "2026-11-19T09:00", reason: "key_rejected"))
        XCTAssertEqual(ledger.lastSentAt, before.0)
        XCTAssertEqual(ledger.days, before.1)
    }

    func testKeepsLastTwentyTests() {
        var ledger = PhoneNoteLedger()
        for i in 0..<25 {
            ledger.recordTest(SelfTestRecord(at: String(format: "2026-11-%02dT08:00", i + 1), reason: "key_rejected"))
        }
        XCTAssertEqual(ledger.selfTests.count, 20)
        XCTAssertEqual(ledger.selfTests.first?.at, "2026-11-06T08:00")
        XCTAssertEqual(ledger.selfTests.last?.at, "2026-11-25T08:00")
    }

    func testFileRoundTrip() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Ring").appendingPathComponent(PhoneNoteLedger.fileName)
        var ledger = PhoneNoteLedger()
        ledger.recordSkip(day: "2026-11-18", facts: facts, values: sampleValues, plain: plain, reason: "body_signals")
        sending(&ledger)
        accepted(&ledger)
        ledger.recordTest(SelfTestRecord(at: "2026-11-19T08:02", reason: "ok", inputTokens: 1100, outputTokens: 80, seconds: 2.5))
        try ledger.save(to: url)   // makes the missing folder
        XCTAssertEqual(PhoneNoteLedger.load(from: url, now: now.addingTimeInterval(3600)), ledger)
        // The file: sorted keys, the version, the last send in UTC to the second.
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix(#"{"days":{"2026-11-18":"#), text)
        XCTAssertTrue(text.contains(#""lastSentAt":"2026-11-18T11:06:40Z""#), text)
        XCTAssertTrue(text.contains(#""version":1"#), text)
        // Saving again replaces the file.
        ledger.recordTest(SelfTestRecord(at: "2026-11-19T09:00", reason: "key_rejected"))
        try ledger.save(to: url)
        XCTAssertEqual(PhoneNoteLedger.load(from: url, now: now).selfTests.count, 2)
    }

    func testLastSentAtIsWrittenInUTC() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(PhoneNoteLedger.fileName)
        let at = WallClock.date("2026-11-19T08:21", timeZone: TimeZone(identifier: "UTC")!)!.addingTimeInterval(5)
        try PhoneNoteLedger(lastSentAt: at).save(to: url)
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains(#""lastSentAt":"2026-11-19T08:21:05Z""#))
    }

    func testMissingFileIsAnEmptyLedger() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = PhoneNoteLedger.load(from: folder.appendingPathComponent(PhoneNoteLedger.fileName), now: now)
        XCTAssertEqual(ledger, PhoneNoteLedger())
        XCTAssertNil(ledger.lastSentAt)
    }

    /// A file that is there but gives no ledger: an empty ledger whose last send is the load time, so
    /// rule 7 waits for the rest of that day, and only that day.
    func testUnreadableFileMeansNoSendToday() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(PhoneNoteLedger.fileName)
        let utcPolicy = AutoSyncPolicy.forWake(nil, calendar: utcCalendar())
        for bad in ["", "not json", #"{"version":1}"#, #"{"version":2,"days":{},"selfTests":[]}"#,
                    #"{"version":1,"days":{},"selfTests":[],"lastSentAt":"yesterday"}"#] {
            try Data(bad.utf8).write(to: url)
            let ledger = PhoneNoteLedger.load(from: url, now: now)
            XCTAssertEqual(ledger.lastSentAt, now, bad)
            XCTAssertTrue(ledger.days.isEmpty, bad)
            XCTAssertTrue(ledger.selfTests.isEmpty, bad)
            XCTAssertEqual(ledger.loadProblem, .damaged(Data(bad.utf8)), bad)
            var inputs = NoteWordingInputs(switchOn: true, sampleMode: false, onScreen: true, syncRunning: false,
                                           inFlight: false, sentToday: ledger.sentToday(day: day),
                                           lastSentAt: ledger.lastSentAt, lastNight: "recorded", bodySignals: false,
                                           modelID: "test-model", hasKey: true, log: PhoneSyncLog(), night: .missing,
                                           now: now.addingTimeInterval(60))
            XCTAssertEqual(NoteWordingPolicy.decide(inputs, policy: utcPolicy), .wait(.tooSoon), bad)
            // 6 hours later, and the last minute before 22:00, the same day: still no send.
            inputs.now = now.addingTimeInterval(6 * 3600)
            XCTAssertEqual(NoteWordingPolicy.decide(inputs, policy: utcPolicy), .wait(.tooSoon), bad)
            inputs.now = WallClock.date("2026-11-18T21:59", timeZone: TimeZone(identifier: "UTC")!)!
            XCTAssertEqual(NoteWordingPolicy.decide(inputs, policy: utcPolicy), .wait(.tooSoon), bad)
            // The next morning rule 7 no longer waits.
            inputs.now = WallClock.date("2026-11-19T07:45", timeZone: TimeZone(identifier: "UTC")!)!
            XCTAssertNotEqual(NoteWordingPolicy.decide(inputs, policy: utcPolicy), .wait(.tooSoon), bad)
        }
        // A folder where the file should be cannot be read.
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let folderLedger = PhoneNoteLedger.load(from: url, now: now)
        XCTAssertEqual(folderLedger.lastSentAt, now)
        XCTAssertTrue(folderLedger.days.isEmpty)
        XCTAssertEqual(folderLedger.loadProblem, .unreadable)
    }

    /// Missing, unreadable and damaged are told apart; a good file has no load problem.
    func testLoadTellsTheThreeCasesApart() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(PhoneNoteLedger.fileName)
        XCTAssertNil(PhoneNoteLedger.load(from: url, now: now).loadProblem)
        XCTAssertNil(PhoneNoteLedger.load(from: url, now: now).lastSentAt)
        var good = PhoneNoteLedger()
        sending(&good)
        try good.save(to: url)
        XCTAssertNil(PhoneNoteLedger.load(from: url, now: now).loadProblem)
        struct ReadFailed: Error {}
        let unreadable = PhoneNoteLedger.load(from: url, now: now.addingTimeInterval(60), read: { _ in throw ReadFailed() })
        XCTAssertEqual(unreadable.loadProblem, .unreadable)
        XCTAssertEqual(unreadable.lastSentAt, now.addingTimeInterval(60))
        XCTAssertTrue(unreadable.days.isEmpty)
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(PhoneNoteLedger.load(from: url, now: now).loadProblem, .damaged(Data("not json".utf8)))
    }

    /// After a read that failed, save throws and writes nothing: the good file stays exactly as it was.
    func testSaveRefusesAfterAReadFailure() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(PhoneNoteLedger.fileName)
        var good = PhoneNoteLedger()
        sending(&good)
        accepted(&good)
        try good.save(to: url)
        let bytes = try Data(contentsOf: url)
        struct ReadFailed: Error {}
        var ledger = PhoneNoteLedger.load(from: url, now: now.addingTimeInterval(3600), read: { _ in throw ReadFailed() })
        ledger.recordTest(SelfTestRecord(at: "2026-11-19T09:00", reason: "key_rejected"))
        XCTAssertThrowsError(try ledger.save(to: url)) { error in
            XCTAssertEqual(error as? PhoneNoteLedger.SaveError, .unreadableAtLoad)
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: PhoneNoteLedger.damagedCopyURL(for: url).path))
        // Loaded again once the file can be read: the good ledger, which saves as usual.
        let again = PhoneNoteLedger.load(from: url, now: now.addingTimeInterval(7200))
        XCTAssertEqual(again, good)
        try again.save(to: url)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    /// After a damaged load, save keeps the old bytes beside the ledger (replacing an earlier copy), then
    /// writes a fresh file. The load problem is never written into the file.
    func testSaveKeepsTheDamagedCopy() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(PhoneNoteLedger.fileName)
        let copy = PhoneNoteLedger.damagedCopyURL(for: url)
        XCTAssertEqual(copy.lastPathComponent, "phone-notes.json.damaged")
        XCTAssertEqual(copy.deletingLastPathComponent().path, url.deletingLastPathComponent().path)
        try Data("an earlier damaged copy".utf8).write(to: copy)
        let damaged = Data(#"{"version":1,"days":{"2026-11-19":"#.utf8)
        try damaged.write(to: url)
        var ledger = PhoneNoteLedger.load(from: url, now: now)
        XCTAssertEqual(ledger.loadProblem, .damaged(damaged))
        ledger.recordTest(SelfTestRecord(at: "2026-11-18T11:07", reason: "key_rejected"))
        try ledger.save(to: url)
        XCTAssertEqual(try Data(contentsOf: copy), damaged)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains("loadProblem"), text)
        XCTAssertFalse(text.contains("damaged"), text)
        let fresh = PhoneNoteLedger.load(from: url, now: now.addingTimeInterval(60))
        XCTAssertNil(fresh.loadProblem)
        XCTAssertEqual(fresh.lastSentAt, now)
        XCTAssertEqual(fresh.selfTests.count, 1)
        XCTAssertTrue(fresh.days.isEmpty)
    }

    /// The copy is best effort: when it cannot be written (here a folder is where it would go), save
    /// still writes the ledger, which then loads cleanly.
    func testSaveWritesTheLedgerWhenTheCopyFails() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(PhoneNoteLedger.fileName)
        let copy = PhoneNoteLedger.damagedCopyURL(for: url)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        var ledger = PhoneNoteLedger.load(from: url, now: now)
        XCTAssertEqual(ledger.loadProblem, .damaged(Data("not json".utf8)))
        ledger.recordTest(SelfTestRecord(at: "2026-11-18T11:07", reason: "key_rejected"))
        XCTAssertNoThrow(try ledger.save(to: url))
        var isFolder: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path, isDirectory: &isFolder))
        XCTAssertTrue(isFolder.boolValue, "the copy could not have been written")
        let fresh = PhoneNoteLedger.load(from: url, now: now.addingTimeInterval(60))
        XCTAssertNil(fresh.loadProblem)
        XCTAssertEqual(fresh.lastSentAt, now)
        XCTAssertEqual(fresh.selfTests.count, 1)
    }

    /// A second save from the same damaged load finds an identical copy there and leaves it alone: its
    /// modification date, set into the past, stays as it was. The ledger itself is written each time.
    func testSaveDoesNotRewriteAnIdenticalCopy() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(PhoneNoteLedger.fileName)
        let copy = PhoneNoteLedger.damagedCopyURL(for: url)
        let damaged = Data("not json".utf8)
        try damaged.write(to: url)
        var ledger = PhoneNoteLedger.load(from: url, now: now)
        try ledger.save(to: url)
        XCTAssertEqual(try Data(contentsOf: copy), damaged)
        let past = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: copy.path)
        func modified(_ file: URL) throws -> Date? {
            try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        }
        XCTAssertEqual(try modified(copy), past)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: url.path)
        ledger.recordTest(SelfTestRecord(at: "2026-11-18T11:07", reason: "key_rejected"))
        try ledger.save(to: url)
        XCTAssertEqual(try modified(copy), past)
        XCTAssertEqual(try Data(contentsOf: copy), damaged)
        XCTAssertNotEqual(try modified(url), past)
        XCTAssertEqual(PhoneNoteLedger.load(from: url, now: now).selfTests.count, 1)
    }

    /// An empty-but-valid file decodes; optional fields may be missing.
    func testAWellFormedFileWithFewFields() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(PhoneNoteLedger.fileName)
        let text = #"{"version":1,"days":{"2026-11-19":{"day":"2026-11-19","facts":"{}","values":"{}","plain":"Plain.","reason":"none"}},"selfTests":[]}"#
        try Data(text.utf8).write(to: url)
        let ledger = PhoneNoteLedger.load(from: url, now: now)
        XCTAssertNil(ledger.lastSentAt)
        XCTAssertEqual(ledger.days["2026-11-19"]?.reason, "none")
        XCTAssertFalse(ledger.sentToday(day: "2026-11-19"))
    }
}
