// RingGuardTests: placeholder until the RingGuard module lands.
// Source of truth: the tightened ring_guard.py (its guard golden) and docs/PROTOCOL.md (clean-room).
import XCTest
@testable import RingGuard

final class RingGuardModuleTests: XCTestCase {
    func testModuleNamesItsSourceOfTruth() {
        XCTAssertEqual(RingGuardModule.sourceOfTruth, "ring_guard.py (tightened)")
    }
}
