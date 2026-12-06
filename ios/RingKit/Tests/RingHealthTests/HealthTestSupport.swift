// RingHealthTests: shared helpers. Synthetic zone rules with the 2026 changes of the US central zone
// (-21600 in winter, -18000 in summer), and short ways to write wall times and clock sets.
import RingHealth
import RingStore
import RingTime

enum H {
    static func m(_ text: String) -> WallMinute { WallMinute(iso: text)! }
    static func day(_ text: String) -> RingDay { RingDay(iso: text)! }

    static func set(_ wall: String, _ offset: Int) -> ClockSet {
        ClockSet(wall: WallSecond(iso: wall)!, secondsFromGMT: offset)!
    }

    /// The real moment (Unix seconds) of wall time `wall` read with `offset`.
    static func unix(_ wall: String, _ offset: Int) -> Int64 {
        WallSecond(iso: wall)!.secondsSince1970 - Int64(offset)
    }

    /// 2026-03-08 02:00 at -21600, when -18000 starts.
    static let springChange = unix("2026-03-08T02:00", -21600)
    /// 2026-11-01 02:00 at -18000, when -21600 starts again.
    static let fallChange = unix("2026-11-01T02:00", -18000)

    /// -21600, then -18000 from the spring change, then -21600 from the fall change.
    static let central = FixedRulesZone(identifier: "Test/Central",
                                        steps: [(fromUnix: 0, offset: -21600), (fromUnix: springChange, offset: -18000),
                                                (fromUnix: fallChange, offset: -21600)])

    /// One offset at every moment.
    static func fixed(_ offset: Int) -> FixedRulesZone {
        FixedRulesZone(identifier: "Test/Fixed", steps: [(fromUnix: 0, offset: offset)])
    }

    /// Every 15-minute wall slot from `from` up to and including `through`.
    static func slots(from: String, through: String) -> [WallMinute] {
        Array(stride(from: m(from).minutesSince1970, through: m(through).minutesSince1970, by: 15))
            .map { WallMinute(minutesSince1970: $0)! }
    }

    /// A night with stages one after the other from `start`, each with its stored start.
    static func night(_ start: String, _ end: String, _ stages: [(String, Int)]) -> SleepSession {
        var t = m(start)
        var out: [SleepStage] = []
        for (name, minutes) in stages {
            out.append(SleepStage(start: t, stage: name, minutes: minutes))
            t = t.adding(minutes: minutes)!
        }
        return SleepSession(start: m(start), end: m(end), stages: out)
    }
}

/// A small seeded generator (SplitMix64), so randomised tests run the same every time.
struct SeededGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A whole number in `range`.
    mutating func int(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }
}
