// The "Send to Apple Health" switch, its note about steps, and how it is stored. Fixed dates only.
import Foundation
import XCTest
@testable import RingDiaryCore

final class HealthSwitchTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-11-18T13:45:00Z")!

    private func mayRun(_ trigger: HealthTrigger, _ s: HealthSwitch) -> Bool {
        HealthExportPolicy.mayRun(trigger, switchOn: s.on, healthAvailable: true, appActive: true,
                                  protectedDataAvailable: true, anyTypeAllowed: true, storeBusy: false,
                                  lastRunAt: nil, lastRunFailed: false, now: now)
    }

    func testOffAndNoteNotSeenByDefault() {
        let s = HealthSwitch()
        XCTAssertFalse(s.on)
        XCTAssertFalse(s.stepsNoteSeen)
    }

    func testFirstTurnOnShowsNote() {
        var s = HealthSwitch()
        XCTAssertTrue(s.turnOnRequested())        // the note first
        XCTAssertFalse(s.on)                      // and the switch stays off while it shows
        XCTAssertFalse(s.stepsNoteSeen)
        s.stepsNoteContinued()                    // Continue: on to Apple's sheet
        XCTAssertEqual(s, HealthSwitch(on: true, stepsNoteSeen: true))
    }

    func testCancelLeavesTheSwitchOffAndTheNoteComesAgain() {
        var s = HealthSwitch()
        XCTAssertTrue(s.turnOnRequested())
        s.stepsNoteCancelled()
        XCTAssertEqual(s, HealthSwitch(on: false, stepsNoteSeen: false))
        for trigger in HealthTrigger.allCases { XCTAssertFalse(mayRun(trigger, s), "\(trigger)") }
        // The switch-on did not happen, so the next try is still the first: the note again.
        XCTAssertTrue(s.turnOnRequested())
        XCTAssertFalse(s.on)
        s.stepsNoteContinued()
        XCTAssertTrue(s.on)
    }

    func testTheNoteIsShownOnTheFirstSwitchOnOnly() {
        var s = HealthSwitch()
        XCTAssertTrue(s.turnOnRequested())
        s.stepsNoteContinued()
        s.turnedOff()
        XCTAssertEqual(s, HealthSwitch(on: false, stepsNoteSeen: true))
        XCTAssertFalse(s.turnOnRequested())       // no note: straight on
        XCTAssertTrue(s.on)
        // Asking again while on changes nothing and shows nothing.
        XCTAssertFalse(s.turnOnRequested())
        XCTAssertEqual(s, HealthSwitch(on: true, stepsNoteSeen: true))
    }

    func testSwitchingOffStopsEveryRun() {
        var s = HealthSwitch(on: true, stepsNoteSeen: true)
        for trigger in HealthTrigger.allCases { XCTAssertTrue(mayRun(trigger, s), "\(trigger)") }
        s.turnedOff()
        XCTAssertFalse(s.on)
        XCTAssertTrue(s.stepsNoteSeen)
        for trigger in HealthTrigger.allCases { XCTAssertFalse(mayRun(trigger, s), "\(trigger)") }
    }

    func testRemoveAllThenNoRunUntilSwitchedOn() {
        var s = HealthSwitch()
        XCTAssertTrue(s.turnOnRequested())
        s.stepsNoteContinued()
        for trigger in HealthTrigger.allCases { XCTAssertTrue(mayRun(trigger, s), "\(trigger)") }
        s.removed()
        XCTAssertFalse(s.on)
        XCTAssertTrue(s.stepsNoteSeen)            // the note stays seen
        for trigger in HealthTrigger.allCases { XCTAssertFalse(mayRun(trigger, s), "\(trigger)") }
        // Still nothing after a round trip through storage (the next app open reads it back).
        let reread = HealthSwitch.stored(try? JSONEncoder().encode(s))
        XCTAssertEqual(reread, s)
        for trigger in HealthTrigger.allCases { XCTAssertFalse(mayRun(trigger, reread), "\(trigger)") }
        // Turned on again by the person: no note, and every trigger may run again.
        s = reread
        XCTAssertFalse(s.turnOnRequested())
        for trigger in HealthTrigger.allCases { XCTAssertTrue(mayRun(trigger, s), "\(trigger)") }
    }

    func testStoredRoundTrip() throws {
        for s in [HealthSwitch(), HealthSwitch(on: true, stepsNoteSeen: true),
                  HealthSwitch(on: false, stepsNoteSeen: true)] {
            XCTAssertEqual(HealthSwitch.stored(try JSONEncoder().encode(s)), s)
        }
    }

    func testOlderAndNewerJSONStillReads() {
        // Written before a key existed: the missing key reads as false.
        XCTAssertEqual(HealthSwitch.stored(Data(#"{"on":true}"#.utf8)), HealthSwitch(on: true, stepsNoteSeen: false))
        XCTAssertEqual(HealthSwitch.stored(Data(#"{"stepsNoteSeen":true}"#.utf8)),
                       HealthSwitch(on: false, stepsNoteSeen: true))
        XCTAssertEqual(HealthSwitch.stored(Data("{}".utf8)), HealthSwitch())
        // Written by a later version with a key this one does not know: that key is ignored.
        XCTAssertEqual(HealthSwitch.stored(Data(#"{"on":true,"stepsNoteSeen":true,"later":5}"#.utf8)),
                       HealthSwitch(on: true, stepsNoteSeen: true))
    }

    func testUnreadableStoredValueGivesTheDefault() {
        XCTAssertEqual(HealthSwitch.stored(nil), HealthSwitch())
        XCTAssertEqual(HealthSwitch.stored(Data()), HealthSwitch())
        XCTAssertEqual(HealthSwitch.stored(Data("not json".utf8)), HealthSwitch())
        XCTAssertEqual(HealthSwitch.stored(Data("[true]".utf8)), HealthSwitch())
        XCTAssertEqual(HealthSwitch.stored(Data(#"{"on":"yes","stepsNoteSeen":true}"#.utf8)), HealthSwitch())
        XCTAssertEqual(HealthSwitch.stored(Data(#"{"on":true,"stepsNoteSeen":null,"x":"#.utf8)), HealthSwitch())
    }
}
