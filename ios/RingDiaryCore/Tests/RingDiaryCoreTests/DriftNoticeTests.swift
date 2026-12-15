import XCTest
@testable import RingDiaryCore

final class DriftNoticeTests: XCTestCase {
    private func ok(on: Bool = true, day: String = "2026-12-13", nights: Int? = 3, last: String? = nil,
                    minute: Int = 9 * 60, wake: Int = 7 * 60 + 30) -> Bool {
        DriftNotice.shouldNotify(on: on, day: day, nights: nights, lastNotifiedDay: last,
                                 minuteOfDay: minute, wakeMinute: wake, snapshotDay: day)
    }

    func testOffByDefaultAndOnlyWithANudge() {
        XCTAssertFalse(ok(on: false))
        XCTAssertFalse(ok(nights: nil))
        XCTAssertFalse(ok(nights: 0))
        XCTAssertTrue(ok())
    }

    func testOnlyAtAWakingHour() {
        XCTAssertFalse(ok(minute: 3 * 60))            // a night-time sync
        XCTAssertFalse(ok(minute: 7 * 60 + 29))       // a minute before the wake time
        XCTAssertTrue(ok(minute: 7 * 60 + 30))
        XCTAssertTrue(ok(minute: 20 * 60 + 59))
        XCTAssertFalse(ok(minute: 21 * 60))
    }

    func testOncePerRunOfNights() {
        // Sent on day 3 of a run (12-13); the run continues on 12-14 (4 nights) and 12-15 (5 nights): no repeat.
        XCTAssertFalse(ok(day: "2026-12-13", nights: 3, last: "2026-12-13"))
        XCTAssertFalse(ok(day: "2026-12-14", nights: 4, last: "2026-12-13"))
        XCTAssertFalse(ok(day: "2026-12-15", nights: 5, last: "2026-12-13"))
        // The run ended and a new one reached 3 nights on 12-20 (it began 12-18): one new notification.
        XCTAssertTrue(ok(day: "2026-12-20", nights: 3, last: "2026-12-13"))
        // A new run that began the day after the last one sent.
        XCTAssertTrue(ok(day: "2026-12-16", nights: 3, last: "2026-12-13"))
        XCTAssertFalse(ok(day: "2026-12-15", nights: 3, last: "2026-12-13"))
    }

    func testAcrossAMonthAndAYearEnd() {
        XCTAssertFalse(ok(day: "2027-01-01", nights: 5, last: "2026-12-29"))
        XCTAssertTrue(ok(day: "2027-01-01", nights: 3, last: "2026-12-29"))
    }

    func testBadDaysSendNothingOrTreatTheLastAsMissing() {
        XCTAssertFalse(ok(day: "not a day"))
        XCTAssertTrue(ok(last: "garbled"))
    }

    func testWordsShowNoNumberOrCondition() {
        let words = [DriftNotice.title, DriftNotice.body, DriftNotice.switchLabel, DriftNotice.footer]
        let banned = try! NSRegularExpression(pattern:
            #"(?i)\b(diagnos\w*|disease\w*|illness\w*|ill|sick\w*|infect\w*|fever|covid|flu|treat\w*|symptom\w*|abnormal)\b"#)
        for t in words {
            XCTAssertNil(banned.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), t)
        }
        XCTAssertNil(DriftNotice.body.rangeOfCharacter(from: .decimalDigits))
        XCTAssertEqual(DriftNotice.id(day: "2026-12-13"), "drift-2026-12-13")
    }

    func testALongRunIsNotNotifiedAgainOnceItsCountStops() {
        // The nudge counts at most 14 nights: on day 17 of one run it still says 14. No repeat (Antigravity's note).
        XCTAssertFalse(ok(day: "2026-12-27", nights: 14, last: "2026-12-13"))
        XCTAssertFalse(ok(day: "2027-01-10", nights: 14, last: "2026-12-13"))
        // Turned on during a long run: one notice.
        XCTAssertTrue(ok(day: "2026-12-27", nights: 14, last: nil))
        XCTAssertEqual(DriftNotice.maxCountedNights, 14)
    }

    func testTheLockScreenWordsSayNothingAboutAChange() {
        XCTAssertEqual(DriftNotice.body, "Open the app to see your overnight summary.")
        XCTAssertTrue(DriftNotice.footer.contains("at least two of"))
    }

    func testTheDayIsSavedOnlyAfterIOSTookTheNotice() {
        var s = DriftNotice.Sending()
        XCTAssertTrue(s.begin(day: "2026-12-13"))
        XCTAssertEqual(s.finish(added: true), "2026-12-13")
        XCTAssertNil(s.inFlightDay)
    }

    func testARefusedNoticeIsTriedAgainAtTheNextRead() {
        var s = DriftNotice.Sending()
        XCTAssertTrue(s.begin(day: "2026-12-13"))
        XCTAssertNil(s.finish(added: false))
        // Nothing was saved, so shouldNotify still says yes, and the next read may send it.
        XCTAssertTrue(ok(day: "2026-12-13", nights: 3, last: nil))
        XCTAssertTrue(s.begin(day: "2026-12-13"))
        XCTAssertEqual(s.finish(added: true), "2026-12-13")
    }

    func test_N10_failedSubmissionOnNightThirteenCanRetryAtTheCap() {
        let day = "2026-12-13"
        var last: String? = "2026-10-24"
        XCTAssertTrue(DriftNotice.previousRunEnded(day: day, nights: 13, lastNotifiedDay: last))
        if DriftNotice.previousRunEnded(day: day, nights: 13, lastNotifiedDay: last) { last = nil }
        var sending = DriftNotice.Sending()
        XCTAssertTrue(ok(day: day, nights: 13, last: last))
        XCTAssertTrue(sending.begin(day: day))
        XCTAssertNil(sending.finish(added: false))
        XCTAssertTrue(ok(day: "2026-12-14", nights: 14, last: last))
        XCTAssertTrue(sending.begin(day: "2026-12-14"))
        last = sending.finish(added: true)
        XCTAssertFalse(ok(day: "2026-12-15", nights: 14, last: last))
        for count in [nil, 0, 2, 14, 15] as [Int?] {
            XCTAssertFalse(DriftNotice.previousRunEnded(day: day, nights: count, lastNotifiedDay: "2026-10-24"))
        }
        XCTAssertFalse(DriftNotice.previousRunEnded(day: day, nights: 13, lastNotifiedDay: "2026-12-01"))
    }

    func test_N10_recheckClockAndSnapshotWhenPermissionReturns() {
        func due(_ day: String, _ minute: Int, wake: Int = 420, nights: Int? = 3) -> Bool {
            DriftNotice.shouldNotify(on: true, day: day, nights: nights, lastNotifiedDay: nil,
                                     minuteOfDay: minute, wakeMinute: wake, snapshotDay: "2026-12-13")
        }
        XCTAssertTrue(due("2026-12-13", 20 * 60 + 59))
        XCTAssertFalse(due("2026-12-13", 21 * 60))
        XCTAssertFalse(due("2026-12-14", 9 * 60))
        XCTAssertFalse(due("2026-12-13", 9 * 60, wake: 10 * 60))
        XCTAssertFalse(due("2026-12-13", 9 * 60, nights: nil))
        XCTAssertFalse(due("2026-12-13", 9 * 60, nights: 2))
    }

    func testTwoReadsAtOnceSendOneNotice() {
        var s = DriftNotice.Sending()
        XCTAssertTrue(s.begin(day: "2026-12-13"))
        XCTAssertFalse(s.begin(day: "2026-12-13"))
        XCTAssertEqual(s.finish(added: true), "2026-12-13")
        XCTAssertNil(s.finish(added: true))
    }
}
