// RingIngest: the real decoders behind `RingReplyDecoding`.
// Source of truth: ingest.py (which parsers.py function each label calls) and docs/PARSER-INTERFACE.md.
//
// RingDecode returns its own value types (StepsSlot, TimedValue, ...); ingest stores RingStore's rows.
// This adapter is the only place the two meet, so either side can change its types without the other.
import Foundation
import RingDecode
import RingStore
import RingTime

/// `RingReplyDecoding` backed by RingDecode's `RingDecoder` (the port of parsers.py). This is the
/// decoder the app and `RingIngestor(store:)` use; tests may pass a stand-in instead.
public struct RingDecodeAdapter: RingReplyDecoding, Sendable {
    public init() {}

    private static func data(_ packets: [[UInt8]]) -> [Data] { packets.map { Data($0) } }

    private static func points(_ values: [TimedValue]) -> [SeriesPoint] {
        values.map { SeriesPoint(ts: $0.time, value: Double($0.value)) }
    }

    public func steps(_ packets: [[UInt8]]) -> [StepRow] {
        RingDecoder.steps(Self.data(packets)).map {
            StepRow(start: $0.start, steps: $0.steps, calories: $0.calories, distance: $0.distanceMeters)
        }
    }

    public func heartRateLog(_ packets: [[UInt8]], day: RingDay) -> [SeriesPoint] {
        Self.points(RingDecoder.hrLog(Self.data(packets), day: day))
    }

    public func hrv(_ packets: [[UInt8]], day: RingDay) -> [SeriesPoint] {
        Self.points(RingDecoder.hrv(Self.data(packets), day: day))
    }

    public func stress(_ packets: [[UInt8]], day: RingDay) -> [SeriesPoint] {
        Self.points(RingDecoder.stress(Self.data(packets), day: day))
    }

    public func reassembleBigData(_ chunks: [[UInt8]]) -> [[UInt8]] {
        RingDecoder.reassembleBigData(Self.data(chunks)).map { [UInt8]($0) }
    }

    public func spo2(frame: [UInt8], now: RingDay) -> [SeriesPoint] {
        Self.points(RingDecoder.spo2(Data(frame), now: now))
    }

    public func temperature(frame: [UInt8], now: RingDay) -> [SeriesPoint] {
        RingDecoder.temperature(Data(frame), now: now).map { SeriesPoint(ts: $0.time, value: $0.celsius) }
    }

    public func sleep(frame: [UInt8], now: RingDay) -> [RingStore.SleepSession] {
        RingDecoder.sleep(Data(frame), now: now).map { session in
            RingStore.SleepSession(start: session.start, end: session.end, stages: session.stages.map {
                RingStore.SleepStage(start: $0.start, stage: $0.stage, minutes: $0.minutes)
            })
        }
    }
}

extension RingIngestor {
    /// An ingestor with the real decoders (RingDecode).
    public init(store: RingDatabase) {
        self.init(store: store, decoder: RingDecodeAdapter())
    }
}
