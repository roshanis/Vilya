// RingKitTests: pure-Swift end-to-end pipeline test (BLE packets -> RingHistory.record ->
// RingDatabase -> reparse() idempotency -> Scores.daily -> Dashboard -> Battery -> NoteWording).
// Synthetic data only.
import Foundation
import RingIngest
import RingKit
import RingProtocol
import RingScores
import RingStore
import RingTime
import XCTest

final class EndToEndPipelineTests: XCTestCase {
    private func bcd(_ n: Int) -> UInt8 { UInt8(((n / 10) << 4) | (n % 10)) }

    private func makeStepsPacket(day: RingDay, slot: Int, steps: Int, meters: Int, smallCal: Int) -> [UInt8] {
        var pkt = [UInt8](repeating: 0, count: 16)
        pkt[0] = 0x43
        pkt[1] = bcd(day.year % 100); pkt[2] = bcd(day.month); pkt[3] = bcd(day.day)
        pkt[4] = UInt8(slot)
        pkt[6] = 1
        pkt[7] = UInt8(smallCal & 0xFF); pkt[8] = UInt8((smallCal >> 8) & 0xFF)
        pkt[9] = UInt8(steps & 0xFF); pkt[10] = UInt8((steps >> 8) & 0xFF)
        pkt[11] = UInt8(meters & 0xFF); pkt[12] = UInt8((meters >> 8) & 0xFF)
        return pkt
    }

    private func makeHRPackets(bpm: UInt8) -> [[UInt8]] {
        var hdr = [UInt8](repeating: 0, count: 16)
        hdr[0] = 0x15; hdr[1] = 0x00; hdr[2] = 6; hdr[3] = 5
        var out = [hdr]
        for idx in 1...6 {
            var pkt = [UInt8](repeating: 0, count: 16)
            pkt[0] = 0x15; pkt[1] = UInt8(idx)
            for j in 2..<15 { pkt[j] = bpm }
            out.append(pkt)
        }
        return out
    }

    private func makeSleepFrame() -> [UInt8] {
        // 1 day (daysAgo=0), start 23:00 (1380 = 0x0564), end 06:40 (400 = 0x0190), light 260, deep 95, rem 95, awake 10
        let dayBytes: [UInt8] = [0x00, 0x0E, 0x64, 0x05, 0x90, 0x01, 0x02, 200, 0x02, 60, 0x03, 95, 0x04, 95, 0x05, 10]
        let payload: [UInt8] = [0x01] + dayBytes
        let crc = RingChecksum.crc16Modbus(payload)
        return [0xBC, 0x27, UInt8(payload.count & 0xFF), UInt8(payload.count >> 8), UInt8(crc & 0xFF), UInt8(crc >> 8)] + payload
    }

    func testPacketsThroughReparseToScoresDashboardAndNote() throws {
        let history = try RingHistory.inMemory()
        let startDay = RingDay(iso: "2026-06-01")!
        for i in 0..<10 {
            let day = try XCTUnwrap(startDay.adding(days: i))
            let at = WallMinute(day: day, hour: 7, minute: 30)!
            let steps = (36..<46).map { makeStepsPacket(day: day, slot: $0, steps: 800, meters: 560, smallCal: 25_000) }
            _ = try history.record(.steps(daysAgo: 0), packets: steps, at: at)
            _ = try history.record(.heartRate(day), packets: makeHRPackets(bpm: UInt8(54 + (i % 3))), at: at)
            _ = try history.record(.big("sleep"), packets: [makeSleepFrame()], at: at)
            try history.recordBattery(percent: 95 - i * 4, charging: false, at: at, source: "sync")
        }

        let lastDay = try XCTUnwrap(startDay.adding(days: 9))
        let beforeReport = try history.report(for: lastDay)
        XCTAssertNotNil(beforeReport.scores.sleep.score)
        XCTAssertNotNil(beforeReport.scores.activity.score)
        XCTAssertNotNil(beforeReport.scores.readiness.score)
        XCTAssertFalse(beforeReport.scores.readiness.calibrating)

        // Reparse rebuilds identical derived rows and scores from raw_packets
        let reparse = try history.reparse()
        XCTAssertEqual(reparse.errors, [])
        let afterReport = try history.report(for: lastDay)
        XCTAssertEqual(afterReport.scores, beforeReport.scores)

        // Dashboard, note wording, and battery overview all succeed end to end
        let dash = try history.dashboardDay(for: lastDay)
        XCTAssertEqual(dash.scores, beforeReport.scores)
        XCTAssertNotNil(beforeReport.insights.sleep)
        XCTAssertNotNil(beforeReport.insights.activity)
        XCTAssertFalse(beforeReport.noteText.isEmpty)

        let battery = try history.batteryProjection(now: WallMinute(day: lastDay, hour: 8, minute: 0)!)
        XCTAssertNotNil(battery.ratePercentPerHour)
    }
}
