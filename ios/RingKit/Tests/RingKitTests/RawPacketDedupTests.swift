import Foundation
import RingDecode
import RingIngest
import RingKit
import RingStore
import RingTime
import XCTest

final class RawPacketDedupTests: XCTestCase {
    private func makeHRPackets(dayOffset: Int, baseBPM: UInt8) -> [[UInt8]] {
        // Synthetic 16-byte HR reply packets for a single day (header + 4 data packets).
        let header: [UInt8] = [0x15, 0x00, 0x04, 0x05, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x1E]
        var out = [header]
        for idx in 0..<4 {
            var p = [UInt8](repeating: 0, count: 16)
            p[0] = 0x15
            p[1] = UInt8(idx + 1)
            for slot in 2..<15 {
                p[slot] = baseBPM &+ UInt8((dayOffset + idx + slot) % 7)
            }
            out.append(p)
        }
        return out
    }

    func testIdenticalBatchIsRecordedAsRepeatSightingWhileChangedBatchIsStoredVerbatim() throws {
        let db = try RingDatabase.inMemory()
        let t1 = WallMinute(year: 2026, month: 12, day: 10, hour: 7, minute: 30)!
        let t2 = WallMinute(year: 2026, month: 12, day: 11, hour: 7, minute: 30)!
        let t3 = WallMinute(year: 2026, month: 12, day: 12, hour: 7, minute: 30)!
        let packets = makeHRPackets(dayOffset: 1, baseBPM: 58)

        let r1 = try db.addRawIfChanged(syncedAt: t1, label: "hr:2026-12-09", packets: packets)
        XCTAssertEqual(r1, .stored(batch: 1))
        XCTAssertEqual(try db.rawPackets().count, packets.count)
        XCTAssertEqual(try db.rawPacketRepeatCount(), 0)

        // Exact repeat next morning: no duplicate packet rows, 1 repeat sighting recorded.
        let r2 = try db.addRawIfChanged(syncedAt: t2, label: "hr:2026-12-09", packets: packets)
        XCTAssertEqual(r2, .duplicate(existingBatch: 1))
        XCTAssertEqual(try db.rawPackets().count, packets.count)
        XCTAssertEqual(try db.rawPacketRepeatCount(), 1)

        // Even a single byte change stores a new verbatim batch.
        var modified = packets
        modified[2][5] ^= 0x01
        let r3 = try db.addRawIfChanged(syncedAt: t3, label: "hr:2026-12-09", packets: modified)
        XCTAssertEqual(r3, .stored(batch: 2))
        XCTAssertEqual(try db.rawPackets().count, packets.count * 2)
    }

    func testThirtyDayRollingSyncSimulationCutsRawPacketsOver70PercentWithIdenticalReparse() throws {
        let naive = RingHistory(database: try RingDatabase.inMemory())
        let dedup = RingHistory(database: try RingDatabase.inMemory())
        let startDay = RingDay(year: 2026, month: 11, day: 1)!

        // Simulate 30 daily 7-day rolling pulls (same past 6 days returned unchanged each morning).
        for dayIdx in 0..<30 {
            let syncDay = startDay.adding(days: dayIdx)!
            let syncedAt = WallMinute(year: syncDay.year, month: syncDay.month, day: syncDay.day, hour: 7, minute: 30)!
            for back in 0..<7 {
                let targetDay = syncDay.adding(days: -back)!
                let label = "hr:\(targetDay.iso)"
                let packets = makeHRPackets(dayOffset: max(0, dayIdx - back), baseBPM: 55)
                try naive.ingestor.record(label: label, packets: packets, at: syncedAt, deduplicateRaw: false)
                try dedup.ingestor.record(label: label, packets: packets, at: syncedAt, deduplicateRaw: true)
            }
        }

        let naiveRaw = try naive.database.rawPackets().count
        let dedupRaw = try dedup.database.rawPackets().count
        let repeats = try dedup.database.rawPacketRepeatCount()

        // 30 * 7 = 210 batch pulls -> only 36 distinct days exist (6 prior + 30 days) -> >80% reduction!
        XCTAssertLessThan(Double(dedupRaw) / Double(naiveRaw), 0.30,
                          "Expected >70% reduction: dedup=\(dedupRaw), naive=\(naiveRaw)")
        XCTAssertGreaterThan(repeats, 150)

        // Reparsing both databases produces identical derived sample counts.
        let rNaive = try naive.reparse()
        let rDedup = try dedup.reparse()
        XCTAssertTrue(rNaive.errors.isEmpty)
        XCTAssertTrue(rDedup.errors.isEmpty)
        let naiveSamples = try naive.database.connection.scalar("SELECT COUNT(*) FROM samples")?.int
        let dedupSamples = try dedup.database.connection.scalar("SELECT COUNT(*) FROM samples")?.int
        XCTAssertEqual(naiveSamples, dedupSamples)
    }
}
