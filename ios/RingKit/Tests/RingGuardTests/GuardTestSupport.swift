// RingGuardTests: helpers. Every packet in these tests is made by hand from docs/PROTOCOL.md.
import Foundation
@testable import RingGuard
import RingTime

/// A 16-byte UART packet: the id, the payload padded with 00, then the checksum.
func packet(_ cmd: UInt8, _ payload: [UInt8] = []) -> [UInt8] {
    var p = [cmd] + payload + [UInt8](repeating: 0, count: max(0, 14 - payload.count))
    p = Array(p.prefix(15))
    p.append(PacketGuard.checksum(p))
    return p
}

func bcd(_ v: Int) -> UInt8 { BCD.encode(v)! }

/// The set-time payload for a wall second: six BCD bytes and a language byte.
func clockPayload(_ t: WallSecond, language: UInt8 = 1) -> [UInt8] { t.bcdBytes! + [language] }

/// A u32 little-endian value.
func le32(_ v: Int64) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * Int64($0))) } }

/// The host clock the tests use (and the golden's "now").
let testNow = WallSecond(iso: "2026-03-14T09:26:53")!

func context(_ mode: GuardMode = .live, historyPulled: Bool = true, now: WallSecond = testNow) -> GuardContext {
    GuardContext(buildMode: mode, markerMode: mode, hostNow: now, historyPulled: historyPulled)
}

/// The HR-log payload for `daysAgo` days before the test's today, plus `extra` seconds.
func dayStamp(_ daysAgo: Int, extra: Int64 = 0, now: WallSecond = testNow) -> [UInt8] {
    le32(now.minute.ringDay.adding(days: -daysAgo)!.timegm + extra)
}

func bytes(hex: String) -> [UInt8] {
    var out: [UInt8] = []
    var high: UInt8?
    for c in hex.utf8 {
        let v: UInt8
        switch c {
        case 0x30...0x39: v = c - 0x30
        case 0x61...0x66: v = c - 0x61 + 10
        case 0x41...0x46: v = c - 0x41 + 10
        default: continue
        }
        if let h = high { out.append(h << 4 | v); high = nil } else { high = v }
    }
    return out
}

/// The UART notify characteristic: real, but never written.
let uartNotifyUUID = "6E400003" + GuardCharacteristic.uartBase
