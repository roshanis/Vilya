// RingProtocolTests: the closed command set and its bytes.
// Source of truth: docs/PROTOCOL.md §4–§8. Expected bytes are the request examples written in
// PROTOCOL.md, padded to 16 bytes with a checksum computed in the test.
import Foundation
import XCTest
@testable import RingProtocol
import RingTime

final class CommandTests: XCTestCase {
    private func assertUART(_ command: RingCommand, _ documented: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        do {
            let encoded = try command.encoded()
            XCTAssertEqual(encoded.characteristic, .uartWrite, file: file, line: line)
            XCTAssertEqual(encoded.bytes, packetBytes(documented), file: file, line: line)
            XCTAssertEqual(encoded.command, command, file: file, line: line)
        } catch {
            XCTFail("\(command) refused: \(error)", file: file, line: line)
        }
    }

    func testStatusRequests() {
        assertUART(.battery, "03")                                     // §5: no payload
        assertUART(.stress, "37")                                      // §6.3: no payload
        XCTAssertEqual(encodedHex(.battery), "03 00 00 00 00 00 00 00 00 00 00 00 00 00 00 03")
    }

    func testActivityRequest() {
        // §6.1: days_ago, 0F, 00, 5F, 01
        assertUART(.activity(daysAgo: 0), "43 00 0F 00 5F 01")
        assertUART(.activity(daysAgo: 3), "43 03 0F 00 5F 01")
        assertUART(.activity(daysAgo: 6), "43 06 0F 00 5F 01")
        XCTAssertEqual(encodedHex(.activity(daysAgo: 3)), "43 03 0F 00 5F 01 00 00 00 00 00 00 00 00 00 B5")
    }

    func testHeartRateLogRequestIsTheDaysMidnightAsTimegm() {
        // §6.2: u32 LE seconds since 1970-01-01 00:00 of the day's 00:00, wall clock read as UTC.
        // 2026-11-15 is day 20772 since 1970: 20772 × 86400 = 1794700800 = 0x6AF8F600.
        assertUART(.hrLog(day: RingDayFixture.day("2026-11-15")), "15 00 F6 F8 6A")
        assertUART(.hrLog(day: RingDayFixture.day("1970-01-01")), "15 00 00 00 00")
        // The last day whose midnight fits in a u32.
        assertUART(.hrLog(day: RingDayFixture.day("2106-02-07")), "15 00 A5 FF FF")
    }

    func testHRVRequestIsDaysAgoAsU32() {
        assertUART(.hrv(daysAgo: 0), "39 00 00 00 00")
        assertUART(.hrv(daysAgo: 2), "39 02 00 00 00")
        assertUART(.hrv(daysAgo: 6), "39 06 00 00 00")
    }

    func testSetTimeIsSixBCDBytesThenLanguage() {
        // §4: year − 2000, month, day, hour, minute, second in BCD, then 1 = English / 0 = Chinese.
        let t = RingDayFixture.second("2026-11-15T22:00:05")
        assertUART(.setTime(t, language: .english), "01 26 11 15 22 00 05 01")
        assertUART(.setTime(t, language: .chinese), "01 26 11 15 22 00 05 00")
        assertUART(.setTime(RingDayFixture.second("2099-12-31T23:59:59"), language: .english),
                   "01 99 12 31 23 59 59 01")
        XCTAssertEqual(encodedHex(.setTime(t, language: .english)),
                       "01 26 11 15 22 00 05 01 00 00 00 00 00 00 00 75")
    }

    func testLiveRequests() {
        // §8
        assertUART(.liveStart(.heartRate), "69 01 01")
        assertUART(.liveStop(.heartRate), "6A 01 00 00")
        assertUART(.liveStart(.spo2), "69 03 25")
        assertUART(.liveStop(.spo2), "6A 03 00 00")
    }

    func testV2RequestsMatchTheDocumentedBytes() throws {
        // §7: the exact request bytes.
        let documented: [(BigDataType, String)] = [
            (.spo2, "BC 2A 01 00 FF 00 FF"),
            (.sleep, "BC 27 01 00 FF 00 FF"),
            (.temperature, "BC 25 01 00 3E 81 02"),
        ]
        for (type, hex) in documented {
            let encoded = try RingCommand.v2(type).encoded()
            XCTAssertEqual(encoded.characteristic, .v2Write)
            XCTAssertEqual(encoded.bytes, bytes(hex), "\(type)")
            XCTAssertEqual(encoded.hex, hex)
            XCTAssertEqual(encoded.data, Data(bytes(hex)))
            XCTAssertNil(RingCommand.v2(type).uartID)
        }
    }

    func testArgumentsOutsidePROTOCOLAreRefused() {
        let refused: [RingCommand] = [
            .activity(daysAgo: -1), .activity(daysAgo: 7), .activity(daysAgo: 255), .activity(daysAgo: Int.max),
            .hrv(daysAgo: -1), .hrv(daysAgo: 7), .hrv(daysAgo: 300),
            .hrLog(day: RingDayFixture.day("1969-12-31")), .hrLog(day: RingDayFixture.day("2106-02-08")),
            .hrLog(day: RingDayFixture.day("0001-01-01")),
            .setTime(RingDayFixture.second("1999-12-31T23:59:59"), language: .english),
            .setTime(RingDayFixture.second("2100-01-01T00:00:00"), language: .english),
            .settingsWrite(.heartRate(enabled: true, intervalMinutes: 0)),
            .settingsWrite(.heartRate(enabled: true, intervalMinutes: 3)),
            .settingsWrite(.heartRate(enabled: false, intervalMinutes: 7)),
            .settingsWrite(.heartRate(enabled: true, intervalMinutes: 65)),
            .settingsWrite(.heartRate(enabled: true, intervalMinutes: -5)),
            .settingsWrite(.heartRate(enabled: true, intervalMinutes: 300)),
        ]
        for command in refused {
            XCTAssertThrowsError(try command.encoded(), "\(command)") { error in
                guard let protocolError = error as? RingProtocolError,
                      case .argumentOutOfRange = protocolError else {
                    XCTFail("\(command): unexpected error \(error)")
                    return
                }
            }
        }
    }

    func testNoCommandEncodesAnIdThatIsNeverSent() throws {
        let neverSent: Set<UInt8> = [0x08, 0xFF, 0xC9, 0xCA, 0x7F, 0x80, 0x0F, 0x04, 0xA1, 0x1E]
        XCTAssertEqual(RingCommandID.neverSent, neverSent)
        let commands = sampleCommands()
        XCTAssertGreaterThan(commands.count, 40)
        for command in commands {
            let encoded = try command.encoded()
            switch encoded.characteristic {
            case .uartWrite:
                XCTAssertEqual(encoded.bytes.count, 16)
                XCTAssertFalse(neverSent.contains(encoded.bytes[0]), "\(command)")
                XCTAssertEqual(encoded.bytes[0], command.uartID)
                // Every request is a valid packet with its checksum.
                XCTAssertNoThrow(try RingPacket(validating: encoded.bytes))
                XCTAssertFalse(try RingPacket(validating: encoded.bytes).isErrorReply)
            case .v2Write:
                let frame = try BigDataFrame(validating: encoded.bytes)
                XCTAssertNotNil(frame.type)
                XCTAssertEqual(frame.payload.count, 1)
            default:
                XCTFail("\(command) written to \(encoded.characteristic)")
            }
            XCTAssertEqual(encoded.characteristic, command.characteristic)
            XCTAssertEqual(encoded.characteristic.writeKind != nil, true)
        }
    }

    func testSettingsRequestsAreOnlyReadsAndWrites() throws {
        // §5: op 01 = read, 02 = write (after 03 for temperature). No other op is ever built.
        for command in sampleCommands() {
            let b = try command.encoded().bytes
            var expectedStart: [UInt8] = []
            var usedLength = 0
            switch command {
            case .settingsRead(let kind):
                expectedStart = kind == .temperature ? [0x03, 0x01] : [0x01]
                usedLength = 1 + expectedStart.count
            case .settingsWrite(let setting):
                expectedStart = setting.kind == .temperature ? [0x03, 0x02] : [0x02]
                usedLength = setting.kind == .spo2 || setting.kind == .stress || setting.kind == .hrv ? 3 : 4
            default:
                continue
            }
            let start: [UInt8] = Array(b[1...expectedStart.count])
            XCTAssertEqual(start, expectedStart, "\(command)")
            // Unused bytes stay 00.
            let unused: [UInt8] = Array(b[usedLength..<15])
            XCTAssertEqual(unused, [UInt8](repeating: 0, count: 15 - usedLength), "\(command)")
        }
    }

    func testEncodedDescriptionNamesTheCharacteristic() throws {
        XCTAssertEqual(try RingCommand.battery.encoded().description,
                       "uartWrite 03 00 00 00 00 00 00 00 00 00 00 00 00 00 00 03")
        XCTAssertEqual(try RingCommand.v2(.sleep).encoded().description, "v2Write BC 27 01 00 FF 00 FF")
    }
}
