// RingTime: binary-coded decimal, as the ring writes dates and times.
// Source of truth: docs/PROTOCOL.md §4 (set time) and §6.1 (activity dates): one BCD byte per field.

/// Binary-coded decimal bytes: 0x26 means 26.
public enum BCD {
    /// The value 0...99 of one BCD byte, or nil when either nibble is above 9.
    public static func decode(_ byte: UInt8) -> Int? {
        let high = Int(byte >> 4), low = Int(byte & 0x0F)
        guard high <= 9, low <= 9 else { return nil }
        return high * 10 + low
    }

    /// One BCD byte for a value 0...99, or nil for any other value.
    public static func encode(_ value: Int) -> UInt8? {
        guard value >= 0, value <= 99 else { return nil }
        return UInt8((value / 10) << 4 | value % 10)
    }

    /// Whether both nibbles of `byte` are 0...9.
    public static func isValid(_ byte: UInt8) -> Bool { decode(byte) != nil }
}
