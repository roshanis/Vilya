// RingTime: a minute of the ring's naive wall clock ("YYYY-MM-DDTHH:MM") and a second ("...:SS").
// Source of truth: docs/PROTOCOL.md §4 and the plan's package table (see Civil.swift).
import Foundation

/// One minute of naive wall-clock time, from 0001-01-01T00:00 to 9999-12-31T23:59.
/// Text form: "YYYY-MM-DDTHH:MM" (Python's `datetime.isoformat(timespec="minutes")`), the form every
/// timestamp in the database uses. It has no time zone: it is whatever the ring's clock said.
public struct WallMinute: Hashable, Comparable, Sendable, CustomStringConvertible {
    public static let perDay = 1440

    /// Minutes since 1970-01-01T00:00 of the same naive clock (negative before it).
    public let minutesSince1970: Int

    init(uncheckedMinutes: Int) { minutesSince1970 = uncheckedMinutes }

    /// The minute `minutesSince1970` after 1970-01-01T00:00, or nil outside the supported range.
    public init?(minutesSince1970: Int) {
        guard minutesSince1970 >= RingCalendar.minDayNumber * WallMinute.perDay,
              minutesSince1970 < (RingCalendar.maxDayNumber + 1) * WallMinute.perDay else { return nil }
        self.minutesSince1970 = minutesSince1970
    }

    /// `hour`:`minute` on `day`, or nil for an hour outside 0...23 or a minute outside 0...59.
    public init?(day: RingDay, hour: Int, minute: Int) {
        guard hour >= 0, hour <= 23, minute >= 0, minute <= 59 else { return nil }
        self.minutesSince1970 = day.daysSince1970 * WallMinute.perDay + hour * 60 + minute
    }

    /// The minute `minuteOfDay` (0..<1440) after midnight of `day`, or nil outside that range.
    public init?(day: RingDay, minuteOfDay: Int) {
        guard minuteOfDay >= 0, minuteOfDay < WallMinute.perDay else { return nil }
        self.minutesSince1970 = day.daysSince1970 * WallMinute.perDay + minuteOfDay
    }

    public init?(year: Int, month: Int, day: Int, hour: Int, minute: Int) {
        guard let d = RingDay(year: year, month: month, day: day) else { return nil }
        self.init(day: d, hour: hour, minute: minute)
    }

    /// Parses exactly "YYYY-MM-DDTHH:MM". Seconds, fractions, zones and spaces give nil;
    /// use `WallSecond(iso:)` for text that may carry seconds.
    public init?(iso text: String) {
        guard let parsed = ISOText.withUTF8Bytes(text, { b -> WallMinute? in
            guard b.count == 16 else { return nil }
            return WallMinute(parsing: b)
        }) else { return nil }
        self = parsed
    }

    /// Shared by WallMinute and WallSecond: reads "YYYY-MM-DDTHH:MM" from the first 16 bytes.
    init?(parsing b: UnsafeBufferPointer<UInt8>) {
        guard b.count >= 16, ISOText.byte(b, 10, is: 0x54), ISOText.byte(b, 13, is: 0x3A),
              let day = RingDay(parsingPrefix: b),
              let h = ISOText.digits(b, 11, 2), let m = ISOText.digits(b, 14, 2) else { return nil }
        self.init(day: day, hour: h, minute: m)
    }

    /// The wall-clock minute a real instant shows in `timeZone` (seconds dropped).
    /// Nil for a non-finite or out-of-range instant.
    public init?(instant: Date, timeZone: TimeZone) {
        guard let second = WallSecond(instant: instant, timeZone: timeZone) else { return nil }
        self = second.minute
    }

    /// The wall-clock minute a real instant shows at a fixed UTC offset (seconds dropped).
    public init?(instant: Date, secondsFromGMT: Int) {
        guard let second = WallSecond(instant: instant, secondsFromGMT: secondsFromGMT) else { return nil }
        self = second.minute
    }

    public var ringDay: RingDay { RingDay(daysSince1970: RingCalendar.floorDiv(minutesSince1970, WallMinute.perDay))! }
    /// Minutes since this day's midnight, 0..<1440.
    public var minuteOfDay: Int { RingCalendar.floorMod(minutesSince1970, WallMinute.perDay) }
    public var hour: Int { minuteOfDay / 60 }
    public var minute: Int { minuteOfDay % 60 }

    /// "YYYY-MM-DDTHH:MM".
    public var iso: String { ringDay.iso + "T" + ISOText.pad(hour, 2) + ":" + ISOText.pad(minute, 2) }
    public var description: String { iso }

    /// The minute `minutes` later (earlier when negative), or nil outside the supported range.
    public func adding(minutes: Int) -> WallMinute? {
        let (sum, overflow) = minutesSince1970.addingReportingOverflow(minutes)
        return overflow ? nil : WallMinute(minutesSince1970: sum)
    }

    /// The same time of day `days` later (earlier when negative), or nil outside the supported range.
    public func adding(days: Int) -> WallMinute? {
        let (delta, overflow) = days.multipliedReportingOverflow(by: WallMinute.perDay)
        return overflow ? nil : adding(minutes: delta)
    }

    /// Whole minutes from `other` to this minute: positive when this one is later.
    public func minutes(since other: WallMinute) -> Int { minutesSince1970 - other.minutesSince1970 }

    /// How many whole minutes ago this wall-clock minute was at `instant`, read on the wall clock of
    /// `timeZone`: both sides on the same clock, so the zone's offset never gets into the answer. Negative
    /// when this minute is still ahead; nil when the instant has no wall minute. A reading at 10:00 is
    /// 720 minutes old at 22:00 in Chicago, in Brisbane and in UTC alike.
    public func age(at instant: Date, timeZone: TimeZone) -> Int? {
        WallMinute(instant: instant, timeZone: timeZone)?.minutes(since: self)
    }

    /// Unix seconds when this wall time is read as UTC (Python's `calendar.timegm`).
    public var timegm: Int64 { Int64(minutesSince1970) * 60 }

    /// The real instant this wall time names at a fixed UTC offset.
    public func instant(secondsFromGMT: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval(timegm - Int64(secondsFromGMT)))
    }

    public static func < (lhs: WallMinute, rhs: WallMinute) -> Bool { lhs.minutesSince1970 < rhs.minutesSince1970 }
}

extension WallMinute: Codable {
    /// Encoded as its "YYYY-MM-DDTHH:MM" text.
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let minute = WallMinute(iso: text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a YYYY-MM-DDTHH:MM time")
        }
        self = minute
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(iso)
    }
}

/// One second of naive wall-clock time. Used where seconds matter: setting the ring's clock and
/// comparing it with the phone's ("within ±2 minutes"), and timing battery readings. Text form:
/// "YYYY-MM-DDTHH:MM:SS".
public struct WallSecond: Hashable, Comparable, Sendable, CustomStringConvertible {
    /// Seconds since 1970-01-01T00:00:00 of the same naive clock (negative before it).
    public let secondsSince1970: Int64

    /// Nil outside 0001-01-01T00:00:00...9999-12-31T23:59:59.
    public init?(secondsSince1970: Int64) {
        let low = Int64(RingCalendar.minDayNumber) * 86_400
        let high = Int64(RingCalendar.maxDayNumber + 1) * 86_400
        guard secondsSince1970 >= low, secondsSince1970 < high else { return nil }
        self.secondsSince1970 = secondsSince1970
    }

    /// `minute` plus `second` (0...59) seconds.
    public init?(minute: WallMinute, second: Int) {
        guard second >= 0, second <= 59 else { return nil }
        self.secondsSince1970 = minute.timegm + Int64(second)
    }

    /// Second 0 of `minute`. This cannot fail: every wall-clock minute is inside the range of seconds.
    public init(minute: WallMinute) {
        self.secondsSince1970 = minute.timegm
    }

    /// Parses "YYYY-MM-DDTHH:MM:SS", or "YYYY-MM-DDTHH:MM" as second 0. Anything else gives nil.
    public init?(iso text: String) {
        guard let parsed = ISOText.withUTF8Bytes(text, { b -> WallSecond? in
            guard b.count == 16 || b.count == 19, let minute = WallMinute(parsing: b) else { return nil }
            var second = 0
            if b.count == 19 {
                guard ISOText.byte(b, 16, is: 0x3A), let s = ISOText.digits(b, 17, 2) else { return nil }
                second = s
            }
            return WallSecond(minute: minute, second: second)
        }) else { return nil }
        self = parsed
    }

    /// The wall-clock second a real instant shows at a fixed UTC offset (fractions dropped).
    public init?(instant: Date, secondsFromGMT: Int) {
        let t = instant.timeIntervalSince1970.rounded(.down)
        guard t.isFinite, abs(t) < 1e15 else { return nil }
        self.init(secondsSince1970: Int64(t) + Int64(secondsFromGMT))
    }

    /// The wall-clock second a real instant shows in `timeZone`, with that zone's offset at that instant.
    public init?(instant: Date, timeZone: TimeZone) {
        self.init(instant: instant, secondsFromGMT: timeZone.secondsFromGMT(for: instant))
    }

    public var minute: WallMinute {
        WallMinute(uncheckedMinutes: Int(RingCalendar.floorDiv(Int(secondsSince1970), 60)))
    }
    /// 0...59.
    public var second: Int { RingCalendar.floorMod(Int(secondsSince1970), 60) }

    /// "YYYY-MM-DDTHH:MM:SS".
    public var iso: String { minute.iso + ":" + ISOText.pad(second, 2) }
    public var description: String { iso }

    /// Year - 2000, month, day, hour, minute, second as BCD bytes (PROTOCOL.md §4),
    /// or nil for a year outside 2000...2099.
    public var bcdBytes: [UInt8]? {
        let m = minute
        guard let date = m.ringDay.bcdBytes, let h = BCD.encode(m.hour), let mi = BCD.encode(m.minute),
              let s = BCD.encode(second) else { return nil }
        return date + [h, mi, s]
    }

    /// Reads six BCD bytes (year - 2000, month, day, hour, minute, second). Nil when a nibble is
    /// above 9 or any field is out of range.
    public init?(bcd bytes: [UInt8]) {
        guard bytes.count == 6,
              let day = RingDay(bcdYear: bytes[0], month: bytes[1], day: bytes[2]),
              let h = BCD.decode(bytes[3]), let mi = BCD.decode(bytes[4]), let s = BCD.decode(bytes[5]),
              let minute = WallMinute(day: day, hour: h, minute: mi) else { return nil }
        self.init(minute: minute, second: s)
    }

    /// The real instant this wall time names at a fixed UTC offset.
    public func instant(secondsFromGMT: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval(secondsSince1970 - Int64(secondsFromGMT)))
    }

    public static func < (lhs: WallSecond, rhs: WallSecond) -> Bool { lhs.secondsSince1970 < rhs.secondsSince1970 }
}
