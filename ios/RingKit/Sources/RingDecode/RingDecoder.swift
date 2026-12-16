// RingDecode: the decoders. Source of truth: parsers.py, with docs/PARSER-INTERFACE.md and
// docs/DECODER-NOTES.md; the golden files in Tests/RingDecodeTests/Golden are parsers.py's own outputs.
//
// Two kinds of input exist:
// - UART replies: 16-byte packets whose byte 0 is the command id.
// - Big-data (V2) frames: 0xBC, type, u16 LE length N, u16 LE CRC, payload.
// Neither the UART checksum nor the frame CRC is checked (DECODER-NOTES rows 1 and 15).
import Foundation
import RingTime

public enum RingDecoder {
    // MARK: Constants

    /// Sleep stage codes. Any other code is written "0xNN".
    public static let stages: [UInt8: String] = [0x02: "light", 0x03: "deep", 0x04: "rem", 0x05: "awake"]

    public static let commandHRLog: UInt8 = 0x15
    public static let commandStress: UInt8 = 0x37
    public static let commandHRV: UInt8 = 0x39
    public static let commandSteps: UInt8 = 0x43

    public static let frameMarker: UInt8 = 0xBC
    public static let frameHeaderLength = 6
    public static let typeTemperature: UInt8 = 0x25
    public static let typeSleep: UInt8 = 0x27
    public static let typeSpO2: UInt8 = 0x2A

    static let noData: UInt8 = 0xFF
    static let stepsHeader: UInt8 = 0xF0
    static let stepsPacketLength = 13       // bytes 0-12; the checksum byte is not needed
    static let seriesPacketLength = 15      // bytes 0-14; byte 15 is the checksum, never a value
    static let minutesPerDay = 1440
    static let defaultHRSlotMinutes = 5
    static let spo2BlockLength = 49         // days_ago + 24 (min, max) pairs
    static let temperatureBlockLength = 50  // days_ago + parameter + 24 (hh:00, hh:30) pairs

    /// Settings read reply: command id -> (kind, offset of the on/off byte).
    static let prefLayout: [UInt8: (kind: PrefKind, flagOffset: Int)] = [
        0x16: (.heartRate, 2), 0x2C: (.spo2, 2), 0x36: (.stress, 2), 0x38: (.hrv, 2), 0x3A: (.temperature, 3),
    ]
    static let hrIntervalOffset = 3

    // MARK: Helpers

    /// 00:00 of the day `days` before `day`, or nil outside 0001-01-01...9999-12-31.
    static func daysBack(_ day: RingDay, _ days: Int) -> WallMinute? {
        day.adding(days: -days)?.midnight
    }

    /// Rows keyed by time, in chronological order.
    static func inOrder<T>(_ rows: [WallMinute: T]) -> [(WallMinute, T)] {
        rows.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    /// "0x" plus two uppercase hex digits, with no locale involved.
    static func hexLabel(_ code: UInt8) -> String {
        let digits = Array("0123456789ABCDEF")
        return "0x" + String(digits[Int(code >> 4)]) + String(digits[Int(code & 0x0F)])
    }

    // MARK: Activity (0x43)

    /// One 0x43 data packet as (start, steps, calories, metres), or nil.
    static func stepRow(_ packet: ByteView, scale: Int?) -> StepsSlot? {
        guard packet.count >= stepsPacketLength, let slot = packet[4], slot < 96,
              let y = packet[1], let m = packet[2], let d = packet[3],
              let day = RingDay(bcdYear: y, month: m, day: d),
              let start = day.midnight.adding(minutes: 15 * Int(slot)),
              let calories = packet.u16le(at: 7), let steps = packet.u16le(at: 9),
              let distance = packet.u16le(at: 11) else { return nil }
        return StepsSlot(start: start, steps: steps, calories: scale.map { calories * $0 }, distanceMeters: distance)
    }

    /// 0x43 replies -> one row per 15-minute slot, in time order. The first well-formed packet for a slot wins.
    /// With no header in the reply (its first packet lost or damaged), every row's calories is nil: the
    /// scale flag is in the header, so the raw calories could be ten times too small (docs/CHAOS.md).
    public static func steps(_ packets: [Data]) -> [StepsSlot] {
        let ours = packets.map { ByteView($0) }.filter { $0.count >= 2 && $0[0] == commandSteps && $0[1] != noData }
        // The scale flag may arrive after the data it applies to.
        let headers = ours.filter { $0[1] == stepsHeader }
        let scale: Int? = headers.isEmpty ? nil : (headers.contains { $0.count > 3 && $0[3] == 1 } ? 10 : 1)
        var rows: [WallMinute: StepsSlot] = [:]
        for packet in ours where packet[1] != stepsHeader {
            if let row = stepRow(packet, scale: scale), rows[row.start] == nil {
                rows[row.start] = row
            }
        }
        return inOrder(rows).map { $0.1 }
    }

    // MARK: Slot series: HR, stress and HRV

    /// Collects one slot-indexed series. Sub-index 1 carries values from `firstOffset` to byte 14; each later
    /// sub-index carries 13 values from byte 2. Returns the first valid value per slot index, the last non-zero
    /// header byte 3, and whether a 0xFF packet came.
    static func readSeries(_ packets: [Data], command: UInt8, firstOffset: Int)
        -> (values: [Int: Int], headerMinutes: Int?, sawEnd: Bool) {
        let firstCount = seriesPacketLength - firstOffset
        var values: [Int: Int] = [:]
        var headerMinutes: Int?
        var sawEnd = false
        for data in packets {
            let packet = ByteView(data)
            guard packet.count >= 2, packet[0] == command, let sub = packet[1] else { continue }
            if sub == noData {
                sawEnd = true
            } else if sub == 0 {
                if packet.count > 3, let minutes = packet[3], minutes != 0 {
                    headerMinutes = Int(minutes)
                }
            } else if packet.count >= seriesPacketLength {
                let (offset, slot) = sub == 1 ? (firstOffset, 0) : (2, firstCount + 13 * (Int(sub) - 2))
                for (i, value) in packet.slice(offset, seriesPacketLength).enumerated()
                where value != 0 && value != noData && values[slot + i] == nil {
                    values[slot + i] = Int(value)
                }
            }
        }
        return (values, headerMinutes, sawEnd)
    }

    /// Slot indexes to times, dropping slots that start at or after 24:00.
    static func place(_ values: [Int: Int], day: RingDay, slotMinutes: Int) -> [TimedValue] {
        let midnight = day.midnight
        return values.keys.sorted().compactMap { index in
            let offset = index * slotMinutes
            guard offset < minutesPerDay, let time = midnight.adding(minutes: offset), let value = values[index] else {
                return nil
            }
            return TimedValue(time: time, value: value)
        }
    }

    /// 0x15 replies for `day` -> (slot start, bpm). Any 0xFF sub-index packet makes the result empty.
    public static func hrLog(_ packets: [Data], day: RingDay) -> [TimedValue] {
        let series = readSeries(packets, command: commandHRLog, firstOffset: 6)
        if series.sawEnd { return [] }
        return place(series.values, day: day, slotMinutes: series.headerMinutes ?? defaultHRSlotMinutes)
    }

    /// 0x37 replies -> (30-minute slot start, stress 1-100).
    public static func stress(_ packets: [Data], day: RingDay) -> [TimedValue] {
        place(readSeries(packets, command: commandStress, firstOffset: 3).values, day: day, slotMinutes: 30)
    }

    /// 0x39 replies -> (30-minute slot start, HRV in ms).
    public static func hrv(_ packets: [Data], day: RingDay) -> [TimedValue] {
        place(readSeries(packets, command: commandHRV, firstOffset: 3).values, day: day, slotMinutes: 30)
    }

    // MARK: Big-data frames

    /// Joins notification payloads and cuts them into complete frames. An incomplete trailing frame is not
    /// returned; bytes that cannot start a frame are dropped.
    public static func reassembleBigData(_ chunks: [Data]) -> [Data] {
        var joined: [UInt8] = []
        for chunk in chunks { joined.append(contentsOf: chunk) }
        let stream = ByteView(joined)
        var frames: [Data] = []
        var position = 0
        while true {
            guard let start = stream.firstIndex(of: frameMarker, from: position),
                  start + frameHeaderLength <= stream.count,
                  let length = stream.u16le(at: start + 2) else { return frames }
            let end = start + frameHeaderLength + length
            if end > stream.count { return frames }
            frames.append(Data(stream.slice(start, end)))
            position = end
        }
    }

    /// The payload of a frame of the given type, as far as it is present; nil for another type or a short header.
    static func framePayload(_ frame: Data, type: UInt8) -> ByteView? {
        let view = ByteView(frame)
        guard view.count >= frameHeaderLength, view[1] == type, let length = view.u16le(at: 2) else { return nil }
        return ByteView(view.slice(frameHeaderLength, frameHeaderLength + length))
    }

    /// 0x2A frame -> (hour start, mean of min and max %, halves to even). `now` is the day the reply arrived.
    public static func spo2(_ frame: Data, now: RingDay) -> [TimedValue] {
        let payload = framePayload(frame, type: typeSpO2) ?? ByteView([UInt8]())
        var readings: [WallMinute: Int] = [:]
        var block = 0
        while block < payload.count {
            let daysAgo = Int(payload[block] ?? 0)
            let midnight = daysBack(now, daysAgo)
            let pairs = payload.slice(block + 1, block + spo2BlockLength)
            for hour in 0..<(pairs.count / 2) {
                let low = Int(pairs[2 * hour]), high = Int(pairs[2 * hour + 1])
                guard let midnight, low != 0, high != 0, let time = midnight.adding(minutes: 60 * hour),
                      readings[time] == nil else { continue }
                readings[time] = Int((Double(low + high) / 2).rounded(.toNearestOrEven))
            }
            if daysAgo == 0 { break }  // today's block is the last one
            block += spo2BlockLength
        }
        return inOrder(readings).map { TimedValue(time: $0.0, value: $0.1) }
    }

    /// Python's `round(value / 10 + 20, 1)`: the nearest tenth, halves to even.
    static func celsius(_ value: UInt8) -> Double {
        let degrees = Double(value) / 10 + 20
        return (degrees * 10).rounded(.toNearestOrEven) / 10
    }

    /// 0x25 frame -> (hh:00 or hh:30, degrees C rounded to 0.1). A payload shorter than 50 bytes gives [].
    public static func temperature(_ frame: Data, now: RingDay) -> [TemperatureReading] {
        guard let payload = framePayload(frame, type: typeTemperature), payload.count >= temperatureBlockLength else {
            return []
        }
        var readings: [WallMinute: Double] = [:]
        var block = 0
        while block < payload.count {
            let midnight = daysBack(now, Int(payload[block] ?? 0))
            // Byte block+1 is the parameter byte; each value after it is one half hour.
            for (halfHour, value) in payload.slice(block + 2, block + temperatureBlockLength).enumerated() {
                guard let midnight, value != 0, let time = midnight.adding(minutes: 30 * halfHour),
                      readings[time] == nil else { continue }
                readings[time] = celsius(value)
            }
            block += temperatureBlockLength
        }
        return inOrder(readings).map { TemperatureReading(time: $0.0, celsius: $0.1) }
    }

    /// One session, or nil when its days fall outside 0001-01-01...9999-12-31.
    static func sleepSession(daysAgo: Int, startMinute: Int, endMinute: Int, stageBytes: [UInt8],
                             now: RingDay) -> SleepSession? {
        guard let endDay = daysBack(now, daysAgo),
              let startDay = daysBack(now, daysAgo + (startMinute > endMinute ? 1 : 0)),
              let start = startDay.adding(minutes: startMinute),
              let end = endDay.adding(minutes: endMinute) else { return nil }
        var stageList: [SleepStage] = []
        var cursor = start
        for pair in 0..<(stageBytes.count / 2) {
            let code = stageBytes[2 * pair], minutes = Int(stageBytes[2 * pair + 1])
            if minutes == 0 { continue }
            stageList.append(SleepStage(start: cursor, stage: stages[code] ?? hexLabel(code), minutes: minutes))
            guard let next = cursor.adding(minutes: minutes) else { break }  // later stages would start after 9999
            cursor = next
        }
        return SleepSession(start: start, end: end, stages: stageList)
    }

    /// 0x27 frame -> sessions in start order (equal starts keep their frame order).
    public static func sleep(_ frame: Data, now: RingDay) -> [SleepSession] {
        guard let payload = framePayload(frame, type: typeSleep), let count = payload[0] else { return [] }
        var sessions: [SleepSession] = []
        var position = 1
        for _ in 0..<Int(count) {
            guard let daysAgo = payload[position], let length = payload[position + 1] else { break }
            let recordEnd = position + 2 + Int(length)  // L counts from the start-minute field
            guard length >= 4, recordEnd <= payload.count,
                  let startMinute = payload.u16le(at: position + 2), let endMinute = payload.u16le(at: position + 4),
                  startMinute < minutesPerDay, endMinute < minutesPerDay else { break }
            if let session = sleepSession(daysAgo: Int(daysAgo), startMinute: startMinute, endMinute: endMinute,
                                          stageBytes: payload.slice(position + 6, recordEnd), now: now) {
                sessions.append(session)
            }
            position = recordEnd
        }
        // A stable sort: equal starts keep their order in the frame.
        return sessions.enumerated()
            .sorted { $0.element.start != $1.element.start ? $0.element.start < $1.element.start : $0.offset < $1.offset }
            .map { $0.element }
    }

    // MARK: Settings

    /// Decodes a logging-settings read reply; throws when it is not one, or a byte the kind needs is missing.
    public static func pref(_ packet: Data) throws -> PrefReading {
        let view = ByteView(packet)
        guard let id = view[0], let layout = prefLayout[id] else { throw PrefDecodeError.notASettingsReply }
        let needed = layout.kind == .heartRate ? hrIntervalOffset : layout.flagOffset
        guard view.count > needed, let flag = view[layout.flagOffset] else { throw PrefDecodeError.tooShort }
        let interval = layout.kind == .heartRate ? view[hrIntervalOffset].map { Int($0) } : nil
        return PrefReading(kind: layout.kind, enabled: flag == 1, intervalMinutes: interval)
    }

    // MARK: Conveniences taking a wall-clock minute (only its day is used)

    public static func hrLog(_ packets: [Data], day: WallMinute) -> [TimedValue] { hrLog(packets, day: day.ringDay) }
    public static func stress(_ packets: [Data], day: WallMinute) -> [TimedValue] { stress(packets, day: day.ringDay) }
    public static func hrv(_ packets: [Data], day: WallMinute) -> [TimedValue] { hrv(packets, day: day.ringDay) }
    public static func spo2(_ frame: Data, now: WallMinute) -> [TimedValue] { spo2(frame, now: now.ringDay) }
    public static func temperature(_ frame: Data, now: WallMinute) -> [TemperatureReading] {
        temperature(frame, now: now.ringDay)
    }
    public static func sleep(_ frame: Data, now: WallMinute) -> [SleepSession] { sleep(frame, now: now.ringDay) }
}
