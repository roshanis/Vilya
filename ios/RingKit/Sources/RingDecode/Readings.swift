// RingDecode: the values the decoders return.
// Source of truth: docs/PARSER-INTERFACE.md (return shapes of the parse_* functions in parsers.py).
import RingTime

/// One 15-minute activity slot (0x43): `parse_steps` rows.
public struct StepsSlot: Hashable, Sendable {
    public let start: WallMinute
    public let steps: Int
    /// Already multiplied by 10 when the reply's header sets the calorie-scale flag. Nil when no header came
    /// with the data (a lost or damaged first packet): the scale is unknown, so calories are left out.
    public let calories: Int?
    public let distanceMeters: Int

    public init(start: WallMinute, steps: Int, calories: Int?, distanceMeters: Int) {
        self.start = start
        self.steps = steps
        self.calories = calories
        self.distanceMeters = distanceMeters
    }
}

/// A whole-number reading at a slot start: heart rate (bpm), stress, HRV (ms) or SpO2 (%).
public struct TimedValue: Hashable, Sendable {
    public let time: WallMinute
    public let value: Int

    public init(time: WallMinute, value: Int) {
        self.time = time
        self.value = value
    }
}

/// A temperature reading at hh:00 or hh:30, in degrees Celsius rounded to 0.1.
public struct TemperatureReading: Hashable, Sendable {
    public let time: WallMinute
    public let celsius: Double

    public init(time: WallMinute, celsius: Double) {
        self.time = time
        self.celsius = celsius
    }
}

/// One stage of a sleep session.
public struct SleepStage: Hashable, Sendable {
    public let start: WallMinute
    /// "light", "deep", "rem", "awake", or "0xNN" (two uppercase hex digits) for an unknown code.
    public let stage: String
    public let minutes: Int

    public init(start: WallMinute, stage: String, minutes: Int) {
        self.start = start
        self.stage = stage
        self.minutes = minutes
    }
}

/// One sleep session from a 0x27 frame.
public struct SleepSession: Hashable, Sendable {
    public let start: WallMinute
    public let end: WallMinute
    public let stages: [SleepStage]

    public init(start: WallMinute, end: WallMinute, stages: [SleepStage]) {
        self.start = start
        self.end = end
        self.stages = stages
    }
}

/// The kind of a logging-settings read reply.
public enum PrefKind: String, Hashable, Sendable, CaseIterable {
    case heartRate = "heart_rate"
    case spo2
    case stress
    case hrv
    case temperature
}

/// A decoded logging-settings read reply (`parse_pref`).
public struct PrefReading: Hashable, Sendable {
    public let kind: PrefKind
    /// True only when the on/off byte is exactly 1.
    public let enabled: Bool
    /// The heart-rate logging interval in minutes; nil for the other kinds.
    public let intervalMinutes: Int?

    public init(kind: PrefKind, enabled: Bool, intervalMinutes: Int?) {
        self.kind = kind
        self.enabled = enabled
        self.intervalMinutes = intervalMinutes
    }
}

/// Why `RingDecoder.pref` refused a packet (Python raises ValueError for both).
public enum PrefDecodeError: Error, Hashable, Sendable {
    /// Empty, or byte 0 is not 0x16, 0x2C, 0x36, 0x38 or 0x3A.
    case notASettingsReply
    /// A byte the kind needs is missing.
    case tooShort
}
