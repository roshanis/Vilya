// RingProtocolTests: helpers for hand-made packets.
// Source of truth: docs/PROTOCOL.md §2. The checksum here is computed separately from RingChecksum.
import Foundation
import XCTest
@testable import RingProtocol
import RingTime

/// Bytes from "AA BB CC" text. Traps in a test on bad text (test inputs are literals).
func bytes(_ text: String) -> [UInt8] {
    let parts = text.split(separator: " ")
    return parts.map { UInt8($0, radix: 16)! }
}

/// A 16-byte packet from up to 15 leading bytes: zero padding, then the sum of bytes 0–14 & 0xFF.
func packetBytes(_ text: String) -> [UInt8] {
    var b = bytes(text)
    precondition(b.count <= 15, "at most 15 bytes before the checksum")
    b += [UInt8](repeating: 0, count: 15 - b.count)
    let sum = b.reduce(0) { $0 + Int($1) }
    return b + [UInt8(sum % 256)]
}

/// A received packet built by hand (valid checksum).
func packet(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> RingPacket {
    do {
        return try RingPacket(validating: packetBytes(text))
    } catch {
        XCTFail("hand-made packet rejected: \(error)", file: file, line: line)
        return try! RingPacket(validating: packetBytes("00"))
    }
}

/// Hex text of an encoded command, or nil when it was refused.
func encodedHex(_ command: RingCommand) -> String? {
    (try? command.encoded())?.hex
}

/// Every kind of command, with arguments that PROTOCOL.md allows.
func sampleCommands() -> [RingCommand] {
    var commands: [RingCommand] = [.battery, .stress]
    commands += RingCommand.daysAgoRange.map { RingCommand.activity(daysAgo: $0) }
    commands += RingCommand.daysAgoRange.map { RingCommand.hrv(daysAgo: $0) }
    commands.append(.hrLog(day: RingDayFixture.day("2026-11-15")))
    commands += SettingKind.allCases.map { RingCommand.settingsRead($0) }
    commands += RingSetting.heartRateIntervals.map { RingCommand.settingsWrite(.heartRate(enabled: true, intervalMinutes: $0)) }
    commands.append(.settingsWrite(.heartRate(enabled: false, intervalMinutes: 30)))
    for enabled in [true, false] {
        commands += [.settingsWrite(.spo2(enabled: enabled)), .settingsWrite(.stress(enabled: enabled)),
                     .settingsWrite(.hrv(enabled: enabled)), .settingsWrite(.temperature(enabled: enabled))]
    }
    for language in ClockLanguage.allCases {
        commands.append(.setTime(RingDayFixture.second("2026-11-15T22:00:05"), language: language))
    }
    commands += BigDataType.allCases.map { RingCommand.v2($0) }
    commands += LiveKind.allCases.map { RingCommand.liveStart($0) }
    commands += LiveKind.allCases.map { RingCommand.liveStop($0) }
    return commands
}
