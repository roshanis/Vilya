// RingDecodeTests: direct pure-Swift unit tests for every Colmi R09 packet decoder.
// Synthetic byte vectors only.
import Foundation
import RingTime
import XCTest
@testable import RingDecode

final class RingDecoderUnitTests: XCTestCase {
    private let day = RingDay(iso: "2026-06-15")!

    func testStepsDecodesBCDDateAndSlotMetrics() {
        // 0x43, BCD 26-06-15, slot 36 (09:00), index 0, total 1, calories 4200 (0x1068), steps 120 (0x0078), dist 85 (0x0055)
        var pkt = [UInt8](repeating: 0, count: 16)
        pkt[0] = 0x43
        pkt[1] = 0x26; pkt[2] = 0x06; pkt[3] = 0x15
        pkt[4] = 36
        pkt[6] = 1
        pkt[7] = 0x68; pkt[8] = 0x10   // calories
        pkt[9] = 0x78; pkt[10] = 0x00  // steps
        pkt[11] = 0x55; pkt[12] = 0x00 // distance
        let slots = RingDecoder.steps([Data(pkt)])
        XCTAssertEqual(slots.count, 1)
        XCTAssertEqual(slots[0].start, WallMinute(iso: "2026-06-15T09:00"))
        XCTAssertEqual(slots[0].calories, 4200)
        XCTAssertEqual(slots[0].steps, 120)
        XCTAssertEqual(slots[0].distanceMeters, 85)
    }

    func testHRLogDecodesIntervalHeaderAndReadings() {
        var hdr = [UInt8](repeating: 0, count: 16)
        hdr[0] = 0x15; hdr[1] = 0x00; hdr[2] = 2; hdr[3] = 5
        var p1 = [UInt8](repeating: 0, count: 16)
        p1[0] = 0x15; p1[1] = 0x01; p1[6] = 58; p1[7] = 0; p1[8] = 62
        let rows = RingDecoder.hrLog([Data(hdr), Data(p1)], day: day)
        XCTAssertEqual(rows.map(\.value), [58, 62])
        XCTAssertEqual(rows[0].time, WallMinute(iso: "2026-06-15T00:00"))
        XCTAssertEqual(rows[1].time, WallMinute(iso: "2026-06-15T00:10"))
    }

    func testStressAndHRVSkipZeroSlots() {
        var sHdr = [UInt8](repeating: 0, count: 16)
        sHdr[0] = 0x37; sHdr[1] = 0x00; sHdr[2] = 1; sHdr[3] = 30
        var sPkt = [UInt8](repeating: 0, count: 16)
        sPkt[0] = 0x37; sPkt[1] = 0x01; sPkt[3] = 24; sPkt[4] = 0; sPkt[5] = 32
        let stress = RingDecoder.stress([Data(sHdr), Data(sPkt)], day: day)
        XCTAssertEqual(stress.map(\.value), [24, 32])

        var hHdr = [UInt8](repeating: 0, count: 16)
        hHdr[0] = 0x39; hHdr[1] = 0x00; hHdr[2] = 1; hHdr[3] = 30
        var hPkt = [UInt8](repeating: 0, count: 16)
        hPkt[0] = 0x39; hPkt[1] = 0x01; hPkt[3] = 48; hPkt[4] = 0; hPkt[5] = 54
        let hrv = RingDecoder.hrv([Data(hHdr), Data(hPkt)], day: day)
        XCTAssertEqual(hrv.map(\.value), [48, 54])
    }

    func testBigDataReassemblyAndV2Decoders() {
        // SpO2 frame: 1 day (daysAgo=0), hour 0 min=97 max=99
        var spo2Payload = Data([0x00])
        for h in 0..<24 { spo2Payload.append(contentsOf: h == 0 ? [97, 99] : [0, 0]) }
        let spo2Frame = Data([0xBC, 0x2A, UInt8(spo2Payload.count), 0x00, 0x00, 0x00]) + spo2Payload
        let reassembled = RingDecoder.reassembleBigData([Data(spo2Frame.prefix(18)), Data(spo2Frame.dropFirst(18))])
        XCTAssertEqual(reassembled, [spo2Frame])
        let spo2 = RingDecoder.spo2(spo2Frame, now: day)
        XCTAssertEqual(spo2.count, 1)
        XCTAssertEqual(spo2[0].value, 98)

        // Sleep frame: 1 day, daysAgo=0, start=23:00 (1380 -> 0x64,0x05), end=06:30 (390 -> 0x86,0x01), 3 stages
        let sleepDay = Data([0x00, 0x0A, 0x64, 0x05, 0x86, 0x01, 0x02, 180, 0x03, 90, 0x04, 100])
        let sleepPayload = Data([0x01]) + sleepDay
        let sleepFrame = Data([0xBC, 0x27, UInt8(sleepPayload.count), 0x00, 0x00, 0x00]) + sleepPayload
        let sessions = RingDecoder.sleep(sleepFrame, now: day)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions[0].end.ringDay, day)
        XCTAssertEqual(sessions[0].stages.map(\.stage), ["light", "deep", "rem"])
    }

    func testPrefDecoderValidAndInvalid() throws {
        var pkt = [UInt8](repeating: 0, count: 16)
        pkt[0] = 0x16; pkt[1] = 0x01; pkt[2] = 0x01; pkt[3] = 15
        let pref = try RingDecoder.pref(Data(pkt))
        XCTAssertEqual(pref.enabled, true)
        XCTAssertEqual(pref.intervalMinutes, 15)

        XCTAssertThrowsError(try RingDecoder.pref(Data([0x16, 0x01])))
    }
}
