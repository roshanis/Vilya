// RingIngestTests: the data promise D1 (docs/PROMISES.md): the ring's raw replies are saved before they
// are decoded, and a sync never deletes a reading. Made-up bytes only.
import Foundation
import XCTest
import RingTime
@testable import RingIngest
@testable import RingStore

final class PromiseIngestTests: XCTestCase {
    private let at = WallMinute(iso: "2026-11-10T08:00")!

    func test_D1_everyRawReplyIsKeptVerbatimEvenWhenItCannotBeDecoded() throws {
        let store = try RingDatabase.inMemory()
        let ingestor = RingIngestor(store: store, decoder: StandInDecoder())
        var state: UInt64 = 11
        func byte() -> UInt8 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(truncatingIfNeeded: state >> 33)
        }
        var kept: [String] = []
        let labels = ["hr:2026-11-10", "hrv:2026-11-09", "steps:0", "stress:2026-11-10", "big:all", "hr:not-a-day",
                      "battery"]
        for n in 0..<200 {
            let label = labels[n % labels.count]
            let packets = (0..<Int(byte() % 4 + 1)).map { _ in (0..<Int(byte() % 16 + 1)).map { _ in byte() } }
            _ = try? ingestor.record(label: label, packets: packets, at: at)   // decoding may fail: that is the point
            kept += packets.map { $0.map { String(format: "%02x", $0) }.joined(separator: " ") }
        }
        XCTAssertEqual(try store.rawPackets().map(\.hex), kept)
    }

    func test_D1_insideASyncNoReadingOrRawReplyCanBeDeleted() throws {
        let store = try RingDatabase.inMemory()
        let ingestor = RingIngestor(store: store, decoder: StandInDecoder())
        try ingestor.record(label: "hr:2026-11-10", packets: [[0x15, 0x0C, 0x3C], [0x15, 0x0D, 0x3E]], at: at)
        let samples = try store.connection.scalar("SELECT COUNT(*) FROM samples")?.int
        for sql: SQL in ["DELETE FROM samples", "DELETE FROM raw_packets", "DELETE FROM samples WHERE kind = 'hr'"] {
            XCTAssertThrowsError(try store.withNoDeletes { try store.connection.execute(sql) }, "\(sql)")
        }
        XCTAssertEqual(try store.connection.scalar("SELECT COUNT(*) FROM samples")?.int, samples)
        XCTAssertEqual(try store.rawPackets().count, 2)
    }
}
