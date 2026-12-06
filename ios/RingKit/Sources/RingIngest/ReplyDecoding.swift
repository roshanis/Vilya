// RingIngest: what ingest needs from the decoders.
// Source of truth: docs/PARSER-INTERFACE.md (the functions ingest.py calls) and ingest.py.
//
// RingIngest depends on this protocol, not on RingDecode's concrete types, so the two modules can be
// written and tested apart. The app wires RingDecode's decoders in with a small conforming adapter.
import RingStore
import RingTime

/// The decoders ingest calls, one per function of docs/PARSER-INTERFACE.md that ingest.py uses.
/// Every method is pure and never traps: bad input gives fewer rows or none.
public protocol RingReplyDecoding {
    /// 0x43 replies -> one row per 15-minute slot (parse_steps). Dates come from the packets.
    func steps(_ packets: [[UInt8]]) -> [StepRow]
    /// 0x15 replies for `day` -> heart rate per slot (parse_hr_log).
    func heartRateLog(_ packets: [[UInt8]], day: RingDay) -> [SeriesPoint]
    /// 0x39 replies for `day` -> HRV per 30-minute slot (parse_hrv).
    func hrv(_ packets: [[UInt8]], day: RingDay) -> [SeriesPoint]
    /// 0x37 replies for `day` -> stress per 30-minute slot (parse_stress).
    func stress(_ packets: [[UInt8]], day: RingDay) -> [SeriesPoint]
    /// Notification payloads in arrival order -> complete V2 frames (reassemble_bigdata).
    func reassembleBigData(_ chunks: [[UInt8]]) -> [[UInt8]]
    /// One 0x2A frame -> hourly SpO2; `days_ago` counts back from `now` (parse_spo2).
    func spo2(frame: [UInt8], now: RingDay) -> [SeriesPoint]
    /// One 0x25 frame -> temperature at :00 and :30 (parse_temperature).
    func temperature(frame: [UInt8], now: RingDay) -> [SeriesPoint]
    /// One 0x27 frame -> sleep sessions (parse_sleep).
    func sleep(frame: [UInt8], now: RingDay) -> [SleepSession]
}
