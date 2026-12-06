// RingProtocol: checksums, CRC and hex text.
// Source of truth: docs/PROTOCOL.md §2 (UART checksum) and §3 (CRC-16/MODBUS).
import Foundation

public enum RingChecksum {
    /// The UART checksum (§2): the sum of bytes 0–14, keeping only the low 8 bits.
    /// Bytes past index 14 are ignored; a shorter input sums what it has.
    public static func uart(_ bytes: [UInt8]) -> UInt8 {
        var sum: UInt32 = 0
        for byte in bytes.prefix(15) { sum &+= UInt32(byte) }
        return UInt8(truncatingIfNeeded: sum)
    }

    /// CRC-16/MODBUS (§3): initial value 0xFFFF, reflected polynomial 0xA001, no final XOR.
    /// The check value of the ASCII text "123456789" is 0x4B37; an empty input gives 0xFFFF.
    public static func crc16Modbus(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if crc & 0x0001 != 0 {
                    crc = (crc >> 1) ^ 0xA001
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }
}

/// Uppercase hex text, for logs and tests.
public enum RingHex {
    private static let digits: [Character] = Array("0123456789ABCDEF")

    /// "BC 2A 01 00" style text.
    public static func string(_ bytes: [UInt8], separator: String = " ") -> String {
        bytes.map { byte in String([digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]]) }
            .joined(separator: separator)
    }

    /// Bytes from hex text. Spaces are ignored; any other non-hex character, or an odd number of
    /// digits, gives nil.
    public static func bytes(_ text: String) -> [UInt8]? {
        var out: [UInt8] = []
        var high: UInt8? = nil
        for scalar in text.unicodeScalars {
            if scalar == " " { continue }
            guard let value = nibbleValue(scalar) else { return nil }
            if let h = high {
                out.append(h << 4 | value)
                high = nil
            } else {
                high = value
            }
        }
        return high == nil ? out : nil
    }

    private static func nibbleValue(_ scalar: Unicode.Scalar) -> UInt8? {
        switch scalar.value {
        case 0x30...0x39: return UInt8(scalar.value - 0x30)
        case 0x41...0x46: return UInt8(scalar.value - 0x41 + 10)
        case 0x61...0x66: return UInt8(scalar.value - 0x61 + 10)
        default: return nil
        }
    }
}

enum LittleEndian {
    static func bytes(_ value: UInt32) -> [UInt8] {
        [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
         UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24)]
    }

    static func bytes(_ value: UInt16) -> [UInt8] {
        [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
    }
}
