// RingSyncTests: the ring-safety promises (docs/PROMISES.md R2, R3) on the phone's sync and ring pin.
// A made-up ring (FakeRing), made-up addresses and identifiers, and a fixed random seed.
import Foundation
import XCTest
@testable import RingSync
import RingKit

final class PromiseSyncTests: XCTestCase {
    func test_R2_aSyncWithAnyHistoryRequestMissingNeverSetsTheClock() async throws {
        let missing: [RingCommand] = [.activity(daysAgo: 0), .activity(daysAgo: 6), .hrv(daysAgo: 0), .hrv(daysAgo: 5),
                                      .stress, .hrLog(day: SyncFixture.day(2))]
        for command in missing {
            let h = try SyncHarness(build: .owner, marker: .owner)
            h.fake.script(command, [])
            _ = await h.run()
            XCTAssertFalse(h.fake.commands.contains(where: isSetTime), "\(command)")
            XCTAssertNil(h.fake.clockSetTo, "\(command)")
        }
    }

    func test_R2_aFullSyncSetsTheClockOnceAfterEveryHistoryRequest() async throws {
        let h = try SyncHarness(build: .owner, marker: .owner)
        _ = await h.run()
        let commands = h.fake.commands
        let clock = try XCTUnwrap(commands.firstIndex(where: isSetTime))
        XCTAssertEqual(commands.filter(isSetTime).count, 1)
        XCTAssertFalse(commands[(clock + 1)...].contains(where: isHistory))
        XCTAssertTrue(commands[..<clock].contains(where: isHistory))
    }

    func test_R2_stepsOnlyNeverMovesTheClockEvenWhenRequested() async throws {
        for yesterday in [false, true] {
            let h = try SyncHarness(build: .owner, marker: .owner)
            _ = await h.run(SyncOptions(scope: .steps(yesterday: yesterday), setClock: true))
            XCTAssertTrue(h.fake.commands.contains(where: isHistory))
            XCTAssertFalse(h.fake.commands.contains(where: isSetTime))
            XCTAssertNil(h.fake.clockSetTo)
        }
    }

    private func address(_ n: UInt8) -> RingAddress { RingAddress(bytes: [0x02, 0, 0, 0, 0x01, n])! }

    private func uuid(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))!
    }

    func test_R3_liveSearchRefusesBothOrdersAndRechecksThePin() {
        let legacy = RingPin(address: address(7))
        let saved = RingPin(address: address(7), peripheralID: uuid(7))
        for pin in [legacy, saved] {
            for ids in [[7, 8], [8, 7]] {
                let scan = PinScan<Int>(pin)
                XCTAssertTrue(scan.observe(ids[0], id: uuid(ids[0]), address: address(7)))
                XCTAssertFalse(scan.observe(ids[1], id: uuid(ids[1]), address: address(7)))
                XCTAssertNil(scan.uniqueMatch(current: pin))
            }
        }
        let unique = PinScan<Int>(legacy)
        XCTAssertFalse(unique.observe(8, id: uuid(8), address: address(8)))
        XCTAssertTrue(unique.observe(7, id: uuid(7), address: address(7)))
        XCTAssertFalse(unique.observe(7, id: uuid(7), address: address(7)))
        XCTAssertEqual(unique.uniqueMatch(current: legacy)?.pin, saved)
        XCTAssertNil(unique.uniqueMatch(current: nil))
        XCTAssertNil(unique.uniqueMatch(current: saved))
        let changed = PinScan<Int>(saved)
        XCTAssertTrue(changed.observe(8, id: uuid(8), address: address(7)))
        XCTAssertNil(changed.uniqueMatch(current: saved))
    }

    func test_R3_parallelReconnectCannotBypassAConflict() {
        let pin = RingPin(address: address(7), peripheralID: uuid(7))
        for conflictFirst in [true, false] {
            let scan = PinScan<Int>(pin)
            if conflictFirst { _ = scan.observe(8, id: uuid(8), address: address(7)) }
            _ = scan.observe(7, id: uuid(7), address: nil, connected: true)
            if !conflictFirst { _ = scan.observe(8, id: uuid(8), address: address(7)) }
            XCTAssertTrue(scan.connected)
            XCTAssertNil(scan.uniqueMatch(current: pin))
        }
        let paired = RingPin(address: nil, peripheralID: uuid(7))
        let scan = PinScan<Int>(paired)
        XCTAssertTrue(scan.observe(7, id: uuid(7), address: nil, connected: true))
        XCTAssertEqual(scan.uniqueMatch(current: paired)?.peer, 7)
        XCTAssertFalse(scan.observe(7, id: uuid(7), address: address(7)))
        XCTAssertEqual(scan.uniqueMatch(current: paired)?.pin, pin)
        XCTAssertFalse(scan.observe(7, id: uuid(7), address: address(8)))
        XCTAssertNil(scan.uniqueMatch(current: paired))
    }

    func test_R3_onlyTheOneRingWithThePinnedAddressIsEverTaken() {
        var rng = SeededGenerator(5)
        let pinned = address(7)
        let pin = RingPin(address: pinned, peripheralID: uuid(7))
        for round in 0..<500 {
            var list: [RingCandidate] = []
            for i in 0..<Int(rng.next() % 6) {
                list.append(RingCandidate(peripheralID: uuid(100 + i), address: address(UInt8(20 + i)), name: "R09_\(i)",
                                          rssi: -50))
            }
            // Rings with no address seen and another identifier: never the pinned one.
            for i in 0..<Int(rng.next() % 3) {
                list.append(RingCandidate(peripheralID: uuid(200 + i), address: nil, name: "R10_\(i)", rssi: -60))
            }
            let copies = Int(rng.next() % 3)
            for i in 0..<copies {
                // The pinned address, seen with any identifier (CoreBluetooth may hand out a new one).
                list.append(RingCandidate(peripheralID: uuid(300 + i), address: pinned, name: nil, rssi: -40))
            }
            list.shuffle(using: &rng)
            switch pin.match(in: list) {
            case .notFound: XCTAssertEqual(copies, 0, "round \(round)")
            case .one(let ring): XCTAssertEqual(copies, 1); XCTAssertEqual(ring.address, pinned)
            case .several(let rings): XCTAssertEqual(rings.count, copies); XCTAssertGreaterThan(copies, 1)
            }
        }
    }

    func test_R3_aRingThatCannotBeShownToBeYoursIsNeverPinnedSilently() {
        let pin = RingPin(address: address(7), peripheralID: uuid(7))
        // Advertising with no address and not paired: nothing could prove it later.
        XCTAssertEqual(RingPin.choice(RingCandidate(peripheralID: uuid(1), address: nil, name: "R09", rssi: -40),
                                      current: pin), .cannotPin)
        // Another ring paired to this phone, while the pin has an address: ask first.
        let otherPaired = RingCandidate(peripheralID: uuid(2), address: nil, name: "R09", rssi: 0, pairedToThisPhone: true)
        XCTAssertTrue(RingPin.needsConfirmation(otherPaired, current: pin))
        // A paired ring with another identifier never matches an address-checked pin.
        XCTAssertEqual(pin.match(in: [otherPaired]), .notFound)
    }
}

/// A seeded generator for shuffles (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

