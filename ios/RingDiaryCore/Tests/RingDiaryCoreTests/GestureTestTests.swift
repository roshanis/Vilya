import Foundation
import XCTest
@testable import RingDiaryCore

// The gesture test page's rules and words (test builds only). Packets are made up.

/// A 16-byte packet: the bytes given, 00 to byte 14, then the sum of bytes 0 to 14 (low 8 bits).
private func packet(_ head: [UInt8]) -> [UInt8] {
    var p = head + [UInt8](repeating: 0, count: 15 - head.count)
    p.append(UInt8(p.reduce(0) { $0 + Int($1) } & 0xFF))
    return p
}

final class RingLinkLockTests: XCTestCase {
    let testRunning = RingLinkLock(gestureTestRunning: true)

    func testNoSyncNowWhileATestRuns() {
        XCTAssertFalse(testRunning.maySync)
    }

    func testNoAutomaticSyncWhileATestRuns() {
        // An automatic sync starts from a completed pending connect: neither is allowed.
        XCTAssertFalse(testRunning.maySync)
        XCTAssertFalse(testRunning.mayUsePendingConnect)
    }

    func testNoPendingConnectWhileATestRuns() {
        XCTAssertFalse(testRunning.mayUsePendingConnect)
    }

    func testNoSyncOrStepsReadOnOpeningTheAppWhileATestRuns() {
        // Opening the app starts a whole sync or a steps-only read through the same sync start.
        XCTAssertFalse(testRunning.maySync)
    }

    func testNoFindMyRingWhileATestRuns() {
        XCTAssertFalse(testRunning.mayFindRing)
    }

    func testWithoutATestEverySyncMayStartAsBefore() {
        for lock in [RingLinkLock(), RingLinkLock(syncRunning: true), RingLinkLock(findingRing: true)] {
            XCTAssertTrue(lock.maySync)
            XCTAssertTrue(lock.mayUsePendingConnect)
            XCTAssertTrue(lock.mayFindRing)
        }
    }

    func testATestMayNotStartWhileASyncRuns() {
        XCTAssertFalse(RingLinkLock(syncRunning: true).mayStartGestureTest)
    }

    func testATestMayNotStartWhileFindMyRingSearches() {
        XCTAssertFalse(RingLinkLock(findingRing: true).mayStartGestureTest)
    }

    func testOneTestAtATime() {
        XCTAssertFalse(testRunning.mayStartGestureTest)
    }

    func testATestMayStartWhenNothingElseUsesTheRing() {
        XCTAssertTrue(RingLinkLock().mayStartGestureTest)
        XCTAssertEqual(RingLinkLock(), RingLinkLock(syncRunning: false, findingRing: false, gestureTestRunning: false))
        XCTAssertEqual(RingLinkLock(), RingLinkLock(syncRunning: false, findingRing: false, gestureTestRunning: false,
                                                    exclusiveLinkUse: false))
    }

    func testATestMayNotStartWhileAPageHoldsTheLink() {
        // A Ring nearby session (or the blink test) holds the connection until its run has let the ring go.
        let held = RingLinkLock(exclusiveLinkUse: true)
        XCTAssertFalse(held.mayStartGestureTest)
        XCTAssertNotEqual(held, RingLinkLock())
        XCTAssertEqual(GestureTestState.current(hasRing: true, lock: held, last: nil), .waitingForSync)
        // The lock's other answers are only about the gesture test, as before; the app checks the page's
        // hold on its own, outside the test build.
        XCTAssertTrue(held.maySync)
        XCTAssertTrue(held.mayUsePendingConnect)
        XCTAssertTrue(held.mayFindRing)
    }
}

final class GestureTestStateTests: XCTestCase {
    func testStates() {
        let free = RingLinkLock()
        XCTAssertEqual(GestureTestState.current(hasRing: true, lock: free, last: nil), .ready)
        XCTAssertEqual(GestureTestState.current(hasRing: false, lock: free, last: nil), .noRing)
        XCTAssertEqual(GestureTestState.current(hasRing: true, lock: RingLinkLock(syncRunning: true), last: nil),
                       .waitingForSync)
        XCTAssertEqual(GestureTestState.current(hasRing: true, lock: RingLinkLock(findingRing: true), last: .finished),
                       .waitingForSync)
        XCTAssertEqual(GestureTestState.current(hasRing: true, lock: RingLinkLock(gestureTestRunning: true), last: nil),
                       .asking)
        XCTAssertEqual(GestureTestState.current(hasRing: true, lock: free, last: .finished), .done)
        XCTAssertEqual(GestureTestState.current(hasRing: true, lock: free, last: .stopped(.noReply, .gestureSetting)),
                       .couldNotFinish(.noReply, .gestureSetting))
    }

    func testTheButtonWorksOnlyWhenATestMayStart() {
        XCTAssertTrue(GestureTestState.ready.canStart)
        XCTAssertTrue(GestureTestState.done.canStart)
        XCTAssertTrue(GestureTestState.couldNotFinish(.cancelled, nil).canStart)
        XCTAssertFalse(GestureTestState.noRing.canStart)
        XCTAssertFalse(GestureTestState.waitingForSync.canStart)
        XCTAssertFalse(GestureTestState.asking.canStart)
    }
}

final class GestureTestWordingTests: XCTestCase {
    func testWhatTheTestDoes() {
        XCTAssertTrue(GestureTestWording.about.contains("asks the ring how its gestures are set"))
        XCTAssertTrue(GestureTestWording.about.contains("Nothing on the ring changes."))
        XCTAssertTrue(GestureTestWording.about.hasSuffix(
            " It asks about gestures only when the battery is above 10 % and the ring is off the charger."))
        XCTAssertEqual(GestureTestWording.logFooter,
                       "The test log keeps each packet the test sent, and each it read from the ring before it stopped, as hex, with its time. It is kept in the app on this phone, and the app sends it nowhere.")
        XCTAssertEqual(GestureTestWording.button, "Ask the ring")
        XCTAssertEqual(GestureTestWording.title, "Gesture test")
    }

    func testStatusLines() {
        XCTAssertEqual(GestureTestWording.status(.noRing), "Choose your ring first: tap Choose my ring on the Ring tab.")
        XCTAssertEqual(GestureTestWording.status(.waitingForSync),
                       "The ring is busy with a sync or a search for rings. The test can start when it is done.")
        XCTAssertEqual(GestureTestWording.status(.asking), "Asking the ring…")
        XCTAssertEqual(GestureTestWording.status(.done), "Done. Both replies came. Nothing on the ring was changed.")
        XCTAssertEqual(GestureTestWording.status(.couldNotFinish(.noReply, .gestureSetting)),
                       "Could not finish: no reply to the gesture setting read within 3 seconds. Nothing on the ring was changed.")
        XCTAssertEqual(GestureTestWording.status(.couldNotFinish(.errorReply, .battery)),
                       "Could not finish: the ring answered the battery read with an error. Nothing on the ring was changed.")
        XCTAssertEqual(GestureTestWording.status(.couldNotFinish(.notReached, nil)),
                       "Could not finish: the ring was not reached. Nothing on the ring was changed.")
        XCTAssertEqual(GestureTestWording.status(.couldNotFinish(.linkDropped, .gestureSetting)),
                       "Could not finish: the connection dropped during the gesture setting read. Nothing on the ring was changed.")
        XCTAssertEqual(GestureTestWording.status(.couldNotFinish(.cancelled, .battery)),
                       "Could not finish: the test was stopped. Nothing on the ring was changed.")
        XCTAssertEqual(GestureTestWording.status(.couldNotFinish(.notAllowed, .gestureSetting)),
                       "Could not finish: the phone's guard did not allow the gesture setting read. Nothing on the ring was changed.")
        XCTAssertEqual(GestureTestWording.status(.couldNotFinish(.writeFailed, .battery)),
                       "Could not finish: sending the battery read failed. Nothing on the ring was changed.")
        XCTAssertEqual(GestureTestWording.status(.couldNotFinish(.batteryOutOfRange, .battery)),
                       "Could not finish: the test asks about gestures only when the battery is above 10 % and the ring is off the charger. Nothing on the ring was changed.")
        XCTAssertEqual(GestureTestWording.status(.couldNotFinish(.batteryUnreadable, .battery)),
                       "Could not finish: the battery reply could not be read, so the test did not ask about gestures. Nothing on the ring was changed.")
    }

    func testTheRawReplyIsHex() {
        XCTAssertEqual(GestureTestWording.hex(packet([0x3B, 0x01, 0x01, 0x00, 0x06])),
                       "3B 01 01 00 06 00 00 00 00 00 00 00 00 00 00 43")
        XCTAssertEqual(GestureTestWording.packetLabel(sent: true, time: "21:40:05"), "sent 21:40:05")
        XCTAssertEqual(GestureTestWording.packetLabel(sent: false, time: "21:40:05"), "received 21:40:05")
        XCTAssertEqual(GestureTestWording.battery(percent: 64, charging: false), "Battery 64%, not on the charger")
        XCTAssertEqual(GestureTestWording.battery(percent: 12, charging: true), "Battery 12%, on the charger")
    }

    func testAReadingIsAlwaysLabelledAsAGuess() {
        let off = GestureTestWording.guess(packet([0x3B, 0x01, 0x01, 0x00, 0x06]))
        XCTAssertEqual(off, "If the reply is laid out as expected: mode 00, strength 6. Mode 00 would mean gestures are off. This layout is a guess: it has not been checked on this ring.")
        let on = GestureTestWording.guess(packet([0x3B, 0x01, 0x01, 0x01, 0x03]))
        XCTAssertEqual(on, "If the reply is laid out as expected: mode 01, strength 3. A mode other than 00 would mean gestures are on. This layout is a guess: it has not been checked on this ring.")
        let more = GestureTestWording.guess(packet([0x3B, 0x01, 0x01, 0x00, 0x05, 0x00, 0x02]))
        XCTAssertEqual(more, "If the reply is laid out as expected: mode 00, strength 5. Mode 00 would mean gestures are off. Bytes 5 to 14 are not all 00, so the reply may hold more than a mode and a strength. This layout is a guess: it has not been checked on this ring.")
        for reply in [off, on, more] {
            XCTAssertTrue(reply?.hasPrefix("If the reply is laid out as expected: ") ?? false)
            XCTAssertTrue(reply?.hasSuffix("This layout is a guess: it has not been checked on this ring.") ?? false)
        }
    }

    func testNoReadingForAnErrorReplyOrAnotherShape() {
        XCTAssertNil(GestureTestWording.guess(packet([0xBB])))
        XCTAssertNil(GestureTestWording.guess([0x3B, 0x01, 0x01]))
        XCTAssertEqual(GestureTestWording.guess(packet([0x3B, 0x02, 0x01, 0x00, 0x05])),
                       "The reply does not start with 3B 01 01, so it cannot be read, even as a guess.")
        XCTAssertEqual(GestureTestWording.guess(packet([0x03, 0x40, 0x00])),
                       "The reply does not start with 3B 01 01, so it cannot be read, even as a guess.")
    }

    func testWellnessWordingOnlyAndNoDash() {
        var lines = [GestureTestWording.title, GestureTestWording.entry, GestureTestWording.entryFooter,
                     GestureTestWording.about, GestureTestWording.button, GestureTestWording.stop,
                     GestureTestWording.deleteLog, GestureTestWording.logFooter, GestureTestWording.repliesHeader,
                     GestureTestWording.readingHeader]
        let stops: [GestureTestStop] = [.notReached, .notAllowed, .errorReply, .noReply, .linkDropped, .writeFailed,
                                        .cancelled, .batteryOutOfRange, .batteryUnreadable]
        for state: GestureTestState in [.noRing, .ready, .waitingForSync, .asking, .done] {
            lines.append(GestureTestWording.status(state))
        }
        for stop in stops {
            lines.append(GestureTestWording.couldNotFinish(stop, read: .battery))
            lines.append(GestureTestWording.couldNotFinish(stop, read: nil))
        }
        lines.append(GestureTestWording.guess(packet([0x3B, 0x01, 0x01, 0x01, 0x05, 0x01])) ?? "")
        for line in lines {
            XCTAssertFalse(line.contains("\u{2014}"), line)
            for word in ["doctor", "diagnos", "disease", "medical", "accurate", "accuracy"] {
                XCTAssertFalse(line.lowercased().contains(word), line)
            }
        }
    }
}
