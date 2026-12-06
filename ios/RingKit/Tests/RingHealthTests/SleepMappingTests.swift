// RingHealthTests: one night to samples. The stage table, the in-bed span, the asleep total against the
// app's own, stages that are not written, nights that are skipped or wait, the places, and the time zone.
// Source of truth: HealthMapping's documented rules (HealthMapping.swift) and RingScores' asleep minutes.
// Synthetic nights only.
import XCTest
import RingHealth
@testable import RingScores
import RingStore
import RingTime

final class SleepMappingTests: XCTestCase {
    private let home = RingClockMap(sets: [H.set("2026-11-16T07:42:10", -21600)], zone: H.central)
    private let later = H.unix("2026-12-01T00:00", 0)
    private let wake = H.day("2026-11-18")
    private var group: HealthGroup { HealthGroup(kind: .sleep, day: wake) }

    private func map(_ night: RingStore.SleepSession, map: RingClockMap? = nil, now: Int64? = nil,
                     zone: any ZoneRules = H.central) -> HealthWanted {
        HealthMapping.sleepSamples(night, wakeDay: wake, map: map ?? home, now: now ?? later, zone: zone)
    }

    private func ids(_ w: HealthWanted) -> [String] { w.samples.map(\.syncID) }

    func testStageValues() {
        let night = H.night("2026-11-17T23:00", "2026-11-18T05:30",
                            [("light", 30), ("deep", 20), ("rem", 25), ("awake", 5), ("0x06", 10), ("light", 40)])
        let w = map(night)
        XCTAssertEqual(w.samples.map(\.sleep), [.inBed, .core, .deep, .rem, .awake, .core])
        XCTAssertEqual(ids(w), ["roshiring.sleep.2026-11-18.bed", "roshiring.sleep.2026-11-18.s000",
                                "roshiring.sleep.2026-11-18.s001", "roshiring.sleep.2026-11-18.s002",
                                "roshiring.sleep.2026-11-18.s003", "roshiring.sleep.2026-11-18.s004"])
        // Each stage from its stored start for its minutes; the unknown code is not written but keeps its time.
        let t0 = H.unix("2026-11-17T23:00", -21600)
        XCTAssertEqual(w.samples.dropFirst().map { $0.start - t0 }, [0, 1800, 3000, 4500, 5400])
        XCTAssertEqual(w.samples.dropFirst().map { $0.end - $0.start }, [1800, 1200, 1500, 300, 2400])
        XCTAssertTrue(w.samples.allSatisfy { $0.kind == .sleep && $0.day == wake && $0.steps == nil && $0.version == 0 })
        XCTAssertEqual(HealthSleepValue.inBed.rawValue, 0)
        XCTAssertEqual([HealthSleepValue.awake, .core, .deep, .rem].map(\.rawValue), [2, 3, 4, 5])
        // Places follow time order, whatever the order the stages come in.
        var shuffled = night
        shuffled.stages.reverse()
        XCTAssertEqual(map(shuffled), w)
    }

    func testInBedCoversStages() {
        // The stages run 20 minutes past the stored end: in bed ends with the last stage.
        let long = map(H.night("2026-11-17T23:00", "2026-11-18T06:00", [("light", 200), ("deep", 100), ("rem", 140)]))
        XCTAssertEqual(long.samples[0].sleep, .inBed)
        XCTAssertEqual(long.samples[0].start, H.unix("2026-11-17T23:00", -21600))
        XCTAssertEqual(long.samples[0].end, H.unix("2026-11-18T06:20", -21600))
        XCTAssertEqual(long.samples[0].end, long.samples.last!.end)
        // The stages end before the stored end: in bed ends at the stored end.
        let short = map(H.night("2026-11-17T23:00", "2026-11-18T06:00", [("light", 200), ("deep", 100)]))
        XCTAssertEqual(short.samples[0].end, H.unix("2026-11-18T06:00", -21600))
        // Every stage lies inside in bed, and no two stages overlap.
        for w in [long, short] {
            let bed = w.samples[0]
            for s in w.samples.dropFirst() { XCTAssertTrue(s.start >= bed.start && s.end <= bed.end) }
            for (a, b) in zip(w.samples.dropFirst(), w.samples.dropFirst(2)) { XCTAssertLessThanOrEqual(a.end, b.start) }
        }
    }

    func testAsleepEqualsAppAsleep() {
        let night = H.night("2026-11-17T22:40", "2026-11-18T06:10",
                            [("awake", 10), ("light", 95), ("deep", 42), ("0x07", 6), ("light", 0), ("rem", 33),
                             ("awake", 4), ("light", 120), ("rem", 51), ("deep", 18), ("awake", 7)])
        let w = map(night)
        let asleepSeconds = w.samples.filter { [.core, .deep, .rem].contains($0.sleep) }.map { $0.end - $0.start }.reduce(0, +)
        let stages = night.stages.map { RingScores.SleepStage(start: $0.start!, stage: $0.stage, minutes: $0.minutes) }
        XCTAssertEqual(asleepSeconds, Int64(Scores.asleepMinutes(Scores.stageMinutes(stages))) * 60)
        XCTAssertEqual(asleepSeconds / 60, 95 + 42 + 33 + 120 + 51 + 18)
    }

    func testZeroMinuteStageSkipped() {
        let w = map(H.night("2026-11-17T23:00", "2026-11-18T06:00", [("light", 30), ("deep", 0), ("rem", 20)]))
        XCTAssertEqual(w.samples.map(\.sleep), [.inBed, .core, .rem])
        XCTAssertEqual(ids(w).last, "roshiring.sleep.2026-11-18.s001")
        XCTAssertTrue(w.samples.allSatisfy { $0.end > $0.start })
    }

    func testOverlappingStagesSkipNight() {
        var night = H.night("2026-11-17T23:00", "2026-11-18T06:00", [("light", 30), ("deep", 30)])
        night.stages[1].start = H.m("2026-11-17T23:20")   // starts inside the first stage
        let w = map(night)
        XCTAssertEqual(w.samples, [])
        XCTAssertEqual(w.skippedGroups, [group])
        XCTAssertEqual(w.skippedNights, 1)
        XCTAssertEqual(w.clockSkips, 0)
        XCTAssertEqual(w.keepIDs, [])
    }

    func testNoStagesWritesNothing() {
        // No written stage: no lone in-bed sample, nothing kept, nothing counted (an earlier copy is not wanted).
        for stages in [[], [("0x06", 30)], [("light", 0), ("deep", 0)]] as [[(String, Int)]] {
            XCTAssertEqual(map(H.night("2026-11-17T23:00", "2026-11-18T06:00", stages)), HealthWanted())
        }
    }

    func testPlaceIdentifiersStableWhenStartMoves() {
        let stages = [("light", 60), ("deep", 45), ("rem", 30), ("awake", 5), ("light", 90)]
        let first = map(H.night("2026-11-17T23:00", "2026-11-18T06:00", stages))
        let moved = map(H.night("2026-11-17T23:04", "2026-11-18T06:00", stages))
        XCTAssertEqual(ids(first), ids(moved))
        XCTAssertEqual(zip(first.samples, moved.samples).map { $1.start - $0.start }, [240, 240, 240, 240, 240, 240])
    }

    func testThreeDigitPlaces() {
        XCTAssertEqual(HealthIDs.maxStages, 125)
        let full = (0..<125).map { ($0 % 2 == 0 ? "light" : "deep", 1) }
        let w = map(H.night("2026-11-18T01:00", "2026-11-18T03:05", full))
        XCTAssertEqual(w.samples.count, 126)
        XCTAssertEqual(ids(w)[1], "roshiring.sleep.2026-11-18.s000")
        XCTAssertEqual(ids(w)[11], "roshiring.sleep.2026-11-18.s010")
        XCTAssertEqual(ids(w).last, "roshiring.sleep.2026-11-18.s124")
        // One more written stage has no identifier: the night is left as it is and counted.
        let over = map(H.night("2026-11-18T01:00", "2026-11-18T03:06", full + [("rem", 1)]))
        XCTAssertEqual(over.samples, [])
        XCTAssertEqual(over.skippedGroups, [group])
        XCTAssertEqual(over.skippedNights, 1)
        XCTAssertEqual(over.clockSkips, 0)
    }

    func testTimeZoneKeyWholeNightOrNone() {
        // No log: the night across the fall-back change is placed with -18000, the zone's offset at its real
        // start. Every sample carries the zone, also the stages after the change.
        let night = H.night("2026-10-31T23:00", "2026-11-01T07:00", [("light", 120), ("deep", 120), ("rem", 120), ("light", 120)])
        let preLog = RingClockMap(sets: [], zone: H.central)
        let all = HealthMapping.sleepSamples(night, wakeDay: H.day("2026-11-01"), map: preLog, now: later, zone: H.central)
        XCTAssertEqual(all.samples.count, 5)
        XCTAssertTrue(all.samples.last!.start >= H.fallChange)
        XCTAssertEqual(Set(all.samples.map(\.timeZoneID)), ["Test/Central"])
        // The ring still on -21600 from an earlier set while the zone says -18000 at the night's start: none.
        let ring = RingClockMap(sets: [H.set("2026-10-30T07:40:00", -21600)], zone: H.central)
        let none = HealthMapping.sleepSamples(night, wakeDay: H.day("2026-11-01"), map: ring, now: later, zone: H.central)
        XCTAssertEqual(none.samples.count, 5)
        XCTAssertEqual(none.samples.first!.start, H.unix("2026-10-31T23:00", -21600))
        XCTAssertEqual(Set(none.samples.map(\.timeZoneID)), [nil])
        // The ring still on -18000 after the change: the night starts at 08:00 UTC, where the zone says
        // -21600, so none (read at 03:00 UTC, its wall start, the zone would still say -18000).
        let summer = RingClockMap(sets: [H.set("2026-10-31T07:40:00", -18000)], zone: H.central)
        let after = HealthMapping.sleepSamples(H.night("2026-11-01T03:00", "2026-11-01T09:00", [("light", 360)]),
                                               wakeDay: H.day("2026-11-01"), map: summer, now: later, zone: H.central)
        XCTAssertEqual(after.samples.count, 2)
        XCTAssertEqual(after.samples.first!.start, H.unix("2026-11-01T03:00", -18000))
        XCTAssertEqual(Set(after.samples.map(\.timeZoneID)), [nil])
    }

    func testStageWithNoStartFollowsTheOneBefore() {
        let night = RingStore.SleepSession(start: H.m("2026-11-17T23:00"), end: H.m("2026-11-18T06:00"), stages: [
            RingStore.SleepStage(start: H.m("2026-11-17T23:00"), stage: "light", minutes: 30),
            RingStore.SleepStage(start: nil, stage: "0x06", minutes: 10),
            RingStore.SleepStage(start: nil, stage: "deep", minutes: 20),
        ])
        let w = map(night)
        XCTAssertEqual(ids(w), ["roshiring.sleep.2026-11-18.bed", "roshiring.sleep.2026-11-18.s000",
                                "roshiring.sleep.2026-11-18.s001"])
        let t0 = H.unix("2026-11-17T23:00", -21600)
        XCTAssertEqual(w.samples.map { $0.start - t0 }, [0, 0, 2400])
        XCTAssertEqual(w.skippedGroups, [])
    }

    func testNightHeldBackUntilItEnds() {
        let night = H.night("2026-11-17T23:00", "2026-11-18T06:00", [("light", 420)])
        let end = H.unix("2026-11-18T06:00", -21600)
        XCTAssertEqual(map(night, now: end - 300).samples.count, 2)
        let waiting = map(night, now: end - 301)
        XCTAssertEqual(waiting.samples, [])
        XCTAssertEqual(waiting.skippedGroups, [group])
        XCTAssertEqual(waiting.skippedNights, 0)
        XCTAssertEqual(waiting.clockSkips, 0)
    }

    func testClockSkippedNightLeftAsItIs() {
        let straddle = RingClockMap(sets: [H.set("2026-11-16T07:40:00", -21600), H.set("2026-11-18T03:00:00", -18000)],
                                    zone: H.central)
        let w = map(H.night("2026-11-17T23:00", "2026-11-18T06:00", [("light", 420)]), map: straddle)
        XCTAssertEqual(w.samples, [])
        XCTAssertEqual(w.skippedGroups, [group])
        XCTAssertEqual(w.skippedNights, 1)
        XCTAssertEqual(w.clockSkips, 1)
    }
}
