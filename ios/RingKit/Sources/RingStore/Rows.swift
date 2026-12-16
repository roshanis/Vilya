// RingStore: the values that go into and come out of the database.
// Source of truth: store.py. Every timestamp is a naive wall-clock minute ("YYYY-MM-DDTHH:MM").
import RingTime

/// One value of a time series (heart rate, HRV, stress, SpO2, temperature, steps, ...).
public struct SeriesPoint: Hashable, Sendable {
    public var ts: WallMinute
    public var value: Double

    public init(ts: WallMinute, value: Double) {
        self.ts = ts
        self.value = value
    }
}

/// One 15-minute activity slot: steps, calories and distance in metres (store.py's upsert_steps rows).
public struct StepRow: Hashable, Sendable {
    public var start: WallMinute
    public var steps: Int
    /// Nil when the reply's header was lost (the calorie scale is unknown): the stored calories stay as they are.
    public var calories: Int?
    public var distance: Int

    public init(start: WallMinute, steps: Int, calories: Int?, distance: Int) {
        self.start = start
        self.steps = steps
        self.calories = calories
        self.distance = distance
    }
}

/// One sleep stage. A nil `start` means "right after the previous stage" (store.py: `ts or t`).
public struct SleepStage: Hashable, Sendable {
    public var start: WallMinute?
    public var stage: String
    public var minutes: Int

    public init(start: WallMinute?, stage: String, minutes: Int) {
        self.start = start
        self.stage = stage
        self.minutes = minutes
    }
}

/// One night: start, end and the stages. Sessions read back from the store always carry stage starts.
public struct SleepSession: Hashable, Sendable {
    public var start: WallMinute
    public var end: WallMinute
    public var stages: [SleepStage]

    public init(start: WallMinute, end: WallMinute, stages: [SleepStage]) {
        self.start = start
        self.end = end
        self.stages = stages
    }

    /// The day the session ended on (sleep_sessions.wake_day).
    public var wakeDay: RingDay { end.ringDay }
}

/// One battery_log row. `ts` is kept as stored: rows recovered from early logs may carry seconds.
public struct BatteryReading: Hashable, Sendable {
    public var ts: String
    public var percent: Int?
    public var charging: Bool?
    public var source: String

    public init(ts: String, percent: Int?, charging: Bool?, source: String) {
        self.ts = ts
        self.percent = percent
        self.charging = charging
        self.source = source
    }

    /// `ts` as a wall-clock minute (seconds dropped), or nil when it is not ISO text.
    public var minute: WallMinute? { WallMinute(iso: ts) ?? WallSecond(iso: ts)?.minute }

    /// `ts` as a wall-clock second (a minute-only timestamp has second 0), or nil when it is not ISO text.
    public var second: WallSecond? { WallSecond(iso: ts) }
}

/// One raw_packets row. `hex` is lower-case bytes separated by spaces; `payload` carries the raw
/// bytes directly when the row is stored as a binary BLOB (nil for legacy text rows).
public struct RawPacketRow: Hashable, Sendable {
    public var id: Int64
    public var syncedAt: String
    public var label: String
    public var hex: String
    /// Raw packet bytes when stored as a BLOB; nil for legacy hex text rows.
    public var payload: [UInt8]?
    /// The reply batch; nil for rows stored before batches were numbered.
    public var batch: Int64?

    public init(id: Int64, syncedAt: String, label: String, hex: String, batch: Int64?, payload: [UInt8]? = nil) {
        self.id = id
        self.syncedAt = syncedAt
        self.label = label
        self.hex = hex
        self.payload = payload
        self.batch = batch
    }
}

/// One morning_notes row. `facts` and `noteValues` are JSON text, stored as given.
public struct MorningNote: Hashable, Sendable {
    public var day: RingDay
    public var createdAt: WallMinute
    public var facts: String
    public var noteValues: String
    public var plain: String
    public var fixed: String
    /// "plain" or "ai" (the table's CHECK refuses anything else).
    public var source: String
    public var aiText: String?
    public var reason: String
    public var sent: String?
    public var sentInstructions: String?
    public var sentAt: String?

    public init(day: RingDay, createdAt: WallMinute, facts: String, noteValues: String, plain: String,
                fixed: String = "", source: String, aiText: String? = nil, reason: String,
                sent: String? = nil, sentInstructions: String? = nil, sentAt: String? = nil) {
        self.day = day
        self.createdAt = createdAt
        self.facts = facts
        self.noteValues = noteValues
        self.plain = plain
        self.fixed = fixed
        self.source = source
        self.aiText = aiText
        self.reason = reason
        self.sent = sent
        self.sentInstructions = sentInstructions
        self.sentAt = sentAt
    }
}

/// Hex text of packet bytes as raw_packets stores it (Python's `bytes.hex(" ")`): "aa 0b ff".
public enum PacketHex {
    private static let digits = Array("0123456789abcdef".utf8)

    public static func encode(_ bytes: [UInt8]) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count * 3)
        for (i, b) in bytes.enumerated() {
            if i > 0 { out.append(0x20) }
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The bytes of `text` (Python's `bytes.fromhex`: pairs of hex digits, ASCII whitespace allowed
    /// between pairs). Nil for anything else.
    public static func decode(_ text: String) -> [UInt8]? {
        var out: [UInt8] = []
        var high: UInt8?
        for c in text.utf8 {
            if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0B || c == 0x0C {
                if high != nil { return nil }
                continue
            }
            let v: UInt8
            switch c {
            case 0x30...0x39: v = c - 0x30
            case 0x41...0x46: v = c - 0x41 + 10
            case 0x61...0x66: v = c - 0x61 + 10
            default: return nil
            }
            if let h = high {
                out.append(h << 4 | v)
                high = nil
            } else {
                high = v
            }
        }
        return high == nil ? out : nil
    }
}
