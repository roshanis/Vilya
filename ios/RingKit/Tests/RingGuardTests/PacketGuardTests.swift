// RingGuardTests: the guard's rules one by one. Packets are made by hand from docs/PROTOCOL.md;
// the expected answers come from ring_guard.py and the iPhone plan's "The guard" section.
import Foundation
import XCTest
@testable import RingGuard
import RingTime

final class PacketGuardTests: XCTestCase {
    func kind(_ p: [UInt8], _ ctx: GuardContext = context(), on target: GuardCharacteristic = .uartWrite) -> GuardRefusal.Kind? {
        PacketGuard.verdict(p, on: target, context: ctx).refusal?.kind
    }

    func assertAllowed(_ p: [UInt8], _ ctx: GuardContext = context(), file: StaticString = #filePath, line: UInt = #line) {
        let verdict = PacketGuard.verdict(p, on: .uartWrite, context: ctx)
        XCTAssertEqual(verdict, .allow, "\(p.map { PacketGuard.hex($0) }.joined()): \(verdict.refusal?.reason ?? "")",
                       file: file, line: line)
    }

    // MARK: - Characteristics

    func testOnlyTheTwoWriteCharacteristics() {
        let battery = packet(0x03)
        let ctx = context()
        XCTAssertEqual(PacketGuard.verdict(battery, characteristic: GuardCharacteristic.uartWrite.uuidString, context: ctx), .allow)
        XCTAssertEqual(PacketGuard.verdict(battery, characteristic: GuardCharacteristic.uartWrite.uuidString.lowercased(),
                                           context: ctx), .allow)
        for other in [uartNotifyUUID, "6E400002", "2A4D", "", "FEE7", "DE5BF729" + GuardCharacteristic.v2Base,
                      "DE5BF728" + GuardCharacteristic.v2Base, "6E40FFF0" + GuardCharacteristic.uartBase,
                      GuardCharacteristic.uartWrite.uuidString + " "] {
            XCTAssertEqual(PacketGuard.verdict(battery, characteristic: other, context: ctx).refusal?.kind,
                           .characteristic, other)
        }
        // A UART packet on the V2 write, and a V2 frame on the UART write, are both refused.
        XCTAssertEqual(kind(battery, on: .v2Write), .notOnAllowList)
        XCTAssertEqual(kind(PacketGuard.v2Frames[0]), .length)
        XCTAssertEqual(GuardCharacteristic(uuidString: GuardCharacteristic.v2Write.uuidString), .v2Write)
    }

    // MARK: - ring_guard.py's checks

    func testLengthAndChecksum() {
        let good = packet(0x03)
        XCTAssertEqual(kind(Array(good.prefix(15))), .length)
        XCTAssertEqual(kind(good + [0]), .length)
        XCTAssertEqual(kind([]), .length)
        var bad = good
        bad[15] &+= 1
        XCTAssertEqual(kind(bad), .checksum)
    }

    func testForbiddenIdsAreRefusedWithAnyPayload() {
        for cmd: UInt8 in [0x08, 0xFF, 0xC9, 0xCA, 0x7F, 0x80, 0x04, 0x0F, 0xA1, 0x1E] {
            for payload: [UInt8] in [[], [0x33], [0x01], [0x02, 0x01], [UInt8](repeating: 0xFF, count: 14)] {
                XCTAssertEqual(kind(packet(cmd, payload)), .forbiddenCommand, PacketGuard.hex(cmd))
            }
        }
        XCTAssertEqual(PacketGuard.verdict(packet(0x08), on: .uartWrite, context: context()).refusal?.reason,
                       "command 0x08 (power off) is forbidden")
    }

    func testOnlyAllowListedIdsCanEverPass() {
        let payloads: [[UInt8]] = [[], [0x01], [0x02, 0x01], [0x01, 0x01], [0x00, 0x0F, 0x00, 0x5F, 0x01]]
        for id in 0...255 {
            let cmd = UInt8(id)
            for payload in payloads where PacketGuard.verdict(packet(cmd, payload), on: .uartWrite, context: context()).isAllowed {
                XCTAssertTrue(PacketGuard.allowedCommands.contains(cmd), PacketGuard.hex(cmd))
            }
            if !PacketGuard.allowedCommands.contains(cmd) && PacketGuard.forbiddenCommands[cmd] == nil {
                XCTAssertEqual(kind(packet(cmd)), .notOnAllowList, PacketGuard.hex(cmd))
            }
        }
        XCTAssertTrue(PacketGuard.allowedCommands.isDisjoint(with: Set(PacketGuard.forbiddenCommands.keys)))
    }

    func testSettingsDeleteIsRefused() {
        for cmd: UInt8 in [0x16, 0x2C, 0x36, 0x38] {
            XCTAssertEqual(kind(packet(cmd, [0x03])), .settingsDelete)
        }
        XCTAssertEqual(kind(packet(0x3A, [0x03, 0x03])), .settingsDelete)
    }

    func testSettingsExactlyAsRecorded() {
        // Reads.
        for cmd: UInt8 in [0x16, 0x2C, 0x36, 0x38] { assertAllowed(packet(cmd, [0x01])) }
        assertAllowed(packet(0x3A, [0x03, 0x01]))
        // Writes.
        for minutes in stride(from: 5, through: 60, by: 5) {
            assertAllowed(packet(0x16, [0x02, 0x01, UInt8(minutes)]))
            assertAllowed(packet(0x16, [0x02, 0x02, UInt8(minutes)]))
        }
        for cmd: UInt8 in [0x2C, 0x36, 0x38] {
            assertAllowed(packet(cmd, [0x02, 0x01]))
            assertAllowed(packet(cmd, [0x02, 0x00]))
            XCTAssertEqual(kind(packet(cmd, [0x02, 0x02])), .payloadShape)
        }
        assertAllowed(packet(0x3A, [0x03, 0x02, 0x00]))
        assertAllowed(packet(0x3A, [0x03, 0x02, 0x01]))
        // Wrong shapes.
        XCTAssertEqual(kind(packet(0x16, [0x02, 0x01, 0x07])), .payloadShape)
        XCTAssertEqual(kind(packet(0x16, [0x02, 0x01, 0x41])), .payloadShape)
        XCTAssertEqual(kind(packet(0x16, [0x02, 0x00, 0x0A])), .payloadShape)
        XCTAssertEqual(kind(packet(0x16, [0x00])), .payloadShape)
        XCTAssertEqual(kind(packet(0x16, [0x04])), .payloadShape)
        XCTAssertEqual(kind(packet(0x16, [0x01, 0x00, 0x00, 0x05])), .payloadShape)   // a stray byte
        XCTAssertEqual(kind(packet(0x2C, [0x02, 0x01, 0x1E])), .payloadShape)
        XCTAssertEqual(kind(packet(0x3A, [0x01])), .payloadShape)
        XCTAssertEqual(kind(packet(0x3A, [0x03, 0x02, 0x02])), .payloadShape)
        XCTAssertEqual(kind(packet(0x3A, [0x03, 0x01, 0x01])), .payloadShape)
    }

    // MARK: - The tightened shapes

    func testActivityShape() {
        for day: UInt8 in 0...6 { assertAllowed(packet(0x43, [day, 0x0F, 0x00, 0x5F, 0x01])) }
        XCTAssertEqual(kind(packet(0x43, [0x07, 0x0F, 0x00, 0x5F, 0x01])), .payloadShape)
        XCTAssertEqual(kind(packet(0x43, [0x00, 0x0F, 0x00, 0x5F, 0x00])), .payloadShape)
        XCTAssertEqual(kind(packet(0x43, [0x00, 0x0F, 0x00, 0x5F, 0x01, 0x01])), .payloadShape)
        XCTAssertEqual(kind(packet(0x43)), .payloadShape)
    }

    func testHrvAndStressShapes() {
        for day in 0...6 { assertAllowed(packet(0x39, le32(Int64(day)))) }
        XCTAssertEqual(kind(packet(0x39, le32(7))), .payloadShape)
        XCTAssertEqual(kind(packet(0x39, le32(0x0100))), .payloadShape)
        XCTAssertEqual(kind(packet(0x39, le32(0) + [0x01])), .payloadShape)
        assertAllowed(packet(0x37))
        XCTAssertEqual(kind(packet(0x37, [0x01])), .payloadShape)
        assertAllowed(packet(0x03))
        XCTAssertEqual(kind(packet(0x03, [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01])),
                       .payloadShape)
    }

    func testHeartRateLogDay() {
        for daysAgo in 0...7 { assertAllowed(packet(0x15, dayStamp(daysAgo))) }
        XCTAssertEqual(kind(packet(0x15, dayStamp(8))), .dayOutOfRange)
        XCTAssertEqual(kind(packet(0x15, dayStamp(-1))), .dayOutOfRange)
        XCTAssertEqual(kind(packet(0x15, le32(0))), .dayOutOfRange)
        XCTAssertEqual(kind(packet(0x15, dayStamp(1, extra: 60))), .payloadShape)
        XCTAssertEqual(kind(packet(0x15, dayStamp(1) + [0x01])), .payloadShape)
        // "Today" is the host's naive wall-clock day: just after midnight, yesterday is 1 day ago.
        let earlyNow = WallSecond(iso: "2026-03-14T00:00:30")!
        XCTAssertEqual(kind(packet(0x15, dayStamp(0, now: earlyNow)), context(now: earlyNow)), nil)
        XCTAssertEqual(kind(packet(0x15, dayStamp(8, now: earlyNow)), context(now: earlyNow)), .dayOutOfRange)
    }

    func testSetTime() {
        assertAllowed(packet(0x01, clockPayload(testNow)))
        assertAllowed(packet(0x01, clockPayload(testNow, language: 0)))
        let plus120 = WallSecond(secondsSince1970: testNow.secondsSince1970 + 120)!
        let minus120 = WallSecond(secondsSince1970: testNow.secondsSince1970 - 120)!
        let plus121 = WallSecond(secondsSince1970: testNow.secondsSince1970 + 121)!
        let minus121 = WallSecond(secondsSince1970: testNow.secondsSince1970 - 121)!
        assertAllowed(packet(0x01, clockPayload(plus120)))
        assertAllowed(packet(0x01, clockPayload(minus120)))
        XCTAssertEqual(kind(packet(0x01, clockPayload(plus121))), .clockOutOfRange)
        XCTAssertEqual(kind(packet(0x01, clockPayload(minus121))), .clockOutOfRange)
        // Only after the history pull.
        XCTAssertEqual(kind(packet(0x01, clockPayload(testNow)), context(historyPulled: false)), .needsHistoryFirst)
        // Valid BCD and a real date and time.
        XCTAssertEqual(kind(packet(0x01, [0x26, 0x1A, 0x14, 0x09, 0x26, 0x53, 0x01])), .payloadShape)
        XCTAssertEqual(kind(packet(0x01, [0x26, 0x02, 0x30, 0x09, 0x26, 0x53, 0x01])), .payloadShape)
        XCTAssertEqual(kind(packet(0x01, [0x26, 0x03, 0x14, 0x24, 0x00, 0x00, 0x01])), .payloadShape)
        XCTAssertEqual(kind(packet(0x01, [0x26, 0x03, 0x14, 0x09, 0x60, 0x00, 0x01])), .payloadShape)
        XCTAssertEqual(kind(packet(0x01, [0x26, 0x03, 0x14, 0x09, 0x26, 0x60, 0x01])), .payloadShape)
        XCTAssertEqual(kind(packet(0x01, clockPayload(testNow, language: 2))), .payloadShape)
        XCTAssertEqual(kind(packet(0x01, clockPayload(testNow) + [0x01])), .payloadShape)
        XCTAssertEqual(kind(packet(0x01)), .payloadShape)
    }

    func testLiveStartAndStop() {
        assertAllowed(packet(0x69, [0x01, 0x01]))
        assertAllowed(packet(0x69, [0x03, 0x25]))
        assertAllowed(packet(0x6A, [0x01, 0x00, 0x00]))
        assertAllowed(packet(0x6A, [0x03, 0x00, 0x00]))
        XCTAssertEqual(kind(packet(0x69, [0x02, 0x01])), .payloadShape)
        XCTAssertEqual(kind(packet(0x69, [0x01, 0x25])), .payloadShape)
        XCTAssertEqual(kind(packet(0x69, [0x01, 0x01, 0x01])), .payloadShape)
        XCTAssertEqual(kind(packet(0x6A, [0x02])), .payloadShape)
        XCTAssertEqual(kind(packet(0x6A, [0x01, 0x00, 0x05])), .payloadShape)
        XCTAssertEqual(kind(packet(0x1E, [0x33])), .forbiddenCommand)
    }

    func testV2Frames() {
        for frame in PacketGuard.v2Frames {
            XCTAssertEqual(PacketGuard.verdict(frame, on: .v2Write, context: context(.readOnly)), .allow)
            XCTAssertEqual(kind(frame, context(.probe), on: .v2Write), .mode)
            XCTAssertEqual(kind(Array(frame.dropLast()), on: .v2Write), .notOnAllowList)
            XCTAssertEqual(kind(frame + [0x00], on: .v2Write), .notOnAllowList)
            for i in frame.indices {
                var changed = frame
                changed[i] ^= 0x01
                XCTAssertEqual(kind(changed, on: .v2Write), .notOnAllowList)
            }
        }
        XCTAssertEqual(kind([], on: .v2Write), .notOnAllowList)
    }

    // MARK: - Modes

    func testEffectiveModeIsTheLowerOne() {
        for build in GuardMode.allCases {
            for marker in GuardMode.allCases {
                let ctx = GuardContext(buildMode: build, markerMode: marker, hostNow: testNow)
                XCTAssertEqual(ctx.effectiveMode, min(build, marker))
                XCTAssertLessThanOrEqual(ctx.effectiveMode, build)
                XCTAssertLessThanOrEqual(ctx.effectiveMode, marker)
            }
        }
        // A lowered marker wins over the build.
        let lowered = GuardContext(buildMode: .owner, markerMode: .readOnly, hostNow: testNow, historyPulled: true)
        XCTAssertEqual(kind(packet(0x01, clockPayload(testNow)), lowered), .mode)
        let lowBuild = GuardContext(buildMode: .probe, markerMode: .live, hostNow: testNow, historyPulled: true)
        XCTAssertEqual(kind(packet(0x43, [0x00, 0x0F, 0x00, 0x5F, 0x01]), lowBuild), .mode)
    }

    func testWhatEachModeAllows() {
        let reads: [[UInt8]] = [
            packet(0x43, [0x00, 0x0F, 0x00, 0x5F, 0x01]), packet(0x15, dayStamp(1)), packet(0x37),
            packet(0x39, le32(1)), packet(0x16, [0x01]), packet(0x3A, [0x03, 0x01]), packet(0x6A, [0x01, 0x00, 0x00]),
        ]
        let writes: [[UInt8]] = [
            packet(0x01, clockPayload(testNow)), packet(0x16, [0x02, 0x01, 0x0A]), packet(0x2C, [0x02, 0x01]),
            packet(0x36, [0x02, 0x00]), packet(0x38, [0x02, 0x01]), packet(0x3A, [0x03, 0x02, 0x01]),
        ]
        let liveStart = [packet(0x69, [0x01, 0x01]), packet(0x69, [0x03, 0x25])]

        // probe: 03 only.
        assertAllowed(packet(0x03), context(.probe))
        for p in reads + writes + liveStart { XCTAssertEqual(kind(p, context(.probe)), .mode) }
        // readOnly: reads (and the always-safe live stop), no 01, no settings writes, no live start.
        for p in [packet(0x03)] + reads { assertAllowed(p, context(.readOnly)) }
        for p in writes + liveStart { XCTAssertEqual(kind(p, context(.readOnly)), .mode) }
        // owner: adds 01 and the settings writes.
        for p in [packet(0x03)] + reads + writes { assertAllowed(p, context(.owner)) }
        for p in liveStart { XCTAssertEqual(kind(p, context(.owner)), .mode) }
        // live: adds the live start.
        for p in [packet(0x03)] + reads + writes + liveStart { assertAllowed(p, context(.live)) }
        // Settings deletes and forbidden ids stay refused in every mode.
        for mode in GuardMode.allCases {
            XCTAssertEqual(kind(packet(0x16, [0x03]), context(mode)), .settingsDelete)
            XCTAssertEqual(kind(packet(0xFF), context(mode)), .forbiddenCommand)
            XCTAssertEqual(kind(packet(0x08), context(mode)), .forbiddenCommand)
        }
    }

    // MARK: - Entry points and robustness

    func testDataAndThrowingEntryPoints() {
        let battery: [UInt8] = packet(0x03)
        XCTAssertEqual(PacketGuard.verdict(Data(battery), on: .uartWrite, context: context()), .allow)
        XCTAssertEqual(PacketGuard.verdict(Data(battery), characteristic: uartNotifyUUID, context: context()).refusal?.kind,
                       .characteristic)
        XCTAssertNoThrow(try PacketGuard.check(battery, on: .uartWrite, context: context()))
        XCTAssertThrowsError(try PacketGuard.check(packet(0xFF), on: .uartWrite, context: context())) { error in
            XCTAssertEqual((error as? GuardRefusal)?.kind, .forbiddenCommand)
        }
    }

    func testNeverTrapsOnAnyInput() {
        // A fixed pseudo-random sequence of packets of every length 0...40 on both characteristics,
        // plus every id with a correct checksum and random payload bytes.
        var state: UInt64 = 0x2545_F491_4F6C_DD1D
        func next() -> UInt8 {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return UInt8(truncatingIfNeeded: state)
        }
        var allowed = 0
        for length in 0...40 {
            for _ in 0..<200 {
                let p = (0..<length).map { _ in next() }
                for target in GuardCharacteristic.allCases {
                    for mode in GuardMode.allCases {
                        if PacketGuard.verdict(p, on: target, context: context(mode)).isAllowed { allowed += 1 }
                    }
                }
            }
        }
        for id in 0...255 {
            for _ in 0..<50 {
                let p = packet(UInt8(id), (0..<14).map { _ in next() })
                for mode in GuardMode.allCases {
                    let verdict = PacketGuard.verdict(p, on: .uartWrite, context: context(mode))
                    if verdict.isAllowed {
                        XCTAssertTrue(PacketGuard.allowedCommands.contains(UInt8(id)))
                        allowed += 1
                    }
                }
            }
        }
        XCTAssertLessThan(allowed, 50)
    }
}
