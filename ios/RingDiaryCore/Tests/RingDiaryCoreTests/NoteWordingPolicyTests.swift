import Foundation
import XCTest
@testable import RingDiaryCore

// When the phone asks Claude to word the note (NoteWordingPolicy, the morning note spec's table 3.5).
// Times are made up; the model id is "test-model".

private let tz = TimeZone(identifier: "America/Chicago")!

private func cal(_ zone: TimeZone = tz) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = zone
    return c
}

private func t(_ text: String, _ zone: TimeZone = tz) -> Date {
    WallClock.date(text, timeZone: zone)!
}

private let policy = AutoSyncPolicy.forWake(nil, calendar: cal())

/// A usual morning, ready to send at 08:21: wake 07:30, the full pull at 07:31, the night (ended 07:10)
/// read once more at 08:20 and unchanged.
private func ready(_ now: String = "2026-11-19T08:21") -> NoteWordingInputs {
    let end = t("2026-11-19T07:10")
    let log = PhoneSyncLog(lastGoodSync: t("2026-11-19T08:20"), lastFullSync: t("2026-11-19T07:31"),
                           lastAttempt: t("2026-11-19T08:20"), stepsReadAt: t("2026-11-19T08:20"),
                           yesterdaysStepsReadAt: t("2026-11-19T07:31"), nightRereads: 1,
                           nightTriedAt: t("2026-11-19T08:20"), nightEndBeforeReread: end)
    return NoteWordingInputs(switchOn: true, sampleMode: false, onScreen: true, syncRunning: false, inFlight: false,
                             sentToday: false, lastSentAt: t("2026-11-18T08:15"), lastNight: "recorded",
                             bodySignals: false, modelID: "test-model", hasKey: true, log: log,
                             night: .ended(end), now: t(now))
}

private func decide(_ inputs: NoteWordingInputs, _ p: AutoSyncPolicy = policy) -> NoteDecision {
    NoteWordingPolicy.decide(inputs, policy: p)
}

final class NoteWordingPolicyRowTests: XCTestCase {
    func testRow01SwitchOff() {
        var i = ready(); i.switchOn = false
        XCTAssertEqual(decide(i), .wait(.off))
    }

    func testRow02SampleMode() {
        var i = ready(); i.sampleMode = true
        XCTAssertEqual(decide(i), .wait(.sampleMode))
    }

    func testRow03NotOnScreen() {
        var i = ready(); i.onScreen = false
        XCTAssertEqual(decide(i), .wait(.notOnScreen))
    }

    func testRow04SyncRunning() {
        var i = ready(); i.syncRunning = true
        XCTAssertEqual(decide(i), .wait(.syncRunning))
    }

    func testRow05InFlight() {
        var i = ready(); i.inFlight = true
        XCTAssertEqual(decide(i), .wait(.inFlight))
    }

    func testRow06DoneToday() {
        var i = ready(); i.sentToday = true
        XCTAssertEqual(decide(i), .wait(.doneToday))
    }

    func testRow07TooSoon() {
        var i = ready(); i.lastSentAt = t("2026-11-19T03:00")
        XCTAssertEqual(decide(i), .wait(.tooSoon))
    }

    func testRow08OutsideHours() {
        XCTAssertEqual(decide(ready("2026-11-19T07:29")), .wait(.outsideHours))
    }

    func testRow09NoMorningSync() {
        var i = ready(); i.log.lastFullSync = t("2026-11-19T07:20")   // before the wake time
        XCTAssertEqual(decide(i), .wait(.noMorningSync))
        i.log.lastFullSync = t("2026-11-18T08:00")                      // yesterday's
        XCTAssertEqual(decide(i), .wait(.noMorningSync))
        i.log.lastFullSync = nil
        XCTAssertEqual(decide(i), .wait(.noMorningSync))
    }

    func testRow10StepsNotRead() {
        var i = ready(); i.log.yesterdaysStepsReadAt = t("2026-11-18T23:50")
        XCTAssertEqual(decide(i), .wait(.stepsNotRead))
        i.log.yesterdaysStepsReadAt = nil
        XCTAssertEqual(decide(i), .wait(.stepsNotRead))
        i.log.yesterdaysStepsReadAt = t("2026-11-19T00:10")   // read after midnight: enough
        XCTAssertEqual(decide(i), .send)
    }

    func testRow11NightNotHere() {
        var i = ready(); i.night = .missing
        XCTAssertEqual(decide(i), .wait(.nightNotHere))
        i.night = .unknown
        XCTAssertEqual(decide(i), .wait(.nightNotHere))
    }

    func testRow12NightNotSettled() {
        var i = ready(); i.log.nightEndBeforeReread = t("2026-11-19T06:40")   // the re-read moved the end
        XCTAssertEqual(decide(i), .wait(.nightNotSettled))
    }

    func testRow13NothingToSend() {
        for night in ["missing", "partial", "unclear"] {
            var i = ready(); i.lastNight = night
            XCTAssertEqual(decide(i), .skip("nothing_to_send"), night)
        }
    }

    func testRow14BodySignals() {
        var i = ready(); i.bodySignals = true
        XCTAssertEqual(decide(i), .skip("body_signals"))
    }

    func testRow15ModelNotSet() {
        for model in [nil, "", "Test-model", "$(RING_NOTE_MODEL)", String(repeating: "a", count: 32)] as [String?] {
            var i = ready(); i.modelID = model
            XCTAssertEqual(decide(i), .skip("model_not_set"), String(describing: model))
        }
    }

    func testRow16KeyMissing() {
        var i = ready(); i.hasKey = false
        XCTAssertEqual(decide(i), .skip("key_missing"))
    }

    func testRow17Send() {
        XCTAssertEqual(decide(ready()), .send)
    }

    /// Every rule failing at once, then mended one at a time in the table's order: each answer is the
    /// next row's.
    func testRulesAreCheckedInOrder() {
        var i = NoteWordingInputs(switchOn: false, sampleMode: true, onScreen: false, syncRunning: true, inFlight: true,
                                  sentToday: true, lastSentAt: t("2026-11-19T08:00"), lastNight: "missing",
                                  bodySignals: true, modelID: nil, hasKey: false, log: PhoneSyncLog(),
                                  night: .missing, now: t("2026-11-19T06:00"))
        let r = ready()
        let mends: [(NoteDecision, (inout NoteWordingInputs) -> Void)] = [
            (.wait(.off), { $0.switchOn = true }),
            (.wait(.sampleMode), { $0.sampleMode = false }),
            (.wait(.notOnScreen), { $0.onScreen = true }),
            (.wait(.syncRunning), { $0.syncRunning = false }),
            (.wait(.inFlight), { $0.inFlight = false }),
            (.wait(.doneToday), { $0.sentToday = false }),
            (.wait(.tooSoon), { $0.lastSentAt = nil }),
            (.wait(.outsideHours), { $0.now = r.now }),
            (.wait(.noMorningSync), { $0.log.lastFullSync = r.log.lastFullSync }),
            (.wait(.stepsNotRead), { $0.log.yesterdaysStepsReadAt = r.log.yesterdaysStepsReadAt }),
            (.wait(.nightNotHere), { $0.night = r.night }),
            (.wait(.nightNotSettled), { $0.log.nightEndBeforeReread = r.log.nightEndBeforeReread }),
            (.skip("nothing_to_send"), { $0.lastNight = "recorded" }),
            (.skip("body_signals"), { $0.bodySignals = false }),
            (.skip("model_not_set"), { $0.modelID = "test-model" }),
            (.skip("key_missing"), { $0.hasKey = true }),
        ]
        for (expected, mend) in mends {
            XCTAssertEqual(decide(i), expected)
            mend(&i)
        }
        XCTAssertEqual(decide(i), .send)
    }
}

final class NoteWordingPolicyMorningTests: XCTestCase {
    /// Wake 07:30, the full pull at 07:31, the night read again at 08:20 and unchanged: the note goes at
    /// the next open, 08:21.
    func testUsualMorning() {
        let end = t("2026-11-19T07:10")
        var log = PhoneSyncLog().recording(.complete, full: true, startedAt: t("2026-11-19T07:31"), heldBySystem: false,
                                           stepsRead: true, yesterdaysStepsRead: true, night: .whole)
        var i = ready("2026-11-19T07:32")
        i.log = log
        XCTAssertEqual(decide(i), .wait(.nightNotSettled))   // read once, not yet again
        XCTAssertTrue(policy.rereadsNight(log, now: t("2026-11-19T08:20"), night: .ended(end)))
        log = log.recording(.complete, full: false, startedAt: t("2026-11-19T08:20"), heldBySystem: false,
                            stepsRead: true, night: .whole, nightEndBefore: end)
        i.log = log
        i.now = t("2026-11-19T08:21")
        XCTAssertEqual(decide(i), .send)
    }

    /// The second phone's wake time (06:30) moves rule 8 for that phone only.
    func testSecondPhoneWakeTime() {
        let early = AutoSyncPolicy.forWake(6 * 60 + 30, calendar: cal())
        var i = ready("2026-11-19T06:45")
        i.log.lastFullSync = t("2026-11-19T06:31")
        i.log.yesterdaysStepsReadAt = t("2026-11-19T06:31")
        i.night = .ended(t("2026-11-19T06:10"))
        i.log.nightEndBeforeReread = t("2026-11-19T06:10")
        XCTAssertEqual(decide(i, early), .send)
        XCTAssertEqual(decide(i, policy), .wait(.outsideHours))
        XCTAssertEqual(decide(ready("2026-11-19T06:29"), early), .wait(.outsideHours))
    }

    /// Opened at 07:40, after the full pull but before the night was read again: the plain note for now.
    func testOpenBeforeReRead() {
        var i = ready("2026-11-19T07:40")
        i.log.nightRereads = 0
        i.log.nightTriedAt = nil
        i.log.nightEndBeforeReread = nil
        XCTAssertEqual(decide(i), .wait(.nightNotSettled))
    }

    /// The person slept on: the re-read at 08:20 moved the end, so the night is read again at 09:05,
    /// which leaves it as it was.
    func testNightGrewThenSettled() {
        var i = ready("2026-11-19T08:21")
        i.log.nightEndBeforeReread = t("2026-11-19T06:50")
        i.night = .ended(t("2026-11-19T07:40"))
        XCTAssertEqual(decide(i), .wait(.nightNotSettled))
        i.log.nightRereads = 2
        i.log.nightEndBeforeReread = t("2026-11-19T07:40")
        i.now = t("2026-11-19T09:06")
        XCTAssertEqual(decide(i), .send)
    }

    /// After three re-reads the night counts as settled, even if each one moved it.
    func testThreeReReadsSettleIt() {
        var i = ready("2026-11-19T10:00")
        i.log.nightEndBeforeReread = t("2026-11-19T08:00")
        i.night = .ended(t("2026-11-19T08:30"))
        i.log.nightRereads = 2
        XCTAssertEqual(decide(i), .wait(.nightNotSettled))
        i.log.nightRereads = 3
        XCTAssertEqual(decide(i), .send)
    }

    func testSyncRunningWaits() {
        var i = ready(); i.syncRunning = true
        XCTAssertEqual(decide(i), .wait(.syncRunning))
        i.syncRunning = false
        XCTAssertEqual(decide(i), .send)
    }

    func testInFlightWaits() {
        var i = ready(); i.inFlight = true
        XCTAssertEqual(decide(i), .wait(.inFlight))
    }

    func testSampleModeWaits() {
        var i = ready(); i.sampleMode = true
        XCTAssertEqual(decide(i), .wait(.sampleMode))
    }

    /// Never from the background: whatever else holds, an app that is not on screen never sends, and
    /// never records a skip either.
    func testBackgroundNeverSends() {
        for lastNight in ["recorded", "missing"] {
            for hasKey in [true, false] {
                var i = ready(); i.onScreen = false; i.lastNight = lastNight; i.hasKey = hasKey
                XCTAssertEqual(decide(i), .wait(.notOnScreen))
            }
        }
    }

    /// Before the wake time, a build with no model and no key waits; it records no `model_not_set` skip.
    func testModelAndKeyOnlyCheckedWhenOtherwiseSending() {
        var i = ready("2026-11-19T07:00")
        i.modelID = nil
        i.hasKey = false
        XCTAssertEqual(decide(i), .wait(.outsideHours))
        i.now = t("2026-11-19T07:40")
        i.log.nightEndBeforeReread = nil
        i.log.nightRereads = 0
        XCTAssertEqual(decide(i), .wait(.nightNotSettled))
        i.log.nightEndBeforeReread = i.night.end
        XCTAssertEqual(decide(i), .skip("model_not_set"))
        i.modelID = "test-model"
        XCTAssertEqual(decide(i), .skip("key_missing"))
    }

    /// The clock set back behind the last send: no request until it is 6 hours past that send again.
    func testClockSetBack() {
        var i = ready(); i.lastSentAt = t("2026-11-19T09:00")
        XCTAssertEqual(decide(i), .wait(.tooSoon))
        i.lastSentAt = t("2026-11-20T08:00")
        XCTAssertEqual(decide(i), .wait(.tooSoon))
    }

    /// Rule 7: 6 hours since the last send, counted across midnight, and never a second send on the same
    /// local day even when that send was more than 6 hours ago.
    func testSixHoursSinceLastSend() {
        // A 05:00 wake time and a send at 23:30 the evening before (after travel, say): the morning
        // waits until 05:30.
        let early = AutoSyncPolicy.forWake(5 * 60, calendar: cal())
        var i = ready("2026-11-19T05:29")
        i.log.lastFullSync = t("2026-11-19T05:01")
        i.log.yesterdaysStepsReadAt = t("2026-11-19T05:01")
        i.night = .ended(t("2026-11-19T04:40"))
        i.log.nightEndBeforeReread = t("2026-11-19T04:40")
        i.lastSentAt = t("2026-11-18T23:30")
        XCTAssertEqual(decide(i, early), .wait(.tooSoon))
        i.now = t("2026-11-19T05:30")
        XCTAssertEqual(decide(i, early), .send)
        // 6 hours ago, but earlier the same local day: still waits.
        var j = ready(); j.lastSentAt = t("2026-11-19T02:21")
        XCTAssertEqual(decide(j), .wait(.tooSoon))
        j.lastSentAt = t("2026-11-19T00:00")
        XCTAssertEqual(decide(j), .wait(.tooSoon))
        j.lastSentAt = t("2026-11-18T23:59")
        XCTAssertEqual(decide(j), .send)
        j.lastSentAt = nil
        XCTAssertEqual(decide(j), .send)
    }

    func testAfter2200() {
        XCTAssertEqual(decide(ready("2026-11-19T21:59")), .send)
        XCTAssertEqual(decide(ready("2026-11-19T22:00")), .wait(.outsideHours))
        XCTAssertEqual(decide(ready("2026-11-19T23:59")), .wait(.outsideHours))
    }

    /// After a change of time zone the stored night no longer ends at the kept moment, so the night is
    /// read once more before anything is sent.
    func testTimeZoneChangeWaitsForReRead() {
        let ny = TimeZone(identifier: "America/New_York")!
        let east = AutoSyncPolicy.forWake(nil, calendar: cal(ny))
        var i = ready()
        i.now = t("2026-11-19T09:21", ny)
        i.night = .ended(t("2026-11-19T07:10", ny))   // the same wall-clock end, an hour earlier in fact
        XCTAssertEqual(decide(i, east), .wait(.nightNotSettled))
        i.log.nightRereads = 2
        i.log.nightEndBeforeReread = i.night.end
        XCTAssertEqual(decide(i, east), .send)
    }

    /// The morning the clocks go back (2026-11-01 in Chicago): the hours and the day are as usual.
    func testDaylightSavingMorning() {
        let end = t("2026-11-01T07:10")
        let log = PhoneSyncLog(lastFullSync: t("2026-11-01T07:31"), yesterdaysStepsReadAt: t("2026-11-01T07:31"),
                               nightRereads: 1, nightTriedAt: t("2026-11-01T08:20"), nightEndBeforeReread: end)
        var i = ready()
        i.log = log
        i.night = .ended(end)
        i.lastSentAt = t("2026-10-31T08:21")
        i.now = t("2026-11-01T07:29")
        XCTAssertEqual(decide(i), .wait(.outsideHours))
        i.now = t("2026-11-01T08:21")
        XCTAssertEqual(decide(i), .send)
        // Rule 7 counts real hours, not the clock's: from 23:40 to 04:41 across the night the clocks go
        // back is 6 hours and a minute.
        i.lastSentAt = t("2026-10-31T23:40")
        i.now = t("2026-11-01T04:39")
        XCTAssertEqual(decide(i), .wait(.tooSoon))
        i.now = t("2026-11-01T04:41")
        XCTAssertEqual(decide(i), .wait(.outsideHours))
    }

    /// A skip is not a try: a day whose night was missing at first sends once the facts change.
    func testSkipIsNotATry() {
        var ledger = PhoneNoteLedger()
        var i = ready()
        i.lastNight = "partial"
        XCTAssertEqual(decide(i), .skip("nothing_to_send"))
        ledger.recordSkip(day: "2026-11-19", facts: "{\"last_night\":\"partial\"}", values: "{}", plain: "Plain.",
                          reason: "nothing_to_send")
        i.lastNight = "recorded"
        i.sentToday = ledger.sentToday(day: "2026-11-19")
        i.lastSentAt = ledger.lastSentAt
        XCTAssertEqual(decide(i), .send)
        XCTAssertTrue(ledger.recordSending(day: "2026-11-19", facts: "{\"last_night\":\"recorded\"}", values: "{}",
                                           plain: "Plain.", payload: "Phrases.\n", instructions: "Instructions.",
                                           model: "test-model", sentAt: "2026-11-19T08:21", now: i.now))
        i.sentToday = ledger.sentToday(day: "2026-11-19")
        i.lastSentAt = ledger.lastSentAt
        XCTAssertEqual(decide(i), .wait(.doneToday))
        // The next day starts with no record.
        i.sentToday = ledger.sentToday(day: "2026-11-20")
        i.now = t("2026-11-20T08:21")
        i.log.lastFullSync = t("2026-11-20T07:31")
        i.log.yesterdaysStepsReadAt = t("2026-11-20T07:31")
        i.night = .ended(t("2026-11-20T07:10"))
        i.log.nightEndBeforeReread = t("2026-11-20T07:10")
        XCTAssertEqual(decide(i), .send)
    }
}

/// A 06:30 wake time.
private let earlyPolicy = AutoSyncPolicy.forWake(6 * 60 + 30, calendar: cal())

/// A ready morning on `day` at `time` for a 06:30 wake time (the full pull at 06:31, the night, ended
/// 06:10, read once more at 07:20 and unchanged), with the ledger's answers for rules 6 and 7.
private func readyMorning(_ day: String, _ time: String, _ ledger: PhoneNoteLedger) -> NoteWordingInputs {
    let end = t("\(day)T06:10")
    var i = ready("\(day)T\(time)")
    i.log = PhoneSyncLog(lastGoodSync: t("\(day)T07:20"), lastFullSync: t("\(day)T06:31"),
                         lastAttempt: t("\(day)T07:20"), stepsReadAt: t("\(day)T07:20"),
                         yesterdaysStepsReadAt: t("\(day)T06:31"), nightRereads: 1,
                         nightTriedAt: t("\(day)T07:20"), nightEndBeforeReread: end)
    i.night = .ended(end)
    i.sentToday = ledger.sentToday(day: day)
    i.lastSentAt = ledger.lastSentAt
    return i
}

/// The 08:21 send of 2026-11-19, saved to the ledger file at `url`.
private func sentAt0821(savedTo url: URL) throws -> PhoneNoteLedger {
    var ledger = PhoneNoteLedger()
    XCTAssertEqual(NoteWordingPolicy.decide(readyMorning("2026-11-19", "08:21", ledger), policy: earlyPolicy), .send)
    XCTAssertTrue(ledger.recordSending(day: "2026-11-19", facts: "{\"last_night\":\"recorded\"}", values: "{}",
                                       plain: "Plain.", payload: "Phrases.\n", instructions: "Instructions.",
                                       model: "test-model", sentAt: "2026-11-19T08:21", now: t("2026-11-19T08:21")))
    try ledger.save(to: url)
    return ledger
}

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("note-policy-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private struct ReadFailed: Error {}

/// The ledger file and rule 7 together (spec 3.10): a file that gives no ledger can never cause a second
/// request that day, and does not hold the next morning.
final class NoteLedgerFailureTests: XCTestCase {
    /// Sent at 08:21, the file damaged and loaded at 09:00, a ready morning at 15:00 the same day: no
    /// second request.
    func testDamagedFileNeverGivesASecondSendThatDay() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(PhoneNoteLedger.fileName)
        let sent = try sentAt0821(savedTo: url)
        XCTAssertEqual(NoteWordingPolicy.decide(readyMorning("2026-11-19", "15:00", sent), policy: earlyPolicy),
                       .wait(.doneToday))
        try Data("not json".utf8).write(to: url)
        let loaded = PhoneNoteLedger.load(from: url, now: t("2026-11-19T09:00"))
        XCTAssertEqual(loaded.loadProblem, .damaged(Data("not json".utf8)))
        XCTAssertFalse(loaded.sentToday(day: "2026-11-19"))
        for time in ["15:00", "15:01", "21:59"] {
            XCTAssertEqual(NoteWordingPolicy.decide(readyMorning("2026-11-19", time, loaded), policy: earlyPolicy),
                           .wait(.tooSoon), time)
        }
    }

    /// The same with a file that is there but cannot be read at 09:00: no second request, and the good
    /// file is not written over.
    func testUnreadableFileNeverGivesASecondSendThatDay() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(PhoneNoteLedger.fileName)
        let sent = try sentAt0821(savedTo: url)
        let bytes = try Data(contentsOf: url)
        let loaded = PhoneNoteLedger.load(from: url, now: t("2026-11-19T09:00"), read: { _ in throw ReadFailed() })
        XCTAssertEqual(loaded.loadProblem, .unreadable)
        for time in ["15:00", "15:01", "21:59"] {
            XCTAssertEqual(NoteWordingPolicy.decide(readyMorning("2026-11-19", time, loaded), policy: earlyPolicy),
                           .wait(.tooSoon), time)
        }
        XCTAssertThrowsError(try loaded.save(to: url)) { error in
            XCTAssertEqual(error as? PhoneNoteLedger.SaveError, .unreadableAtLoad)
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: PhoneNoteLedger.damagedCopyURL(for: url).path))
        XCTAssertEqual(PhoneNoteLedger.load(from: url, now: t("2026-11-19T15:00")), sent)
    }

    /// A load failure at 23:30 after the 08:21 send does not hold the next morning: at 07:45 the next
    /// day, more than 6 hours later and on another day, a ready morning sends.
    func testLateLoadFailureDoesNotBlockTheNextMorning() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(PhoneNoteLedger.fileName)
        _ = try sentAt0821(savedTo: url)
        let unreadable = PhoneNoteLedger.load(from: url, now: t("2026-11-19T23:30"), read: { _ in throw ReadFailed() })
        try Data("not json".utf8).write(to: url)
        let damaged = PhoneNoteLedger.load(from: url, now: t("2026-11-19T23:30"))
        for loaded in [unreadable, damaged] {
            XCTAssertNotNil(loaded.loadProblem)
            XCTAssertEqual(loaded.lastSentAt, t("2026-11-19T23:30"))
            XCTAssertEqual(NoteWordingPolicy.decide(readyMorning("2026-11-20", "07:45", loaded), policy: earlyPolicy),
                           .send)
        }
    }
}

final class NoteSelfTestRuleTests: XCTestCase {
    private func test(_ at: String, _ reason: String = "key_rejected") -> SelfTestRecord {
        SelfTestRecord(at: at, reason: reason)
    }

    func testFiveTestsADay() {
        let now = t("2026-11-19T21:00")
        var tests = [test("2026-11-18T09:00"), test("2026-11-18T09:01"), test("2026-11-18T09:02")]
        for minute in 0..<4 {
            tests.append(test("2026-11-19T08:0\(minute)"))
            XCTAssertTrue(NoteWordingPolicy.mayTest(tests: tests, inFlight: false, now: now, calendar: cal()))
        }
        tests.append(test("2026-11-19T08:05", "ok"))
        XCTAssertFalse(NoteWordingPolicy.mayTest(tests: tests, inFlight: false, now: now, calendar: cal()))
        // The next day starts again.
        XCTAssertTrue(NoteWordingPolicy.mayTest(tests: tests, inFlight: false, now: t("2026-11-20T00:01"), calendar: cal()))
        XCTAssertEqual(Wording.noteReason("too_many_tests"), "You have tried the test 5 times today. Try again tomorrow.")
    }

    func testNoSecondTestWhileOneRuns() {
        XCTAssertTrue(NoteWordingPolicy.mayTest(tests: [], inFlight: false, now: t("2026-11-19T08:00"), calendar: cal()))
        XCTAssertFalse(NoteWordingPolicy.mayTest(tests: [], inFlight: true, now: t("2026-11-19T08:00"), calendar: cal()))
    }

    /// Tests count by the local day they ran on, in the phone's own time zone.
    func testTestsCountByTheLocalDay() {
        let tests = (0..<5).map { test("2026-11-19T23:5\($0)") }
        XCTAssertFalse(NoteWordingPolicy.mayTest(tests: tests, inFlight: false, now: t("2026-11-19T23:59"), calendar: cal()))
        XCTAssertTrue(NoteWordingPolicy.mayTest(tests: tests, inFlight: false, now: t("2026-11-20T00:00"), calendar: cal()))
    }
}
