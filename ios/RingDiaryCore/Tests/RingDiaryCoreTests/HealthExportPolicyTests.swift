// When a run to Apple Health may start. Fixed dates only.
import Foundation
import XCTest
@testable import RingDiaryCore

final class HealthExportPolicyTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-11-18T13:45:00Z")!

    /// `mayRun` with every condition met unless changed.
    private func may(_ trigger: HealthTrigger, switchOn: Bool = true, healthAvailable: Bool = true,
                     appActive: Bool = true, protectedDataAvailable: Bool = true, anyTypeAllowed: Bool = true,
                     storeBusy: Bool = false, lastRunAt: Date? = nil, lastRunFailed: Bool = false,
                     now: Date? = nil) -> Bool {
        HealthExportPolicy.mayRun(trigger, switchOn: switchOn, healthAvailable: healthAvailable, appActive: appActive,
                                  protectedDataAvailable: protectedDataAvailable, anyTypeAllowed: anyTypeAllowed,
                                  storeBusy: storeBusy, lastRunAt: lastRunAt, lastRunFailed: lastRunFailed,
                                  now: now ?? self.now)
    }

    func testRunsWhenEveryConditionHolds() {
        XCTAssertEqual(HealthTrigger.allCases.count, 4)
        for trigger in HealthTrigger.allCases {
            XCTAssertTrue(may(trigger), "\(trigger)")
        }
    }

    func testEachConditionAloneStopsEveryTrigger() {
        for trigger in HealthTrigger.allCases {
            XCTAssertFalse(may(trigger, switchOn: false), "switch off, \(trigger)")
            XCTAssertFalse(may(trigger, healthAvailable: false), "Health not available, \(trigger)")
            XCTAssertFalse(may(trigger, appActive: false), "app not active, \(trigger)")
            XCTAssertFalse(may(trigger, protectedDataAvailable: false), "phone locked, \(trigger)")
            XCTAssertFalse(may(trigger, anyTypeAllowed: false), "neither kind allowed, \(trigger)")
            XCTAssertFalse(may(trigger, storeBusy: true), "store syncing, \(trigger)")
        }
    }

    func testASyncEndingInTheBackgroundNeverRuns() {
        // In the background the app is not active, whatever else holds, and however long ago the last run was.
        XCTAssertFalse(may(.syncEnded, appActive: false))
        XCTAssertFalse(may(.syncEnded, appActive: false, lastRunAt: now.addingTimeInterval(-86_400)))
        XCTAssertFalse(may(.syncEnded, appActive: false, protectedDataAvailable: false))
        XCTAssertTrue(may(.syncEnded, appActive: true))
    }

    func testNotTwiceWithin300SecondsOnOpen() {
        XCTAssertEqual(HealthExportPolicy.minSpacingOnOpen, 300)
        XCTAssertTrue(may(.appActive, lastRunAt: nil))
        XCTAssertFalse(may(.appActive, lastRunAt: now))
        XCTAssertFalse(may(.appActive, lastRunAt: now.addingTimeInterval(-1)))
        XCTAssertFalse(may(.appActive, lastRunAt: now.addingTimeInterval(-299)))
        XCTAssertFalse(may(.appActive, lastRunAt: now.addingTimeInterval(-299.5)))
        XCTAssertTrue(may(.appActive, lastRunAt: now.addingTimeInterval(-300)))
        XCTAssertTrue(may(.appActive, lastRunAt: now.addingTimeInterval(-301)))
        XCTAssertTrue(may(.appActive, lastRunAt: now.addingTimeInterval(-86_400)))
        // A last run after now (the phone's clock was set back) holds opening back until 300 s past it,
        // even a day ahead.
        XCTAssertFalse(may(.appActive, lastRunAt: now.addingTimeInterval(60)))
        XCTAssertFalse(may(.appActive, lastRunAt: now.addingTimeInterval(86_400)))
    }

    func testAnOpenAfterAFailedRunTriesAgain() {
        // The failure line says it tries again the next time Roshi Ring is opened, so a failed run does
        // not hold opening back, even 10 s later, or when its start is after now.
        XCTAssertTrue(may(.appActive, lastRunAt: now, lastRunFailed: true))
        XCTAssertTrue(may(.appActive, lastRunAt: now.addingTimeInterval(-10), lastRunFailed: true))
        XCTAssertTrue(may(.appActive, lastRunAt: now.addingTimeInterval(86_400), lastRunFailed: true))
        XCTAssertFalse(may(.appActive, lastRunAt: now.addingTimeInterval(-10), lastRunFailed: false))
        // A failed run never overrides a condition.
        XCTAssertFalse(may(.appActive, switchOn: false, lastRunAt: now.addingTimeInterval(-10), lastRunFailed: true))
        XCTAssertFalse(may(.appActive, protectedDataAvailable: false, lastRunFailed: true))
        for trigger in HealthTrigger.allCases {
            XCTAssertTrue(may(trigger, lastRunAt: now.addingTimeInterval(-10), lastRunFailed: true), "\(trigger)")
            XCTAssertFalse(may(trigger, storeBusy: true, lastRunFailed: true), "\(trigger)")
        }
    }

    func testTheSpacingIsForOpeningOnly() {
        for trigger in HealthTrigger.allCases where trigger != .appActive {
            XCTAssertTrue(may(trigger, lastRunAt: now), "\(trigger)")
            XCTAssertTrue(may(trigger, lastRunAt: now.addingTimeInterval(-10)), "\(trigger)")
            XCTAssertTrue(may(trigger, lastRunAt: now.addingTimeInterval(-299)), "\(trigger)")
        }
    }

    func testTheSpacingNeverOverridesAConditionOnOpen() {
        XCTAssertFalse(may(.appActive, switchOn: false, lastRunAt: now.addingTimeInterval(-3600)))
        XCTAssertFalse(may(.appActive, protectedDataAvailable: false, lastRunAt: now.addingTimeInterval(-3600)))
        XCTAssertFalse(may(.appActive, storeBusy: true, lastRunAt: nil))
    }
}
