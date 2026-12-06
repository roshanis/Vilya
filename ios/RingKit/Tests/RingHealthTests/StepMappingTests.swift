// RingHealthTests: steps slots to samples. 900 seconds each, the value rules, slots that have not ended,
// slots the clock map leaves out, placed slots that overlap, the identifiers, and the window.
// Source of truth: HealthMapping's documented rules (HealthMapping.swift). Synthetic rows only.
import XCTest
import RingHealth
import RingStore
import RingTime

final class StepMappingTests: XCTestCase {
    private let home = RingClockMap(sets: [H.set("2026-11-16T07:42:10", -21600)], zone: H.central)
    private let later = H.unix("2026-12-01T00:00", 0)

    private func point(_ wall: String, _ value: Double) -> SeriesPoint { SeriesPoint(ts: H.m(wall), value: value) }

    func testSlotIsFifteenMinutes() {
        let wanted = HealthMapping.stepSamples([point("2026-11-18T07:15", 1234)], map: home, now: later)
        let start = H.unix("2026-11-18T07:15", -21600)
        XCTAssertEqual(wanted.samples, [HealthSample(syncID: "roshiring.steps.2026-11-18T07:15", kind: .steps,
                                                     day: H.day("2026-11-18"), start: start, end: start + 900,
                                                     steps: 1234, sleep: nil, version: 0, timeZoneID: nil)])
        XCTAssertEqual(HealthMapping.slotSeconds, 900)
        XCTAssertEqual(wanted.skippedSlots, 0)
        XCTAssertEqual(wanted.keepIDs, [])
    }

    func testZeroAndBadValuesSkipped() {
        let values: [Double] = [0, -5, 12.5, 65536, .nan, .infinity, 1, 65535]
        let points = values.enumerated().map { i, v in
            SeriesPoint(ts: H.m("2026-11-18T08:00").adding(minutes: 15 * i)!, value: v)
        }
        let wanted = HealthMapping.stepSamples(points, map: home, now: later)
        XCTAssertEqual(wanted.samples.map(\.steps), [1, 65535])
        XCTAssertEqual(wanted.samples.map(\.syncID), ["roshiring.steps.2026-11-18T09:30", "roshiring.steps.2026-11-18T09:45"])
        XCTAssertEqual(wanted.skippedSlots, 6)
        XCTAssertEqual(wanted.clockSkips, 0)
        // Not kept: an earlier copy of these slots is not wanted any more.
        XCTAssertEqual(wanted.keepIDs, [])
        XCTAssertEqual(wanted.skippedGroups, [])
    }

    func testLateSlotKeepsItsRingDay() {
        // 23:45 on the ring at -21600 starts at 05:45 UTC the next day: the sample's day is still the ring's.
        let wanted = HealthMapping.stepSamples([point("2026-11-18T23:45", 7)], map: home, now: later)
        XCTAssertEqual(wanted.samples.map(\.start), [H.unix("2026-11-18T23:45", -21600)])
        XCTAssertEqual(wanted.samples.map(\.day), [H.day("2026-11-18")])
    }

    func testSpringChangeBeforeTheLog() {
        // No log yet, on the zone's spring change: 02:00 to 02:45 on the ring take the offset from a day
        // before (the missing hour) and 03:00 to 03:45 the new one, so both land on the same real hour. The
        // safety net keeps all eight and counts them; the slots around them are written.
        let map = RingClockMap(sets: [], zone: H.central)
        let points = H.slots(from: "2026-03-08T01:45", through: "2026-03-08T04:00").map { SeriesPoint(ts: $0, value: 10) }
        let wanted = HealthMapping.stepSamples(points, map: map, now: later)
        XCTAssertEqual(wanted.samples.map(\.syncID), ["roshiring.steps.2026-03-08T01:45", "roshiring.steps.2026-03-08T04:00"])
        XCTAssertEqual(wanted.keepIDs, Set(H.slots(from: "2026-03-08T02:00", through: "2026-03-08T03:45")
            .map { HealthIDs.steps(slot: $0) }))
        XCTAssertEqual(wanted.skippedSlots, 8)
        XCTAssertEqual(wanted.clockSkips, 8)
    }

    func testRunningSlotHeldBack() {
        XCTAssertEqual(HealthMapping.futureToleranceSeconds, 300)
        let end = H.unix("2026-11-18T07:30", -21600)
        let p = [point("2026-11-18T07:15", 40)]
        // The real end at most 300 seconds after now: written.
        XCTAssertEqual(HealthMapping.stepSamples(p, map: home, now: end - 300).samples.count, 1)
        // 301 seconds after now: waits, kept, not counted.
        let waiting = HealthMapping.stepSamples(p, map: home, now: end - 301)
        XCTAssertEqual(waiting.samples, [])
        XCTAssertEqual(waiting.keepIDs, ["roshiring.steps.2026-11-18T07:15"])
        XCTAssertEqual(waiting.skippedSlots, 0)
        XCTAssertEqual(waiting.clockSkips, 0)
    }

    func testAmbiguousSlotKeptNotDeleted() {
        // The fall-back morning: 07:45 on the ring fits both offsets.
        let map = RingClockMap(sets: [H.set("2026-10-31T07:40:00", -18000), H.set("2026-11-01T07:35:00", -21600)],
                               zone: H.central)
        let wanted = HealthMapping.stepSamples([point("2026-11-01T07:15", 50), point("2026-11-01T07:45", 100)],
                                               map: map, now: later)
        XCTAssertEqual(wanted.samples.map(\.syncID), ["roshiring.steps.2026-11-01T07:15"])
        // The skipped slot's identifier is kept, so its earlier copy is neither written nor deleted.
        XCTAssertEqual(wanted.keepIDs, ["roshiring.steps.2026-11-01T07:45"])
        XCTAssertEqual(wanted.skippedSlots, 1)
        XCTAssertEqual(wanted.clockSkips, 1)
        XCTAssertEqual(wanted.skippedGroups, [])
    }

    func testForwardSetSlotsThatOverlapAreKept() {
        // The spring-forward set at 07:35 new time (12:35 UTC): the old clock's 06:30 slot and the new clock's
        // 07:30 slot are each placed by the map, and both are 12:30 to 12:45 UTC. The safety net leaves both
        // out and keeps them; the slots next to them are written.
        let map = RingClockMap(sets: [H.set("2026-03-07T07:40:00", -21600), H.set("2026-03-08T07:35:00", -18000)],
                               zone: H.central)
        XCTAssertEqual(map.placeSlot(start: H.m("2026-03-08T06:30"), minutes: 15), .placed(offset: -21600))
        XCTAssertEqual(map.placeSlot(start: H.m("2026-03-08T07:30"), minutes: 15), .placed(offset: -18000))
        let walls = ["2026-03-08T06:15", "2026-03-08T06:30", "2026-03-08T07:30", "2026-03-08T07:45"]
        let wanted = HealthMapping.stepSamples(walls.map { point($0, 10) }, map: map, now: later)
        XCTAssertEqual(wanted.samples.map(\.syncID), ["roshiring.steps.2026-03-08T06:15", "roshiring.steps.2026-03-08T07:45"])
        XCTAssertEqual(wanted.keepIDs, ["roshiring.steps.2026-03-08T06:30", "roshiring.steps.2026-03-08T07:30"])
        XCTAssertEqual(wanted.skippedSlots, 2)
        XCTAssertEqual(wanted.clockSkips, 2)
    }

    func testNoTwoPlacedSlotsOverlap() {
        // 300 seeded random logs (0 to 5 entries, offsets from -10 to +12:45 hours) with random zone rules,
        // each over every slot of 9 days: 259,200 slots. No two wanted samples overlap, every slot is either
        // wanted or kept, and the safety net is reached (forward sets) without being the only thing at work.
        var g = SeededGenerator(seed: 0x5EED_2026_1119)
        let offsets = [-36000, -25200, -21600, -18000, -14400, 0, 3600, 19800, 20700, 32400, 45900]
        let base = H.m("2026-01-01T00:00")
        var netSkips = 0
        var mapSkips = 0
        var total = 0
        for _ in 0..<300 {
            let first = base.adding(days: g.int(0...300))!
            let from = first.timegm
            var steps: [(fromUnix: Int64, offset: Int)] = [(fromUnix: 0, offset: offsets[g.int(0...offsets.count - 1)])]
            for _ in 0..<g.int(0...2) {
                steps.append((fromUnix: from + Int64(g.int(0...7 * 86_400)), offset: offsets[g.int(0...offsets.count - 1)]))
            }
            let zone = FixedRulesZone(identifier: "Test/Random", steps: steps)
            var sets: [ClockSet] = []
            for _ in 0..<g.int(0...5) {
                let moment = from + Int64(g.int(0...7 * 86_400))
                let offset = offsets[g.int(0...offsets.count - 1)]
                sets.append(ClockSet(wall: WallSecond(secondsSince1970: moment + Int64(offset))!, secondsFromGMT: offset)!)
            }
            let map = RingClockMap(sets: sets, zone: zone)
            let walls = (0..<(9 * 96)).map { first.adding(minutes: -1440 + 15 * $0)! }
            let wanted = HealthMapping.stepSamples(walls.map { SeriesPoint(ts: $0, value: 100) }, map: map, now: Int64.max / 2)
            let sorted = wanted.samples.sorted { $0.start < $1.start }
            for (a, b) in zip(sorted, sorted.dropFirst()) {
                XCTAssertLessThanOrEqual(a.end, b.start, "\(a.syncID) overlaps \(b.syncID)")
            }
            XCTAssertEqual(wanted.samples.count + wanted.keepIDs.count, walls.count)
            XCTAssertEqual(wanted.skippedSlots, wanted.keepIDs.count)
            let placed = walls.filter {
                if case .placed = map.placeSlot(start: $0, minutes: 15) { return true } else { return false }
            }.count
            netSkips += placed - wanted.samples.count
            mapSkips += walls.count - placed
            total += walls.count
        }
        XCTAssertEqual(total, 259_200)
        XCTAssertGreaterThan(netSkips, 0)
        XCTAssertGreaterThan(mapSkips, 0)
    }

    func testSyncIDFormat() {
        XCTAssertEqual(HealthIDs.steps(slot: H.m("2026-11-18T07:15")), "roshiring.steps.2026-11-18T07:15")
        XCTAssertEqual(HealthIDs.bed(wakeDay: H.day("2026-11-18")), "roshiring.sleep.2026-11-18.bed")
        XCTAssertEqual(HealthIDs.stage(wakeDay: H.day("2026-11-18"), place: 0), "roshiring.sleep.2026-11-18.s000")
        XCTAssertEqual(HealthIDs.stage(wakeDay: H.day("2026-11-18"), place: 7), "roshiring.sleep.2026-11-18.s007")
        XCTAssertEqual(HealthIDs.stage(wakeDay: H.day("2026-11-18"), place: 124), "roshiring.sleep.2026-11-18.s124")
        XCTAssertEqual(HealthIDs.prefix, "roshiring.")
    }

    func testWindowAndKinds() {
        XCTAssertEqual(HealthMapping.windowDays, 30)
        let window = HealthMapping.window(today: H.day("2026-11-18"))
        XCTAssertEqual(window, H.day("2026-10-20")...H.day("2026-11-18"))
        let rows = HealthSourceRows(
            window: window,
            steps: [point("2026-10-19T23:45", 5), point("2026-10-20T00:00", 6), point("2026-11-18T23:45", 7),
                    point("2026-11-19T00:00", 8)],
            nights: [H.day("2026-10-19"): H.night("2026-10-18T23:00", "2026-10-19T07:00", [("light", 480)]),
                     H.day("2026-10-20"): H.night("2026-10-19T23:00", "2026-10-20T07:00", [("light", 480)])])
        let both = HealthMapping.wanted(rows, kinds: [.steps, .sleep], map: home, now: later, zone: H.central)
        XCTAssertEqual(both.samples.map(\.syncID), [
            "roshiring.steps.2026-10-20T00:00", "roshiring.steps.2026-11-18T23:45",
            "roshiring.sleep.2026-10-20.bed", "roshiring.sleep.2026-10-20.s000",
        ])
        let stepsOnly = HealthMapping.wanted(rows, kinds: [.steps], map: home, now: later, zone: H.central)
        XCTAssertEqual(stepsOnly.samples.map(\.kind), [.steps, .steps])
        let sleepOnly = HealthMapping.wanted(rows, kinds: [.sleep], map: home, now: later, zone: H.central)
        XCTAssertEqual(sleepOnly.samples.map(\.kind), [.sleep, .sleep])
        XCTAssertEqual(HealthMapping.wanted(rows, kinds: [], map: home, now: later, zone: H.central), HealthWanted())
    }

    func testGroupsOrderByDayThenKind() {
        let a = HealthGroup(kind: .sleep, day: H.day("2026-11-17"))
        let b = HealthGroup(kind: .steps, day: H.day("2026-11-18"))
        let c = HealthGroup(kind: .sleep, day: H.day("2026-11-18"))
        XCTAssertEqual([c, b, a].sorted(), [a, b, c])
    }
}
