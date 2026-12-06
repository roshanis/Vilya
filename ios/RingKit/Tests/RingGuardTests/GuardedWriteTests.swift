// RingGuardTests: RingProtocol's encoder and the guard agree. Every request the app may send encodes
// to bytes the guard lets through in the mode it belongs to, and to nothing in lower modes.
import Foundation
import XCTest
import RingProtocol
import RingTime
@testable import RingGuard

final class GuardedWriteTests: XCTestCase {
    var today: RingDay { testNow.minute.ringDay }

    /// Every request the plan lists, with the lowest mode that may send it.
    var requests: [(RingCommand, GuardMode)] {
        var out: [(RingCommand, GuardMode)] = [(.battery, .probe), (.stress, .readOnly)]
        for d in RingCommand.daysAgoRange {
            out.append((.activity(daysAgo: d), .readOnly))
            out.append((.hrv(daysAgo: d), .readOnly))
            out.append((.hrLog(day: today.adding(days: -d)!), .readOnly))
        }
        for kind in SettingKind.allCases { out.append((.settingsRead(kind), .readOnly)) }
        for type in [BigDataType.temperature, .sleep, .spo2] { out.append((.v2(type), .readOnly)) }
        for kind in LiveKind.allCases {
            out.append((.liveStop(kind), .readOnly))
            out.append((.liveStart(kind), .live))
        }
        for minutes in RingSetting.heartRateIntervals {
            out.append((.settingsWrite(.heartRate(enabled: true, intervalMinutes: minutes)), .owner))
        }
        for on in [true, false] {
            out.append((.settingsWrite(.heartRate(enabled: on, intervalMinutes: 30)), .owner))
            out.append((.settingsWrite(.spo2(enabled: on)), .owner))
            out.append((.settingsWrite(.stress(enabled: on)), .owner))
            out.append((.settingsWrite(.hrv(enabled: on)), .owner))
            out.append((.settingsWrite(.temperature(enabled: on)), .owner))
        }
        for language in ClockLanguage.allCases { out.append((.setTime(testNow, language: language), .owner)) }
        return out
    }

    func testEveryRequestPassesInItsModeAndNotBelow() throws {
        XCTAssertGreaterThan(requests.count, 50)
        for (command, lowest) in requests {
            for mode in GuardMode.allCases {
                let verdict = PacketGuard.verdict(command, context: context(mode))
                if mode >= lowest {
                    XCTAssertEqual(verdict, .allow, "\(command) in \(mode): \(verdict.refusal?.reason ?? "")")
                } else {
                    XCTAssertEqual(verdict.refusal?.kind, .mode, "\(command) in \(mode)")
                }
            }
            let write = try PacketGuard.prepare(command, context: context(.live))
            let encoded = try command.encoded()
            XCTAssertEqual(write.bytes, encoded.bytes)
            XCTAssertEqual(write.characteristic, encoded.characteristic)
            XCTAssertEqual(write.command, command)
            XCTAssertEqual(write.target.uuidString, encoded.characteristic.uuid)
            XCTAssertEqual(write.writeKind, encoded.characteristic == .v2Write ? .withResponse : .withoutResponse)
        }
    }

    func testContextRulesStillApply() {
        // The clock set waits for the history pull and must be within 2 minutes of the host clock.
        XCTAssertEqual(PacketGuard.verdict(.setTime(testNow, language: .english), context: context(.owner, historyPulled: false)).refusal?.kind,
                       .needsHistoryFirst)
        let farOff = WallSecond(secondsSince1970: testNow.secondsSince1970 + 600)!
        XCTAssertEqual(PacketGuard.verdict(.setTime(farOff, language: .english), context: context(.owner)).refusal?.kind,
                       .clockOutOfRange)
        // A heart-rate log day the encoder can build but outside the last 8 days is refused.
        XCTAssertEqual(PacketGuard.verdict(.hrLog(day: today.adding(days: -9)!), context: context(.readOnly)).refusal?.kind,
                       .dayOutOfRange)
        XCTAssertEqual(PacketGuard.verdict(.hrLog(day: today.adding(days: 1)!), context: context(.readOnly)).refusal?.kind,
                       .dayOutOfRange)
        // min(build, marker): lowering the marker lowers the guard.
        let lowered = GuardContext(buildMode: .live, markerMode: .readOnly, hostNow: testNow, historyPulled: true)
        XCTAssertEqual(PacketGuard.verdict(.liveStart(.heartRate), context: lowered).refusal?.kind, .mode)
        XCTAssertEqual(PacketGuard.verdict(.battery, context: lowered), .allow)
    }

    func testArgumentsTheEncoderRefusesNeverReachTheRing() {
        for command in [RingCommand.activity(daysAgo: 7), .hrv(daysAgo: -1),
                        .settingsWrite(.heartRate(enabled: true, intervalMinutes: 7))] {
            XCTAssertThrowsError(try PacketGuard.prepare(command, context: context(.live)), "\(command)")
            XCTAssertEqual(PacketGuard.verdict(command, context: context(.live)).refusal?.kind, .payloadShape, "\(command)")
        }
    }

    func testNoRequestEncodesACommandThatIsNeverSent() throws {
        for (command, _) in requests {
            let write = try PacketGuard.prepare(command, context: context(.live))
            if write.target == .uartWrite {
                XCTAssertNil(PacketGuard.forbiddenCommands[write.bytes[0]], "\(command)")
                XCTAssertTrue(PacketGuard.allowedCommands.contains(write.bytes[0]), "\(command)")
            } else {
                XCTAssertTrue(PacketGuard.v2Frames.contains(write.bytes), "\(command)")
            }
        }
    }
}
