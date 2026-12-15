// RingGuardTests: gesture access (the gesture design, stage A, reads only). Packets are made by hand.
// `.none` (the default) refuses every 0x3B packet as before; `.read` admits exactly `3B 01 01` followed by
// 00 to byte 14, in read-only mode or higher. `3B 02 01 03` (the prayer counter) is refused in every
// context with its own reason. 0x3C, 0x02 and 0x1D stay refused in every context.
import Foundation
import XCTest
@testable import RingGuard
import RingProtocol
import RingTime

final class GestureGuardTests: XCTestCase {
    let read = packet(0x3B, [0x01, 0x01])

    func ctx(_ mode: GuardMode, _ gesture: GestureAccess, historyPulled: Bool = true) -> GuardContext {
        GuardContext(buildMode: mode, markerMode: mode, hostNow: testNow, historyPulled: historyPulled, gesture: gesture)
    }

    func verdict(_ p: [UInt8], _ context: GuardContext) -> GuardVerdict {
        PacketGuard.verdict(p, on: .uartWrite, context: context)
    }

    /// Every context the tests try: each mode, each gesture access, with and without the history flag.
    var everyContext: [GuardContext] {
        var out: [GuardContext] = []
        for mode in GuardMode.allCases {
            for gesture: GestureAccess in [.none, .read] {
                for pulled in [false, true] { out.append(ctx(mode, gesture, historyPulled: pulled)) }
            }
        }
        return out
    }

    func testTheReadIsExactly3B0101ThenZeros() {
        XCTAssertEqual(read, [0x3B, 0x01, 0x01] + [UInt8](repeating: 0, count: 12) + [0x3D])
        XCTAssertEqual(read, try RingCommand.gestureRead.encoded().bytes)
    }

    func testTheDefaultContextHasNoGestureAccess() {
        XCTAssertEqual(GuardContext(buildMode: .live, markerMode: .live, hostNow: testNow).gesture, .none)
        XCTAssertEqual(GuardContext(buildMode: .live, markerMode: .live, hostNow: testNow, historyPulled: true).gesture,
                       .none)
        XCTAssertEqual(context().gesture, .none)
    }

    func testWithoutGestureAccessEvery3BPacketIsRefusedAsBefore() {
        for mode in GuardMode.allCases {
            for pulled in [false, true] {
                let c = ctx(mode, .none, historyPulled: pulled)
                let refusal = verdict(read, c).refusal
                XCTAssertEqual(refusal?.kind, .notOnAllowList, "\(mode)")
                XCTAssertEqual(refusal?.reason, "command 0x3b is not on the allow-list")
                XCTAssertFalse(PacketGuard.verdict(.gestureRead, context: c).isAllowed, "\(mode)")
                XCTAssertThrowsError(try PacketGuard.prepare(.gestureRead, context: c), "\(mode)")
            }
        }
    }

    func testWithReadAccessTheReadPassesFromReadOnlyUp() throws {
        for mode in [GuardMode.readOnly, .owner, .live] {
            for pulled in [false, true] {
                let c = ctx(mode, .read, historyPulled: pulled)
                XCTAssertEqual(verdict(read, c), .allow, "\(mode)")
                let write = try PacketGuard.prepare(.gestureRead, context: c)
                XCTAssertEqual(write.bytes, read)
                XCTAssertEqual(write.target, .uartWrite)
                XCTAssertEqual(write.writeKind, .withoutResponse)
            }
        }
    }

    func testProbeRefusesEvery3BPacket() {
        for gesture: GestureAccess in [.none, .read] {
            for p in [read, packet(0x3B, [0x01]), packet(0x3B, [0x02, 0x01, 0x00, 0x05])] {
                XCTAssertFalse(verdict(p, ctx(.probe, gesture)).isAllowed)
            }
        }
        XCTAssertEqual(verdict(read, ctx(.probe, .read)).refusal?.kind, .mode)
        XCTAssertEqual(PacketGuard.verdict(.gestureRead, context: ctx(.probe, .read)).refusal?.kind, .mode)
    }

    func testTheMarkerLowersTheReadToo() {
        // Effective mode min(build, marker): a probe marker refuses the read even with read access.
        let lowered = GuardContext(buildMode: .owner, markerMode: .probe, hostNow: testNow, gesture: .read)
        XCTAssertEqual(verdict(read, lowered).refusal?.kind, .mode)
        let lowBuild = GuardContext(buildMode: .probe, markerMode: .live, hostNow: testNow, gesture: .read)
        XCTAssertEqual(verdict(read, lowBuild).refusal?.kind, .mode)
        let readOnlyMarker = GuardContext(buildMode: .owner, markerMode: .readOnly, hostNow: testNow, gesture: .read)
        XCTAssertEqual(verdict(read, readOnlyMarker), .allow)
    }

    func testANonZeroByteAfterTheReadIsRefused() {
        for offset in 3...14 {
            for value: UInt8 in [0x01, 0x05, 0xFF] {
                var payload = [UInt8](repeating: 0, count: 14)
                payload[0] = 0x01
                payload[1] = 0x01
                payload[offset - 1] = value
                let p = packet(0x3B, payload)
                XCTAssertEqual(p[offset], value)
                for mode in GuardMode.allCases {
                    XCTAssertFalse(verdict(p, ctx(mode, .read)).isAllowed, "byte \(offset) = \(value), \(mode)")
                }
                XCTAssertEqual(verdict(p, ctx(.live, .read)).refusal?.kind, .payloadShape, "byte \(offset)")
            }
        }
    }

    func testOnlyTheRead3BShapePassesWithReadAccess() {
        // Bytes 1 and 2 swept (bytes 3 to 14 zero): only 01 01 passes. No write shape, no other mode.
        var passed: [[UInt8]] = []
        for b1 in 0...255 {
            for b2: UInt8 in [0x00, 0x01, 0x02, 0x03, 0x05, 0x07, 0xFF] {
                let p = packet(0x3B, [UInt8(b1), b2])
                if verdict(p, ctx(.live, .read)).isAllowed { passed.append(Array(p[1...2])) }
            }
        }
        XCTAssertEqual(passed, [[0x01, 0x01]])
        // The design's write shapes (music on, off, and every other mode) are refused with read access.
        for mode: UInt8 in 0...10 {
            for strength: UInt8 in [0x00, 0x01, 0x05, 0x0A] {
                let p = packet(0x3B, [0x02, 0x01, mode, strength])
                for c in everyContext {
                    XCTAssertFalse(verdict(p, c).isAllowed, "3B 02 01 \(mode) \(strength)")
                }
            }
        }
    }

    func testThePrayerCounterIsRefusedInEveryContextWithItsOwnReason() {
        for tail: [UInt8] in [[], [0x05], [0x01], [0x0A, 0x00, 0x01], [0xFF]] {
            let p = packet(0x3B, [0x02, 0x01, 0x03] + tail)
            for c in everyContext {
                let refusal = verdict(p, c).refusal
                XCTAssertEqual(refusal?.kind, .forbiddenCommand, "\(c)")
                XCTAssertEqual(refusal?.reason, "gesture setting 3b 02 01 03 (prayer counter) is never sent")
            }
        }
        // No other packet gets that reason.
        let other = verdict(packet(0x3B, [0x02, 0x01, 0x01, 0x05]), ctx(.live, .read)).refusal
        XCTAssertNotEqual(other?.reason, "gesture setting 3b 02 01 03 (prayer counter) is never sent")
        XCTAssertNotNil(other)
    }

    func test3CAndTheGestureEventIdsStayRefusedInEveryContext() {
        let payloads: [[UInt8]] = [[], [0x01], [0x01, 0x01], [0x02, 0x01, 0x01, 0x05], [0x04], [0x05], [0x06],
                                   [0x02], [UInt8](repeating: 0xFF, count: 14)]
        for cmd: UInt8 in [0x3C, 0x02, 0x1D] {
            for payload in payloads {
                for c in everyContext {
                    let refusal = verdict(packet(cmd, payload), c).refusal
                    XCTAssertEqual(refusal?.kind, .notOnAllowList, "\(PacketGuard.hex(cmd)) \(payload) \(c)")
                }
            }
        }
        // 0xA1 stays forbidden by name, whatever the gesture access.
        for c in everyContext {
            XCTAssertEqual(verdict(packet(0xA1, [0x03]), c).refusal?.kind, .forbiddenCommand)
        }
    }

    func testReadAccessChangesNothingElse() {
        // Every standard UART and V2 packet gets the same verdict with and without gesture read access,
        // except the exact 0x3B read request.
        let samples: [(String, [UInt8])] = [
            (GuardCharacteristic.uartWrite.uuidString, read),
            (GuardCharacteristic.uartWrite.uuidString, packet(0x03, [])),
            (GuardCharacteristic.uartWrite.uuidString, packet(0x43, [0x00, 0x0F, 0x00, 0x5F, 0x01])),
            (GuardCharacteristic.uartWrite.uuidString, packet(0x15, [0x00])),
            (GuardCharacteristic.uartWrite.uuidString, packet(0x3B, [0x02, 0x01, 0x01, 0x05])),
            (GuardCharacteristic.uartWrite.uuidString, packet(0x3B, [0x02, 0x01, 0x00, 0x05])),
            (GuardCharacteristic.uartWrite.uuidString, packet(0x3C, [0x01])),
            (GuardCharacteristic.uartWrite.uuidString, packet(0x08, [])),
            (GuardCharacteristic.uartWrite.uuidString, packet(0xFF, [])),
            (GuardCharacteristic.v2Write.uuidString, [0xBC, 0x27, 0x01, 0x00, 0xFF, 0xFF, 0x00]),
            (uartNotifyUUID, packet(0x03, [])),
        ]
        for mode in GuardMode.allCases {
            for (target, p) in samples {
                let without = PacketGuard.verdict(p, characteristic: target, context: ctx(mode, .none)).isAllowed
                let with = PacketGuard.verdict(p, characteristic: target, context: ctx(mode, .read)).isAllowed
                if target == GuardCharacteristic.uartWrite.uuidString && p == read && mode >= .readOnly {
                    XCTAssertFalse(without)
                    XCTAssertTrue(with)
                } else {
                    XCTAssertEqual(without, with, "\(target) \(mode)")
                }
            }
        }
    }

    func testDefaultContextRefusesAll3BAnd3CShapes() {
        // Without explicit gesture access, every 0x3B and 0x3C packet is refused even in live mode.
        let shapes: [[UInt8]] = [
            read,
            packet(0x3B, [0x02, 0x01, 0x01, 0x05]),
            packet(0x3B, [0x02, 0x01, 0x00, 0x05]),
            packet(0x3B, [0x02, 0x01, 0x03, 0x05]),
            packet(0x3C, [0x01]),
        ]
        for p in shapes {
            XCTAssertFalse(verdict(p, context(.live, historyPulled: true)).isAllowed)
        }
    }
}
