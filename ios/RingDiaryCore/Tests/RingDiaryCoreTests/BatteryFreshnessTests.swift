// RingDiaryCoreTests: PR 905 battery reading freshness (`BatteryReadingDisplay`).
// Fixed dates and explicit UTC time zone only.
import Foundation
import XCTest
@testable import RingDiaryCore

final class BatteryFreshnessTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    func testFreshSyncBatteryHidesRedundantTimestamp() {
        let syncTime = date("2026-11-18T08:00:00Z")
        let shown = BatteryReadingDisplay.choose(
            syncAt: syncTime, syncBattery: 74, syncBatteryAt: syncTime,
            loggedPercent: 74, loggedISO: "2026-11-18T08:00", timeZone: utc
        )
        XCTAssertEqual(shown, BatteryReadingDisplay(percent: 74, at: nil))
    }

    func testCarriedForwardBatteryKeepsOriginalMeasurementTime() {
        let morning = date("2026-11-18T07:45:00Z")
        let afternoon = date("2026-11-18T15:45:00Z")
        let shown = BatteryReadingDisplay.choose(
            syncAt: afternoon, syncBattery: 65, syncBatteryAt: morning,
            loggedPercent: 65, loggedISO: "2026-11-18T07:45", timeZone: utc
        )
        XCTAssertEqual(shown, BatteryReadingDisplay(percent: 65, at: "2026-11-18T07:45"))
    }

    func testNewerBatteryLogOverridesStaleCarriedForwardSyncBattery() {
        let morning = date("2026-11-18T07:45:00Z")
        let afternoon = date("2026-11-18T15:45:00Z")
        let shown = BatteryReadingDisplay.choose(
            syncAt: afternoon, syncBattery: 65, syncBatteryAt: morning,
            loggedPercent: 58.2, loggedISO: "2026-11-18T12:10", timeZone: utc
        )
        XCTAssertEqual(shown, BatteryReadingDisplay(percent: 58, at: "2026-11-18T12:10"))
    }

    func testLegacyLastSyncWithoutBatteryAtFallsBackToSyncTime() {
        let syncTime = date("2026-11-18T08:00:00Z")
        let shown = BatteryReadingDisplay.choose(
            syncAt: syncTime, syncBattery: 80, syncBatteryAt: nil,
            loggedPercent: 85, loggedISO: "2026-11-17T20:00", timeZone: utc
        )
        XCTAssertEqual(shown, BatteryReadingDisplay(percent: 80, at: nil))
    }

    func testNoBatteryReadingReturnsNil() {
        XCTAssertNil(BatteryReadingDisplay.choose(
            syncAt: date("2026-11-18T08:00:00Z"), syncBattery: nil, syncBatteryAt: nil,
            loggedPercent: nil, loggedISO: nil, timeZone: utc
        ))
    }
}
