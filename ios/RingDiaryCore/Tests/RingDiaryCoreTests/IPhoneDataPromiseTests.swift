import Foundation
import XCTest
@testable import RingDiaryCore

/// Synthetic inputs and a fresh directory for every filesystem example.
final class IPhoneDataPromiseTests: XCTestCase {
    private func temporaryRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func test_S8_unknownStageLeavesAGapWithoutAConnector() {
        for stage in ["", "unreadable", "0x05", "254"] {
            let spans = ["light", stage, "deep", "rem", "awake"]
            XCTAssertEqual(SleepStagesState.drawnSpans(spans), [0, 2, 3, 4])
            XCTAssertEqual(SleepStagesState.connectors(spans), [3, 4])
            XCTAssertEqual(SleepStagesState.of(totals: [stage: 45]), .unreadable(unknownMinutes: 45))
        }
    }

    func test_S9_displayedPointsReconstructVersionTwoScores() throws {
        XCTAssertEqual(ScorePoints.methodLabel, "Scoring method · Version 2")
        let activity = try XCTUnwrap(ScorePoints.compute(score: 62, parts: [("steps", 50), ("movement", 80)]))
        XCTAssertEqual(activity.rows.map(\.available), [60, 40])
        XCTAssertEqual(activity.rows.map(\.earned), [30, 32])
        let readiness = try XCTUnwrap(ScorePoints.compute(score: 78, parts: [("resting_hr", 85), ("hrv", 70)]))
        XCTAssertEqual(readiness.rows.map(\.available), [50, 50])
        let sleep = try XCTUnwrap(ScorePoints.compute(score: 70, parts: [
            ("total", 100), ("efficiency", 100), ("deep", 0), ("rem", 0), ("restfulness", 100), ("timing", 100)
        ]))
        for points in [activity, readiness, sleep] {
            XCTAssertEqual(points.rows.reduce(0) { $0 + $1.earned }, points.score)
            XCTAssertEqual(points.rows.reduce(0) { $0 + $1.available }, 100)
        }
    }

    @MainActor
    func test_N10_failedRequestLeavesThisWeekAndNextEligible() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-22T12:00:00Z"))
        func plan(_ seen: String?) -> [Date] {
            WeekReminder.dates(now: now, wakeMinute: 420, seenWeekEnd: seen, calendar: calendar, count: 2)
        }
        let first = plan(nil)
        let monday = try XCTUnwrap(first.first)
        XCTAssertEqual(first.map { WeekReminder.id($0, calendar: calendar) }, ["week-2026-11-23", "week-2026-11-30"])
        var scheduled: [Date] = []
        await WeekReminder.submit(first) { date in
            if date == monday { throw CocoaError(.fileWriteNoPermission) }
            scheduled.append(date)
        }
        XCTAssertEqual(scheduled, Array(first.dropFirst()))
        scheduled.removeAll()
        await WeekReminder.submit(plan(nil)) { scheduled.append($0) }
        XCTAssertEqual(scheduled, first)
        XCTAssertFalse(plan("2026-11-22").contains(monday))
    }

    func test_D2_failedMoveKeepsTheLastReadableCopy() throws {
        let url = try temporaryRoot().appendingPathComponent("summary.json")
        let good = Data("{}".utf8)
        let isGood: (Data) -> Bool = { $0 == good }
        XCTAssertEqual(CacheMove.decide(old: good, current: Data(), isGood: isGood), .writeOldThenRemove)
        XCTAssertFalse(CappedRead.writeVerified(good, to: url.appendingPathComponent("missing")))
        XCTAssertTrue(CappedRead.writeVerified(good, to: url))
        let large = Data(repeating: 32, count: CappedRead.limit + 1)
        XCTAssertFalse(CappedRead.writeVerified(large, to: url))
        XCTAssertEqual(CappedRead.data(url), good)
        XCTAssertEqual(CacheMove.decide(old: good, current: CappedRead.data(url), isGood: isGood), .removeOld)
        XCTAssertTrue(CappedRead.writeVerified(large.dropLast(), to: url))
    }

    func test_D3_sharingCancellationPartialFailureAndRelaunch() throws {
        let root = try temporaryRoot()
        let fm = FileManager.default
        func partial(_ directory: URL) throws {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("synthetic".utf8).write(to: directory.appendingPathComponent("test.pdf"))
        }
        let failed = TemporaryExport(root: root)
        XCTAssertThrowsError(try failed.write { directory -> Void in
            try partial(directory)
            throw CocoaError(.fileWriteOutOfSpace)
        })
        XCTAssertFalse(fm.fileExists(atPath: failed.directory.path))
        let shared = TemporaryExport(root: root), cancelled = TemporaryExport(root: root)
        try shared.write(partial)
        cancelled.remove()
        try cancelled.write(partial) // a detached writer finished after cancellation
        cancelled.remove()
        XCTAssertFalse(fm.fileExists(atPath: cancelled.directory.path))
        XCTAssertTrue(fm.fileExists(atPath: shared.directory.path))
        shared.remove()
        XCTAssertFalse(fm.fileExists(atPath: shared.directory.path))
        let interrupted = TemporaryExport(root: root)
        try interrupted.write(partial)
        try partial(root.appendingPathComponent("unrelated"))
        TemporaryExport.cleanInterrupted(in: root)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), ["unrelated"])
    }

    func test_D4_noTransferWithoutAnExplicitChoice() {
        XCTAssertFalse(HealthSwitch().on)
        for trigger in HealthTrigger.allCases {
            for enabled in [false, true] {
                let allowed = HealthExportPolicy.mayRun(trigger, switchOn: enabled, healthAvailable: true,
                    appActive: true, protectedDataAvailable: true, anyTypeAllowed: true, storeBusy: false,
                    lastRunAt: nil, lastRunFailed: false, now: Date(timeIntervalSince1970: 1))
                XCTAssertEqual(allowed, enabled)
            }
        }
        XCTAssertEqual(PhoneBackupPolicy.backUpNow(foreground: true, busy: false, hasFolder: false, hasData: true), .notNow)
    }

    func test_D5_neutralCoverAndNotificationCopy() {
        XCTAssertEqual(DisplayPreferences.privacyCover(enabled: true), "Readings hidden")
        XCTAssertNil(DisplayPreferences.privacyCover(enabled: false))
        XCTAssertEqual(MorningReminder.body, "Tap to load last night")
        XCTAssertEqual(WeekReminder.body, "Tap to see your week")
    }
}
