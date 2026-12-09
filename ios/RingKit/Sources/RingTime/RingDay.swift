// RingTime: a calendar day of the ring's naive wall clock ("YYYY-MM-DD").
// Source of truth: docs/PROTOCOL.md §4 and the plan's package table (see Civil.swift).
import Foundation

/// One calendar day in naive wall-clock time, from 0001-01-01 to 9999-12-31.
/// Text form: "YYYY-MM-DD" (Python's `date.isoformat()`).
public struct RingDay: Hashable, Comparable, Sendable, CustomStringConvertible {
    /// Days since 1970-01-01 (negative before it).
    public let daysSince1970: Int

    /// The day `daysSince1970` days after 1970-01-01, or nil outside 0001-01-01...9999-12-31.
    public init?(daysSince1970: Int) {
        guard daysSince1970 >= RingCalendar.minDayNumber, daysSince1970 <= RingCalendar.maxDayNumber else {
            return nil
        }
        self.daysSince1970 = daysSince1970
    }

    /// The given date, or nil if it does not exist (month 13, February 30, year 0, ...).
    public init?(year: Int, month: Int, day: Int) {
        guard year >= RingCalendar.minYear, year <= RingCalendar.maxYear,
              month >= 1, month <= 12,
              day >= 1, day <= RingCalendar.daysInMonth(year: year, month: month) else { return nil }
        self.daysSince1970 = RingCalendar.daysFromCivil(year: year, month: month, day: day)
    }

    /// Parses exactly "YYYY-MM-DD" (ASCII digits, four-digit year). Anything else gives nil.
    public init?(iso text: String) {
        guard let parsed = ISOText.withUTF8Bytes(text, { b -> RingDay? in
            guard b.count == 10 else { return nil }
            return RingDay(parsingPrefix: b)
        }) else { return nil }
        self = parsed
    }

    /// Reads "YYYY-MM-DD" from the first 10 bytes of `b` without allocating.
    init?(parsingPrefix b: UnsafeBufferPointer<UInt8>) {
        guard b.count >= 10, ISOText.byte(b, 4, is: 0x2D), ISOText.byte(b, 7, is: 0x2D),
              let y = ISOText.digits(b, 0, 4), let m = ISOText.digits(b, 5, 2), let d = ISOText.digits(b, 8, 2)
        else { return nil }
        self.init(year: y, month: m, day: d)
    }

    /// The date from three BCD bytes as the ring sends them: year - 2000, month, day (PROTOCOL.md §6.1).
    /// Nil when a nibble is above 9 or the date does not exist.
    public init?(bcdYear: UInt8, month: UInt8, day: UInt8) {
        guard let y = BCD.decode(bcdYear), let m = BCD.decode(month), let d = BCD.decode(day) else { return nil }
        self.init(year: 2000 + y, month: m, day: d)
    }

    public var year: Int { RingCalendar.civilFromDays(daysSince1970).year }
    public var month: Int { RingCalendar.civilFromDays(daysSince1970).month }
    public var day: Int { RingCalendar.civilFromDays(daysSince1970).day }

    /// Monday = 0 ... Sunday = 6, the same as Python's `date.weekday()`.
    public var weekday: Int { RingCalendar.floorMod(daysSince1970 + 3, 7) }   // 1970-01-01 was a Thursday

    /// "YYYY-MM-DD".
    public var iso: String {
        let c = RingCalendar.civilFromDays(daysSince1970)
        return ISOText.pad(c.year, 4) + "-" + ISOText.pad(c.month, 2) + "-" + ISOText.pad(c.day, 2)
    }

    public var description: String { iso }

    /// 00:00 of this day.
    public var midnight: WallMinute { WallMinute(uncheckedMinutes: daysSince1970 * WallMinute.perDay) }

    /// The day `days` later (earlier when negative), or nil outside the supported range.
    public func adding(days: Int) -> RingDay? {
        let (sum, overflow) = daysSince1970.addingReportingOverflow(days)
        return overflow ? nil : RingDay(daysSince1970: sum)
    }

    /// Whole days from `other` to this day: positive when this day is later.
    public func days(since other: RingDay) -> Int { daysSince1970 - other.daysSince1970 }

    /// The year - 2000, month and day as BCD bytes, or nil for a year outside 2000...2099.
    public var bcdBytes: [UInt8]? {
        let c = RingCalendar.civilFromDays(daysSince1970)
        guard let y = BCD.encode(c.year - 2000), let m = BCD.encode(c.month), let d = BCD.encode(c.day) else {
            return nil
        }
        return [y, m, d]
    }

    /// Midnight of this day as Unix seconds when the wall time is read as UTC (Python's `calendar.timegm`).
    public var timegm: Int64 { Int64(daysSince1970) * 86_400 }

    public static func < (lhs: RingDay, rhs: RingDay) -> Bool { lhs.daysSince1970 < rhs.daysSince1970 }
}

extension RingDay: Codable {
    /// Encoded as its "YYYY-MM-DD" text.
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let day = RingDay(iso: text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a YYYY-MM-DD day")
        }
        self = day
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(iso)
    }
}
