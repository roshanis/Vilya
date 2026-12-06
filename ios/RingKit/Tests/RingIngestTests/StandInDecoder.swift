// RingIngestTests: a stand-in decoder with the same tiny rules as FAKE in tools/make_reparse_golden.py.
// It is not a ring decoder: it only lets ingest's own routing and replay be compared with ingest.py.
import RingTime
import RingStore
@testable import RingIngest

final class StandInDecoder: RingReplyDecoding {
    /// Every call, in order: (method, number of packets or frame length).
    private(set) var calls: [(String, Int)] = []

    private static let base = WallMinute(iso: "2026-11-01T00:00")!

    func steps(_ packets: [[UInt8]]) -> [StepRow] {
        calls.append(("steps", packets.count))
        return packets.filter { $0.count >= 6 }.compactMap { p in
            Self.base.adding(days: Int(p[1]))?.adding(minutes: 15 * Int(p[2])).map {
                StepRow(start: $0, steps: Int(p[3]), calories: Int(p[4]), distance: Int(p[5]))
            }
        }
    }

    private func series(_ packets: [[UInt8]], _ day: RingDay) -> [SeriesPoint] {
        packets.filter { $0.count >= 3 }.compactMap { p in
            day.midnight.adding(minutes: 5 * Int(p[1])).map { SeriesPoint(ts: $0, value: Double(p[2])) }
        }
    }

    func heartRateLog(_ packets: [[UInt8]], day: RingDay) -> [SeriesPoint] {
        calls.append(("hr", packets.count))
        return series(packets, day)
    }

    func hrv(_ packets: [[UInt8]], day: RingDay) -> [SeriesPoint] {
        calls.append(("hrv", packets.count))
        return series(packets, day)
    }

    func stress(_ packets: [[UInt8]], day: RingDay) -> [SeriesPoint] {
        calls.append(("stress", packets.count))
        return series(packets, day)
    }

    func reassembleBigData(_ chunks: [[UInt8]]) -> [[UInt8]] {
        calls.append(("reassemble", chunks.count))
        return chunks.filter { $0.count >= 2 }
    }

    private func back(_ now: RingDay, days: UInt8, minutes: Int) -> WallMinute? {
        now.midnight.adding(days: -Int(days))?.adding(minutes: minutes)
    }

    func spo2(frame f: [UInt8], now: RingDay) -> [SeriesPoint] {
        calls.append(("spo2", f.count))
        guard f.count >= 5, let ts = back(now, days: f[2], minutes: 60 * Int(f[3])) else { return [] }
        return [SeriesPoint(ts: ts, value: Double(f[4]))]
    }

    func temperature(frame f: [UInt8], now: RingDay) -> [SeriesPoint] {
        calls.append(("temp", f.count))
        guard f.count >= 5, let ts = back(now, days: f[2], minutes: 30 * Int(f[3])) else { return [] }
        return [SeriesPoint(ts: ts, value: Double(f[4]) + 0.5)]
    }

    func sleep(frame f: [UInt8], now: RingDay) -> [SleepSession] {
        calls.append(("sleep", f.count))
        guard f.count >= 6, let start = back(now, days: f[2], minutes: 10 * Int(f[3])),
              let end = start.adding(minutes: Int(f[4]) + Int(f[5])) else { return [] }
        return [SleepSession(start: start, end: end, stages: [
            SleepStage(start: nil, stage: "light", minutes: Int(f[4])),
            SleepStage(start: nil, stage: "deep", minutes: Int(f[5])),
        ])]
    }
}

/// The stand-in decoder, except that once `connection` is set, every heart-rate decode first rolls the
/// connection's transaction back (as SQLite does by itself after SQLITE_FULL, SQLITE_IOERR,
/// SQLITE_NOMEM or an interrupt) and then hands back changed values, so a write made after the
/// rollback would show in the table.
final class RollbackDecoder: RingReplyDecoding {
    let inner = StandInDecoder()
    var connection: SQLiteConnection?

    func steps(_ packets: [[UInt8]]) -> [StepRow] { inner.steps(packets) }

    func heartRateLog(_ packets: [[UInt8]], day: RingDay) -> [SeriesPoint] {
        let rows = inner.heartRateLog(packets, day: day)
        guard let connection else { return rows }
        try? connection.execute("ROLLBACK")
        return rows.map { SeriesPoint(ts: $0.ts, value: $0.value + 1000) }
    }

    func hrv(_ packets: [[UInt8]], day: RingDay) -> [SeriesPoint] { inner.hrv(packets, day: day) }
    func stress(_ packets: [[UInt8]], day: RingDay) -> [SeriesPoint] { inner.stress(packets, day: day) }
    func reassembleBigData(_ chunks: [[UInt8]]) -> [[UInt8]] { inner.reassembleBigData(chunks) }
    func spo2(frame: [UInt8], now: RingDay) -> [SeriesPoint] { inner.spo2(frame: frame, now: now) }
    func temperature(frame: [UInt8], now: RingDay) -> [SeriesPoint] { inner.temperature(frame: frame, now: now) }
    func sleep(frame: [UInt8], now: RingDay) -> [SleepSession] { inner.sleep(frame: frame, now: now) }
}
