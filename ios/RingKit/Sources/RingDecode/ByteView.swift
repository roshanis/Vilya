// RingDecode: a bounds-checked view of packet bytes.
// Every read returns nil (or an empty slice) instead of trapping, whatever the input's length, and
// whatever the `startIndex` of the `Data` it came from (a `Data` slice does not start at 0).
import Foundation

/// The bytes of one packet, frame or chunk, indexed from 0. Reads outside the bytes give nil.
public struct ByteView: Sendable, Equatable {
    public let bytes: [UInt8]

    public init(_ data: Data) { bytes = [UInt8](data) }
    public init(_ bytes: [UInt8]) { self.bytes = bytes }

    public var count: Int { bytes.count }
    public var isEmpty: Bool { bytes.isEmpty }

    /// The byte at `index`, or nil when `index` is outside 0..<count.
    public subscript(_ index: Int) -> UInt8? {
        index >= 0 && index < bytes.count ? bytes[index] : nil
    }

    /// The little-endian u16 at `index` and `index + 1`, or nil when either byte is missing.
    public func u16le(at index: Int) -> Int? {
        guard index >= 0, index < bytes.count - 1 else { return nil }
        return Int(bytes[index]) | Int(bytes[index + 1]) << 8
    }

    /// The bytes from `start` up to (not including) `end`, clamped to the bytes present, like a Python slice
    /// with non-negative bounds. Never traps; an empty array when nothing is in range.
    public func slice(_ start: Int, _ end: Int) -> [UInt8] {
        let lower = min(max(start, 0), bytes.count)
        let upper = min(max(end, lower), bytes.count)
        return Array(bytes[lower..<upper])
    }

    /// The first index at or after `start` whose byte is `value`, or nil.
    public func firstIndex(of value: UInt8, from start: Int) -> Int? {
        var index = max(start, 0)
        while index < bytes.count {
            if bytes[index] == value { return index }
            index += 1
        }
        return nil
    }
}
