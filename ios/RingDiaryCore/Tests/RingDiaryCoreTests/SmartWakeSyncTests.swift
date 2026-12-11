import Foundation
import XCTest
@testable import RingDiaryCore

// Opening the app and Sync now in the early morning and by day (`SmartWakeSync`), without Bluetooth. Times
// are made up, in Chicago; the wake time is 07:30 unless a test says otherwise.

private let tz = TimeZone(identifier: "America/Chicago")!

private func cal() -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = tz
    return c
}

private func t(_ text: String) -> Date {
    WallClock.date(text, timeZone: tz)!
}

private let policy = AutoSyncPolicy(calendar: cal())

/// An ordinary yesterday: the morning's full pull at 07:40, the last sync at 21:51.
private let yesterday = PhoneSyncLog(lastGoodSync: t("2026-11-19T21:51"), lastFullSync: t("2026-11-19T07:40"),
                                     lastAttempt: t("2026-11-19T21:51"), stepsReadAt: t("2026-11-19T21:51"),
                                     yesterdaysStepsReadAt: t("2026-11-19T07:40"))

/// `log` after a whole sync that is not the full pull and not an early read on opening the app (Sync now,
/// an automatic sync), started at `at`.
private func wholeSync(_ log: PhoneSyncLog, at: String, night: PhoneSyncLog.NightReply,
                       nightEndBefore: Date? = nil) -> PhoneSyncLog {
    log.recording(.complete, full: false, startedAt: t(at), heldBySystem: false, stepsRead: true,
                  yesterdaysStepsRead: true, night: night, nightEndBefore: nightEndBefore)
}

/// `log` after an early read on opening the app (`openedEarly`), started at `at`: the full pull when
/// `full`, otherwise a sync of today with yesterday's steps.
private func earlyRead(_ log: PhoneSyncLog, at: String, night: PhoneSyncLog.NightReply,
                       outcome: PhoneSyncLog.Outcome = .complete, full: Bool = false,
                       nightEndBefore: Date? = nil) -> PhoneSyncLog {
    log.recording(outcome, full: full, startedAt: t(at), heldBySystem: false, stepsRead: outcome != .failed,
                  yesterdaysStepsRead: outcome != .failed, openedEarly: true, night: night,
                  nightEndBefore: nightEndBefore)
}

final class SmartWakeEarlyMorningTests: XCTestCase {

    func testOpeningTheAppEarlyRunsOneWholeSyncThatReadsLastNight() {
        let now = t("2026-11-20T06:15")
        // The rule for every other hour: a steps-only read, and the night is left alone.
        XCTAssertEqual(policy.openSync(yesterday, now: now, night: .missing), .stepsOnly)
        XCTAssertFalse(policy.rereadsNight(yesterday, now: now, night: .missing))
        // Early in the morning: a whole sync that reads last night, with today's and yesterday's steps (it
        // is not the full pull).
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: yesterday, now: now, night: .missing), .sync)
        XCTAssertTrue(SmartWakeSync.shouldReadNight(policy: policy, log: yesterday, now: now, night: .missing,
                                                    userActive: true))
        XCTAssertEqual(policy.scope(yesterday, now: now), .todayAndYesterday)
        // It counts as a try to read the night.
        let tried = earlyRead(yesterday, at: "2026-11-20T06:15", night: .incomplete)
        XCTAssertEqual(tried.nightTriedAt, now)
        XCTAssertEqual(tried.nightRereads, 1)
        XCTAssertTrue(SmartWakeSync.triedNightToday(policy: policy, log: tried, now: t("2026-11-20T06:50")))
    }

    func testTheEarlyReadLeavesTheMorningsFullPullAtTheWakeTime() {
        let early = earlyRead(yesterday, at: "2026-11-20T06:15", night: .whole)
        let night = NightOnPhone.ended(t("2026-11-20T06:05"))
        // Recorded as a whole sync, but for the last good sync the automatic syncs count from.
        XCTAssertEqual(early.lastGoodSync, t("2026-11-19T21:51"))
        XCTAssertEqual(early.lastAttempt, t("2026-11-20T06:15"))
        XCTAssertEqual(early.stepsReadAt, t("2026-11-20T06:15"))
        XCTAssertEqual(early.yesterdaysStepsReadAt, t("2026-11-20T06:15"))
        XCTAssertEqual(early.lastFullSync, t("2026-11-19T07:40"))
        // So the morning's full pull comes at the wake time, as on any morning.
        XCTAssertEqual(policy.nextAutoSync(early, now: t("2026-11-20T06:20")), t("2026-11-20T07:30"))
        XCTAssertTrue(policy.isDue(early, now: t("2026-11-20T07:30")))
        XCTAssertEqual(policy.scope(early, now: t("2026-11-20T07:30")), .full)
        // Until it is done, the reminder and the widget say last night is not in, as before.
        XCTAssertFalse(policy.lastNightSynced(early, now: t("2026-11-20T07:29"), nightEnd: night.end))
        XCTAssertTrue(policy.reminderDates(early, now: t("2026-11-20T07:29"), nightEnd: night.end, days: 1)
            .contains(t("2026-11-20T08:30")))
        // The pull starts the morning's reads of the night again, as any complete full pull does.
        let pulled = early.recording(.complete, full: true, startedAt: t("2026-11-20T07:30"), heldBySystem: false,
                                     stepsRead: true, yesterdaysStepsRead: true, night: .whole)
        XCTAssertEqual(pulled.nightRereads, 0)
        XCTAssertNil(pulled.nightTriedAt)
        XCTAssertTrue(policy.lastNightSynced(pulled, now: t("2026-11-20T07:35"), nightEnd: night.end))
        XCTAssertEqual(policy.nextAutoSync(pulled, now: t("2026-11-20T07:35")), t("2026-11-20T13:30"))
        // A failed early try leaves it there too.
        let failed = earlyRead(yesterday, at: "2026-11-20T06:15", night: .incomplete, outcome: .failed)
        XCTAssertEqual(policy.nextAutoSync(failed, now: t("2026-11-20T06:20")), t("2026-11-20T07:30"))
        // Also one just before the wake time: it does not make the automatic sync wait the 30 minutes a
        // failed automatic sync or Sync now would.
        let lateFailed = earlyRead(yesterday, at: "2026-11-20T07:20", night: .incomplete, outcome: .failed)
        XCTAssertFalse(lateFailed.lastAttemptFailed)
        XCTAssertEqual(policy.nextAutoSync(lateFailed, now: t("2026-11-20T07:25")), t("2026-11-20T07:30"))
        let failedSyncNow = yesterday.recording(.failed, full: false, startedAt: t("2026-11-20T07:20"),
                                                heldBySystem: false)
        XCTAssertTrue(failedSyncNow.lastAttemptFailed)
        XCTAssertEqual(policy.nextAutoSync(failedSyncNow, now: t("2026-11-20T07:25")), t("2026-11-20T07:50"))
        // Sync now at 06:15 counts for the automatic syncs, as it always has: the morning's sync comes 6
        // hours later, or when the app is opened after the wake time.
        let syncNow = wholeSync(yesterday, at: "2026-11-20T06:15", night: .whole)
        XCTAssertEqual(policy.nextAutoSync(syncNow, now: t("2026-11-20T06:20")), t("2026-11-20T12:15"))
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: syncNow, now: t("2026-11-20T08:00"), night: night),
                       .sync)
        XCTAssertEqual(policy.scope(syncNow, now: t("2026-11-20T08:00")), .full)
    }

    func testAMissingNightGetsOneEarlyReadAMorningNotOneAtEveryOpen() {
        // The ring was not worn: the 06:15 read reached it and brought no night back.
        let tried = earlyRead(yesterday, at: "2026-11-20T06:15", night: .incomplete)
        for time in ["2026-11-20T06:50", "2026-11-20T07:00", "2026-11-20T07:29"] {
            XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: tried, now: t(time), night: .missing),
                           .stepsOnly, time)
        }
        // A try that reached the ring and then dropped counts as well.
        let dropped = earlyRead(yesterday, at: "2026-11-20T06:15", night: .incomplete, outcome: .failed)
        XCTAssertEqual(dropped.nightTriedAt, t("2026-11-20T06:15"))
        XCTAssertNotEqual(SmartWakeSync.openSync(policy: policy, log: dropped, now: t("2026-11-20T06:50"),
                                                 night: .missing), .sync)
        // A complete full pull today counts as a try too.
        let pulled = yesterday.recording(.complete, full: true, startedAt: t("2026-11-20T05:00"),
                                         heldBySystem: false, stepsRead: true, yesterdaysStepsRead: true)
        XCTAssertTrue(SmartWakeSync.triedNightToday(policy: policy, log: pulled, now: t("2026-11-20T06:00")))
        XCTAssertNotEqual(SmartWakeSync.openSync(policy: policy, log: pulled, now: t("2026-11-20T06:00"),
                                                 night: .missing), .sync)
        // Sync now still reads the night, 45 minutes after the last try: the person asked.
        XCTAssertTrue(SmartWakeSync.shouldReadNight(policy: policy, log: tried, now: t("2026-11-20T07:00"),
                                                    night: .missing, userActive: true))
    }

    func testAnEarlyFullPullThatDidNotComeInWholeIsNotRunAgainAtEveryOpen() {
        // No complete full pull since yesterday's wake time (yesterday's last sync came back partial), so
        // the early read is the full pull.
        let missed = PhoneSyncLog(lastGoodSync: t("2026-11-19T21:51"), lastFullSync: t("2026-11-18T07:40"),
                                  lastAttempt: t("2026-11-19T21:51"), stepsReadAt: t("2026-11-19T21:51"))
        let now = t("2026-11-20T06:15")
        XCTAssertEqual(policy.scope(missed, now: now), .full)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: missed, now: now, night: .missing), .sync)
        // One that did not come in whole counts as the morning's try.
        let partial = earlyRead(missed, at: "2026-11-20T06:15", night: .incomplete, outcome: .partial, full: true)
        XCTAssertEqual(partial.lastFullSync, t("2026-11-18T07:40"))
        XCTAssertEqual(partial.nightTriedAt, now)
        XCTAssertEqual(partial.nightRereads, 1)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: partial, now: t("2026-11-20T06:50"),
                                              night: .missing), .stepsOnly)
        XCTAssertEqual(policy.nextAutoSync(partial, now: t("2026-11-20T06:50")), t("2026-11-20T07:30"))
        // One that did is a full pull like any other, and the morning's full pull still comes at the wake
        // time.
        let whole = earlyRead(missed, at: "2026-11-20T06:15", night: .whole, full: true)
        XCTAssertEqual(whole.lastFullSync, now)
        XCTAssertEqual(whole.nightRereads, 0)
        XCTAssertNil(whole.nightTriedAt)
        XCTAssertEqual(whole.lastGoodSync, t("2026-11-19T21:51"))
        XCTAssertEqual(policy.nextAutoSync(whole, now: t("2026-11-20T06:20")), t("2026-11-20T07:30"))
        XCTAssertEqual(policy.scope(whole, now: t("2026-11-20T07:30")), .full)
        // The reminder and the widget count it as last night being in when it came after the night the
        // ring recorded had ended, as they count a full pull by Sync now at that hour; otherwise they wait
        // for the pull at the wake time.
        XCTAssertTrue(policy.lastNightSynced(whole, now: t("2026-11-20T06:20"), nightEnd: t("2026-11-20T06:05")))
        XCTAssertFalse(policy.lastNightSynced(whole, now: t("2026-11-20T06:40"), nightEnd: t("2026-11-20T06:25")))
        XCTAssertFalse(policy.lastNightSynced(partial, now: t("2026-11-20T06:20"), nightEnd: t("2026-11-20T06:05")))
    }

    func testAnEarlyTryThatDidNotReachTheRingIsTriedAgainAfterFiveMinutes() {
        let failed = yesterday.recording(.failed, full: false, startedAt: t("2026-11-20T06:15"), heldBySystem: false,
                                         openedEarly: true)
        XCTAssertNil(failed.nightTriedAt)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: failed, now: t("2026-11-20T06:19"),
                                              night: .missing), .noSync)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: failed, now: t("2026-11-20T06:20"),
                                              night: .missing), .sync)
    }

    func testTheEarlyMorningStartsAt0400AndEndsAtTheWakeTime() {
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: yesterday, now: t("2026-11-20T03:59"),
                                              night: .missing), .stepsOnly)
        XCTAssertFalse(SmartWakeSync.shouldReadNight(policy: policy, log: yesterday, now: t("2026-11-20T03:59"),
                                                     night: .missing, userActive: true))
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: yesterday, now: t("2026-11-20T04:00"),
                                              night: .missing), .sync)
        XCTAssertTrue(SmartWakeSync.shouldReadNight(policy: policy, log: yesterday, now: t("2026-11-20T04:00"),
                                                    night: .missing, userActive: true))
        for wake in AutoSyncPolicy.wakeChoices {
            let p = AutoSyncPolicy.forWake(wake, calendar: cal())
            let w = p.wake(on: t("2026-11-20T12:00"))
            XCTAssertFalse(SmartWakeSync.isInEarlyWakeWindow(policy: p, now: t("2026-11-20T03:59")), "\(wake)")
            XCTAssertTrue(SmartWakeSync.isInEarlyWakeWindow(policy: p, now: t("2026-11-20T04:00")), "\(wake)")
            XCTAssertTrue(SmartWakeSync.isInEarlyWakeWindow(policy: p, now: w.addingTimeInterval(-60)), "\(wake)")
            XCTAssertFalse(SmartWakeSync.isInEarlyWakeWindow(policy: p, now: w), "\(wake)")
            // From the wake time on, the morning's full pull is due.
            XCTAssertEqual(SmartWakeSync.openSync(policy: p, log: yesterday, now: w, night: .missing), .sync, "\(wake)")
            XCTAssertEqual(p.scope(yesterday, now: w), .full, "\(wake)")
        }
    }

    func testNoEarlyReadForAStoredOrUnknownNightWhileHeldOrJustAfterATry() {
        let now = t("2026-11-20T06:15")
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: yesterday, now: now,
                                              night: .ended(t("2026-11-20T05:50"))), .stepsOnly)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: yesterday, now: now, night: .unknown), .stepsOnly)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: yesterday, now: now), .stepsOnly)
        XCTAssertFalse(SmartWakeSync.shouldReadNight(policy: policy, log: yesterday, now: now, night: .unknown,
                                                     userActive: true))
        var held = yesterday
        held.heldBySystemAt = t("2026-11-20T05:00")
        held.lastAttempt = t("2026-11-20T05:00")
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: held, now: now, night: .missing), .noSync)
        var justTried = yesterday
        justTried.lastAttempt = t("2026-11-20T06:12")
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: justTried, now: now, night: .missing), .noSync)
        // Today's steps fresh: the early read runs all the same, the night is what it is for.
        let stepsRead = yesterday.recording(.complete, full: false, startedAt: t("2026-11-20T06:00"),
                                            heldBySystem: false, stepsRead: true, yesterdaysStepsRead: true,
                                            stepsOnly: true)
        XCTAssertEqual(policy.openSync(stepsRead, now: now, night: .missing), .noSync)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: stepsRead, now: now, night: .missing), .sync)
    }

    func testOnlyASyncThePersonStartedReadsTheNightEarly() {
        let now = t("2026-11-20T06:15")
        XCTAssertFalse(SmartWakeSync.shouldReadNight(policy: policy, log: yesterday, now: now, night: .missing,
                                                     userActive: false))
        XCTAssertTrue(SmartWakeSync.shouldReadNight(policy: policy, log: yesterday, now: now, night: .missing,
                                                    userActive: true))
    }

    func testSyncNowEarlyReadsAMissingNightAgainNoSoonerThan45MinutesAfterTheLastTry() {
        // 05:00: Sync now reached the ring and brought no night back.
        let first = wholeSync(yesterday, at: "2026-11-20T05:00", night: .incomplete)
        XCTAssertFalse(SmartWakeSync.shouldReadNight(policy: policy, log: first, now: t("2026-11-20T05:44"),
                                                     night: .missing, userActive: true))
        XCTAssertTrue(SmartWakeSync.shouldReadNight(policy: policy, log: first, now: t("2026-11-20T05:45"),
                                                    night: .missing, userActive: true))
        // The same after an early read on opening the app.
        let early = earlyRead(yesterday, at: "2026-11-20T05:00", night: .incomplete)
        XCTAssertFalse(SmartWakeSync.shouldReadNight(policy: policy, log: early, now: t("2026-11-20T05:44"),
                                                     night: .missing, userActive: true))
        XCTAssertTrue(SmartWakeSync.shouldReadNight(policy: policy, log: early, now: t("2026-11-20T05:45"),
                                                    night: .missing, userActive: true))
        // And after a complete full pull (one after a morning with none).
        let pulled = yesterday.recording(.complete, full: true, startedAt: t("2026-11-20T05:00"),
                                         heldBySystem: false, stepsRead: true, yesterdaysStepsRead: true)
        XCTAssertFalse(SmartWakeSync.shouldReadNight(policy: policy, log: pulled, now: t("2026-11-20T05:44"),
                                                     night: .missing, userActive: true))
        XCTAssertTrue(SmartWakeSync.shouldReadNight(policy: policy, log: pulled, now: t("2026-11-20T05:45"),
                                                    night: .missing, userActive: true))
    }

    func testSyncNowEarlyReadsAStoredNightAgainOnlyWhileItGrows() {
        // 05:00: the first read brings a night that ends at 04:55 (the person got up, then slept again).
        let first = wholeSync(yesterday, at: "2026-11-20T05:00", night: .whole, nightEndBefore: nil)
        let short = NightOnPhone.ended(t("2026-11-20T04:55"))
        XCTAssertFalse(SmartWakeSync.shouldReadNight(policy: policy, log: first, now: t("2026-11-20T05:44"),
                                                     night: short, userActive: true))
        XCTAssertTrue(SmartWakeSync.shouldReadNight(policy: policy, log: first, now: t("2026-11-20T05:45"),
                                                    night: short, userActive: true))
        // 05:45: the night now ends at 05:40; the next read at 06:30 leaves it there: the night is over.
        let second = wholeSync(first, at: "2026-11-20T05:45", night: .whole, nightEndBefore: t("2026-11-20T04:55"))
        let longer = NightOnPhone.ended(t("2026-11-20T05:40"))
        XCTAssertTrue(SmartWakeSync.shouldReadNight(policy: policy, log: second, now: t("2026-11-20T06:30"),
                                                    night: longer, userActive: true))
        let third = wholeSync(second, at: "2026-11-20T06:30", night: .whole, nightEndBefore: t("2026-11-20T05:40"))
        XCTAssertFalse(SmartWakeSync.shouldReadNight(policy: policy, log: third, now: t("2026-11-20T07:20"),
                                                     night: longer, userActive: true))
        // A night stored some other way (history brought in from the Mac) is read once more.
        XCTAssertTrue(SmartWakeSync.shouldReadNight(policy: policy, log: yesterday, now: t("2026-11-20T06:15"),
                                                    night: .ended(t("2026-11-20T05:50")), userActive: true))
        // A stored night that ended on another day (a change of time zone) is left alone, as in
        // `rereadsNight`.
        XCTAssertFalse(SmartWakeSync.shouldReadNight(policy: policy, log: yesterday, now: t("2026-11-20T06:15"),
                                                     night: .ended(t("2026-11-19T23:00")), userActive: true))
    }
}

final class SmartWakeDaytimeTests: XCTestCase {

    /// The morning's full pull at 07:35, then a read of the night at 08:25 that left it as it was (so the
    /// night is over and is not read again).
    private let morning: PhoneSyncLog = {
        let full = yesterday.recording(.complete, full: true, startedAt: t("2026-11-20T07:35"), heldBySystem: false,
                                       stepsRead: true, yesterdaysStepsRead: true, night: .whole)
        return wholeSync(full, at: "2026-11-20T08:25", night: .whole, nightEndBefore: t("2026-11-20T07:10"))
    }()
    private let settled = NightOnPhone.ended(t("2026-11-20T07:10"))

    func testOpeningTheAppByDayRunsAWholeSyncWhenTheLastIsThreeHoursOld() {
        XCTAssertFalse(policy.rereadsNight(morning, now: t("2026-11-20T11:25"), night: settled))
        // 2 h 59 min after the last whole sync: steps only, as before.
        XCTAssertEqual(policy.openSync(morning, now: t("2026-11-20T11:24"), night: settled), .stepsOnly)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: morning, now: t("2026-11-20T11:24"),
                                              night: settled), .stepsOnly)
        // 3 hours: a whole sync of today.
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: morning, now: t("2026-11-20T11:25"),
                                              night: settled), .sync)
        XCTAssertEqual(policy.scope(morning, now: t("2026-11-20T11:25")), .todayOnly)
        XCTAssertFalse(SmartWakeSync.shouldReadNight(policy: policy, log: morning, now: t("2026-11-20T11:25"),
                                                     night: settled, userActive: true))
        // Like every whole sync by day, it moves the next automatic sync 6 hours on.
        let refreshed = wholeSync(morning, at: "2026-11-20T11:25", night: .notAsked)
        XCTAssertEqual(policy.nextAutoSync(refreshed, now: t("2026-11-20T11:30")), t("2026-11-20T17:25"))
        // Then the steps rule as before: nothing while today's steps are fresh, a steps read after that,
        // until the next 3 hours are up.
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: refreshed, now: t("2026-11-20T11:55"),
                                              night: settled), .noSync)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: refreshed, now: t("2026-11-20T11:56"),
                                              night: settled), .stepsOnly)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: refreshed, now: t("2026-11-20T14:24"),
                                              night: settled), .stepsOnly)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: refreshed, now: t("2026-11-20T14:25"),
                                              night: settled), .sync)
    }

    func testNoWholeSyncWhenTheStepsAreFreshHeldOrJustTried() {
        // A steps-only read at 11:00 leaves the last whole sync at 08:25 and makes the steps fresh.
        let read = morning.recording(.complete, full: false, startedAt: t("2026-11-20T11:00"), heldBySystem: false,
                                     stepsRead: true, stepsOnly: true)
        XCTAssertEqual(read.lastGoodSync, t("2026-11-20T08:25"))
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: read, now: t("2026-11-20T11:30"),
                                              night: settled), .noSync)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: read, now: t("2026-11-20T11:31"),
                                              night: settled), .sync)
        var held = morning
        held.heldBySystemAt = t("2026-11-20T10:00")
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: held, now: t("2026-11-20T12:00"),
                                              night: settled), .noSync)
        var justTried = morning
        justTried.lastAttempt = t("2026-11-20T11:58")
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: justTried, now: t("2026-11-20T12:00"),
                                              night: settled), .noSync)
    }

    func testAFailedTryHoldsTheWholeSyncBackForThirtyMinutes() {
        // At 11:30 a whole sync on opening the app reached the ring but did not finish. The last whole sync
        // stays at 08:25, so without the hold every open (at most every 5 minutes) would run another.
        let failed = morning.recording(.failed, full: false, startedAt: t("2026-11-20T11:30"), heldBySystem: false)
        XCTAssertTrue(failed.lastAttemptFailed)
        XCTAssertEqual(failed.lastGoodSync, t("2026-11-20T08:25"))
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: failed, now: t("2026-11-20T11:34"),
                                              night: settled), .noSync)
        // Until 12:00 opening the app reads only the steps, as it would without this rule.
        for time in ["2026-11-20T11:35", "2026-11-20T11:59"] {
            XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: failed, now: t(time), night: settled),
                           .stepsOnly, time)
        }
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: failed, now: t("2026-11-20T12:00"),
                                              night: settled), .sync)
        // A failed steps-only read holds it back the same way; one that worked does not.
        let stepsFailed = morning.recording(.failed, full: false, startedAt: t("2026-11-20T11:30"),
                                            heldBySystem: false, stepsOnly: true)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: stepsFailed, now: t("2026-11-20T11:35"),
                                              night: settled), .stepsOnly)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: stepsFailed, now: t("2026-11-20T12:00"),
                                              night: settled), .sync)
        let stepsRead = morning.recording(.complete, full: false, startedAt: t("2026-11-20T11:30"),
                                          heldBySystem: false, stepsRead: true, stepsOnly: true)
        XCTAssertFalse(stepsRead.lastAttemptFailed)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: stepsRead, now: t("2026-11-20T12:01"),
                                              night: settled), .sync)
    }

    func testFrom2200OnOpeningTheAppReadsOnlyTheSteps() {
        let evening = wholeSync(morning, at: "2026-11-20T18:00", night: .notAsked)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: evening, now: t("2026-11-20T21:59"),
                                              night: settled), .sync)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: evening, now: t("2026-11-20T22:00"),
                                              night: settled), .stepsOnly)
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: evening, now: t("2026-11-20T23:30"),
                                              night: settled), .stepsOnly)
        // After midnight, until 04:00, too.
        XCTAssertEqual(SmartWakeSync.openSync(policy: policy, log: evening, now: t("2026-11-21T02:00"),
                                              night: .missing), .stepsOnly)
        // The latest whole sync this rule starts (21:59) leaves the next morning's full pull at the wake time.
        let late = wholeSync(evening, at: "2026-11-20T21:59", night: .notAsked)
        XCTAssertEqual(policy.nextAutoSync(late, now: t("2026-11-20T22:30")), t("2026-11-21T07:30"))
    }

    func testAutomaticSyncsAreUnchanged() {
        // SmartWakeSync only answers what opening the app does; the automatic sync's time is the policy's,
        // and an automatic sync reads the night by `rereadsNight` alone.
        XCTAssertEqual(policy.nextAutoSync(morning, now: t("2026-11-20T11:25")), t("2026-11-20T14:25"))
        for time in ["2026-11-20T06:15", "2026-11-20T09:15", "2026-11-20T14:25"] {
            for night in [NightOnPhone.missing, settled, .unknown] {
                for log in [yesterday, morning] {
                    XCTAssertEqual(SmartWakeSync.shouldReadNight(policy: policy, log: log, now: t(time), night: night,
                                                                 userActive: false),
                                   policy.rereadsNight(log, now: t(time), night: night), "\(time) \(night)")
                }
            }
        }
    }
}

/// Whole days as the app lives them: the automatic syncs and the opens, each decided and recorded the way
/// `RingSyncModel` does (`syncAsOnOpening`, `ringCameIntoRange`, `runSync`, `finish`).
final class SmartWakeDayTests: XCTestCase {

    /// From 00:00 to 23:55 on `day`, every 5 minutes: an automatic sync when one is due (the ring in reach
    /// all day), then an open of the app at each of `opens`. A read that asks for last night at `at` gets
    /// `ringNight(at)` back. Returns what ran, as "05:00 early read" (a whole sync on opening the app
    /// before the wake time; ", night" when it asked for the night), "07:30 full pull", "08:15 whole,
    /// night", "10:00 steps", and the log at the end.
    private func aDay(_ day: String = "2026-11-20", opens: [String], from start: PhoneSyncLog = yesterday,
                      ringNight: (Date) -> NightOnPhone) -> (ran: [String], log: PhoneSyncLog) {
        var log = start
        var night = NightOnPhone.missing
        var ran: [String] = []
        let openTimes = Set(opens.map { t("\(day)T\($0)") })
        var now = t("\(day)T00:00")
        func clock(_ date: Date) -> String {
            let c = cal().dateComponents([.hour, .minute], from: date)
            return AutoSyncPolicy.clock(c.hour! * 60 + c.minute!)
        }
        func wholeSync(userActive: Bool, onOpening: Bool) {
            let early = onOpening && SmartWakeSync.isInEarlyWakeWindow(policy: policy, now: now)
            let scope = policy.scope(log, now: now)
            let full = scope == .full
            let again = SmartWakeSync.shouldReadNight(policy: policy, log: log, now: now, night: night,
                                                      userActive: userActive)
            let asked = full || again
            let before = night
            if asked { night = ringNight(now) }
            let reply = PhoneSyncLog.NightReply(planned: asked || early, reachedRing: true,
                                                nightsRead: asked && night != .missing ? 1 : 0)
            log = log.recording(.complete, full: full, startedAt: now, heldBySystem: false, stepsRead: true,
                                yesterdaysStepsRead: scope != .todayOnly, openedEarly: early, night: reply,
                                nightEndBefore: before.end)
            let kind = full ? "full pull" : early ? "early read" : "whole"
            ran.append("\(clock(now)) \(early && full ? "early full pull" : kind)\(asked && !full ? ", night" : "")")
        }
        while now < t("\(day)T23:59") {
            if policy.isDue(log, now: now) { wholeSync(userActive: false, onOpening: false) }
            if openTimes.contains(now) {
                switch SmartWakeSync.openSync(policy: policy, log: log, now: now, night: night) {
                case .sync:
                    wholeSync(userActive: true, onOpening: true)
                case .stepsOnly:
                    log = log.recording(.complete, full: false, startedAt: now, heldBySystem: false, stepsRead: true,
                                        yesterdaysStepsRead: policy.readsYesterdaysSteps(log, now: now),
                                        stepsOnly: true)
                    ran.append("\(clock(now)) steps")
                case .noSync:
                    break
                }
            }
            now = now.addingTimeInterval(300)
        }
        return (ran, log)
    }

    private let everyFewHours = ["05:00", "06:00", "07:00", "08:15", "10:00", "12:00", "14:00", "16:00", "18:00",
                                 "20:00", "21:30", "23:00"]

    func testAnEarlyRisersDay() {
        // Up at 04:50; the ring hands over a night that ended then.
        let day = aDay(opens: everyFewHours) { _ in .ended(t("2026-11-20T04:50")) }
        XCTAssertEqual(day.ran, ["05:00 early read, night", "06:00 steps", "07:00 steps", "07:30 full pull",
                                 "08:15 whole, night", "10:00 steps", "12:00 whole", "14:00 steps", "16:00 whole",
                                 "18:00 steps", "20:00 whole", "21:30 steps", "22:30 whole"])
        // The next morning's full pull is at the wake time.
        XCTAssertEqual(policy.nextAutoSync(day.log, now: t("2026-11-20T23:55")), t("2026-11-21T07:30"))
    }

    func testAnEarlyRisersDayWithNoNight() {
        // The ring was not worn in the night: no night all day. One early read, then the morning's full
        // pull, and the tries after it that the read-again rule allows, with the daytime syncs.
        let day = aDay(opens: everyFewHours) { _ in .missing }
        XCTAssertEqual(day.ran, ["05:00 early read, night", "06:00 steps", "07:00 steps", "07:30 full pull",
                                 "08:15 whole, night", "10:00 steps", "12:00 whole, night", "14:00 steps",
                                 "16:00 whole, night", "18:00 steps", "20:00 whole", "21:30 steps", "22:30 whole"])
        XCTAssertEqual(day.log.nightRereads, 3)
    }

    func testOpeningTheAppEveryTenMinutesBeforeTheWakeTimeReadsTheNightOnce() {
        // No night, and the app opened every 10 minutes from 05:00 to 07:20: one early read, then steps
        // whenever they are more than 30 minutes old, and the morning's full pull at the wake time. The
        // automatic syncs after it ask for the night again, as on any morning with no night.
        let opens = stride(from: 5 * 60, through: 7 * 60 + 20, by: 10).map { AutoSyncPolicy.clock($0) }
        let day = aDay(opens: opens) { _ in .missing }
        XCTAssertEqual(day.ran, ["05:00 early read, night", "05:40 steps", "06:20 steps", "07:00 steps",
                                 "07:30 full pull", "13:30 whole, night", "19:30 whole, night", "22:30 whole"])
    }

    func testOpeningTheAppEveryHourByDay() {
        // Up at 07:10, the app opened every hour from 08:00 to 23:00: a whole sync every 3 hours by day in
        // place of a steps read (and of the automatic syncs, which it keeps 6 hours away), none from
        // 22:00 on.
        let opens = stride(from: 8 * 60, through: 23 * 60, by: 60).map { AutoSyncPolicy.clock($0) }
        let day = aDay(opens: opens) { _ in .ended(t("2026-11-20T07:10")) }
        XCTAssertEqual(day.ran, ["07:30 full pull", "09:00 whole, night", "10:00 steps", "11:00 steps",
                                 "12:00 whole", "13:00 steps", "14:00 steps", "15:00 whole", "16:00 steps",
                                 "17:00 steps", "18:00 whole", "19:00 steps", "20:00 steps", "21:00 whole",
                                 "22:00 steps", "23:00 steps"])
        XCTAssertEqual(policy.nextAutoSync(day.log, now: t("2026-11-20T23:55")), t("2026-11-21T07:30"))
    }

    func testADayWithoutOpeningTheAppIsUnchanged() {
        // Only the automatic syncs: the morning's full pull, then every 6 hours, reading the night once more,
        // and the evening read that keeps the day's stress readings (the ring hands over today's only).
        let day = aDay(opens: []) { _ in .ended(t("2026-11-20T07:10")) }
        XCTAssertEqual(day.ran, ["07:30 full pull", "13:30 whole, night", "19:30 whole", "22:30 whole"])
    }
}
