// One Apple Health job at a time: the kept triggers, and a run and a removal never overlapping.
import XCTest
@testable import RingDiaryCore

final class HealthWorkQueueTests: XCTestCase {
    private let always: (HealthTrigger) -> Bool = { _ in true }
    private let never: (HealthTrigger) -> Bool = { _ in false }

    func testATriggerStartsARunWhenAllowedAndIsDroppedOtherwise() {
        var queue = HealthWorkQueue()
        XCTAssertFalse(queue.trigger(.appActive, mayRun: never))
        XCTAssertNil(queue.current)
        XCTAssertEqual(queue.kept, [])
        XCTAssertTrue(queue.trigger(.appActive, mayRun: always))
        XCTAssertEqual(queue.current, .run)
    }

    func testNoSecondRunWhileOneIsInProgress() {
        var queue = HealthWorkQueue()
        XCTAssertTrue(queue.trigger(.switchedOn, mayRun: always))
        var asked = 0
        for trigger in HealthTrigger.allCases {
            XCTAssertFalse(queue.trigger(trigger, mayRun: { _ in asked += 1; return true }), "\(trigger)")
        }
        // While a run is in progress the rules are not even asked: the triggers are only kept.
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(queue.current, .run)
        XCTAssertEqual(queue.kept, HealthTrigger.allCases)
    }

    func testEachKeptTriggerOnceInTheOrderItFirstCame() {
        var queue = HealthWorkQueue()
        _ = queue.trigger(.appActive, mayRun: always)
        _ = queue.trigger(.syncEnded, mayRun: always)
        _ = queue.trigger(.importEnded, mayRun: always)
        _ = queue.trigger(.syncEnded, mayRun: always)
        XCTAssertEqual(queue.kept, [.syncEnded, .importEnded])
    }

    func testAfterARunTheKeptTriggersAreAskedAgainAndStartAtMostOneRun() {
        var queue = HealthWorkQueue()
        _ = queue.trigger(.appActive, mayRun: always)
        _ = queue.trigger(.appActive, mayRun: always)
        _ = queue.trigger(.syncEnded, mayRun: always)
        _ = queue.trigger(.importEnded, mayRun: always)
        var asked: [HealthTrigger] = []
        // Opening again is held back by the 300 seconds after the run that just ended; the sync is not.
        let work = queue.workEnded(mayRun: { asked.append($0); return $0 != .appActive })
        XCTAssertEqual(work, .run)
        XCTAssertEqual(queue.current, .run)
        XCTAssertEqual(queue.kept, [])
        XCTAssertEqual(asked, [.appActive, .syncEnded])   // stops at the first one allowed
        // That one more run ends with nothing kept: nothing more starts.
        XCTAssertNil(queue.workEnded(mayRun: always))
        XCTAssertNil(queue.current)
    }

    func testKeptTriggersThatAreNotAllowedAfterTheRunAreDropped() {
        var queue = HealthWorkQueue()
        _ = queue.trigger(.syncEnded, mayRun: always)
        _ = queue.trigger(.appActive, mayRun: always)
        _ = queue.trigger(.syncEnded, mayRun: always)
        XCTAssertNil(queue.workEnded(mayRun: never))
        XCTAssertNil(queue.current)
        XCTAssertEqual(queue.kept, [])
        // Dropped for good: the next end of work has nothing to ask about.
        XCTAssertTrue(queue.trigger(.syncEnded, mayRun: always))
        XCTAssertNil(queue.workEnded(mayRun: always))
    }

    func testTheRulesAreAskedOnlyAfterTheRunEnded() {
        // The kept triggers are judged with what holds when the run has ended (its report stored), not
        // with what held when they came.
        var queue = HealthWorkQueue()
        var reportStored = false
        _ = queue.trigger(.switchedOn, mayRun: always)
        _ = queue.trigger(.syncEnded, mayRun: { _ in XCTFail("asked while the run is in progress"); return true })
        reportStored = true
        XCTAssertEqual(queue.workEnded(mayRun: { _ in reportStored }), .run)
    }

    func testRemoveStartsAtOnceWhenNothingIsInProgress() {
        var queue = HealthWorkQueue()
        XCTAssertTrue(queue.removeRequested())
        XCTAssertEqual(queue.current, .remove)
        // No run starts while the removal is in progress; the trigger is kept.
        XCTAssertFalse(queue.trigger(.syncEnded, mayRun: always))
        XCTAssertEqual(queue.current, .remove)
        XCTAssertEqual(queue.kept, [.syncEnded])
        // A second Remove while one is in progress starts nothing and is not kept.
        XCTAssertFalse(queue.removeRequested())
        XCTAssertFalse(queue.removalWaiting)
    }

    func testRemoveDuringARunWaitsForItAndThenComesFirst() {
        var queue = HealthWorkQueue()
        XCTAssertTrue(queue.trigger(.appActive, mayRun: always))
        _ = queue.trigger(.syncEnded, mayRun: always)
        XCTAssertFalse(queue.removeRequested())
        XCTAssertTrue(queue.removalWaiting)
        XCTAssertEqual(queue.current, .run)   // the run is not cut short, and no removal runs beside it
        XCTAssertEqual(queue.workEnded(mayRun: always), .remove)
        XCTAssertEqual(queue.current, .remove)
        XCTAssertFalse(queue.removalWaiting)
        // After the removal the switch is off, so the kept trigger starts nothing.
        XCTAssertNil(queue.workEnded(mayRun: never))
        XCTAssertNil(queue.current)
        XCTAssertEqual(queue.kept, [])
    }

    func testARunAndARemovalNeverOverlap() {
        // Every order of a few events: at no point are both a run and a removal in progress, and a start
        // is only ever handed out while nothing else is.
        enum Event: CaseIterable { case trigger, remove, end }
        func walk(_ queue: HealthWorkQueue, depth: Int) {
            guard depth > 0 else { return }
            for event in Event.allCases {
                var next = queue
                let before = next.current
                switch event {
                case .trigger:
                    if next.trigger(.syncEnded, mayRun: always) { XCTAssertNil(before) }
                case .remove:
                    if next.removeRequested() { XCTAssertNil(before) }
                case .end:
                    if next.workEnded(mayRun: always) != nil { XCTAssertNotNil(before) }
                }
                XCTAssertFalse(next.removalWaiting && next.current != .run, "a removal waits only for a run")
                walk(next, depth: depth - 1)
            }
        }
        walk(HealthWorkQueue(), depth: 7)
    }

    func testEndingWithNothingInProgressStartsNothing() {
        var queue = HealthWorkQueue()
        XCTAssertNil(queue.workEnded(mayRun: always))
        XCTAssertEqual(queue, HealthWorkQueue())
    }
}
