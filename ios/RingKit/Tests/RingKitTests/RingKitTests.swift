// RingKitTests: the umbrella re-exports every module.
// Source of truth: each module's own (see ios/RingKit/README.md).
import XCTest
import RingKit

final class RingKitTests: XCTestCase {
    func testUmbrellaReExportsEveryModule() {
        XCTAssertEqual(RingKitModules.names.count, 7)
        XCTAssertEqual(RingProtocolModule.sourceOfTruth, "docs/PROTOCOL.md")
        XCTAssertFalse(RingGuardModule.sourceOfTruth.isEmpty)
        XCTAssertFalse(RingDecodeModule.sourceOfTruth.isEmpty)
        XCTAssertFalse(RingStoreModule.sqliteVersion.isEmpty)
        XCTAssertFalse(RingIngestModule.sourceOfTruth.isEmpty)
        XCTAssertFalse(RingScoresModule.sourceOfTruth.isEmpty)
        XCTAssertEqual(RingDay(year: 2026, month: 11, day: 15)?.iso, "2026-11-15")
    }
}
