import Foundation

/// Whether a night's sleep stages could be read (vilya #22). The ring's firmware can send stage codes this app
/// does not know yet; the decoder keeps them under their own name ("0x05") and the scores never count them as
/// sleep or awake. This says which of four cases a night is in, from its per-stage minutes, so the Last night
/// card can say so instead of showing an empty chart or a zero as if it were known.
public enum SleepStagesState: Equatable, Sendable {
    /// No minutes at all.
    case empty
    /// Only stage codes this app can't read: the session is shown with its times, but no stages or score.
    case unreadable(unknownMinutes: Int)
    /// Only awake minutes (a known stage): a real night with no sleep in it.
    case awakeOnly
    /// Light, deep or REM minutes; `unknownMinutes` more had a code this app can't read (0 when none).
    case readable(unknownMinutes: Int)

    /// The stages the app knows; every other name is a code it can't read yet.
    public static let known: Set<String> = ["light", "deep", "rem", "awake"]

    /// The case for a night's per-stage minutes ("light": 120, "0x05": 30, ...). Negative minutes count as 0.
    public static func of(totals: [String: Int]) -> SleepStagesState {
        var asleep = 0, awake = 0, unknown = 0
        for (stage, raw) in totals {
            let m = max(0, raw)
            switch stage {
            case "light", "deep", "rem": asleep += m
            case "awake": awake += m
            default: unknown += m
            }
        }
        if asleep > 0 { return .readable(unknownMinutes: unknown) }
        if unknown > 0 { return .unreadable(unknownMinutes: unknown) }
        if awake > 0 { return .awakeOnly }
        return .empty
    }

    /// Whether the app can read this stage name.
    public static func isKnown(_ stage: String) -> Bool { known.contains(stage) }

    /// Which spans of a night the stage chart draws (indices into `stages`, in order): only stages the app can
    /// read. An unreadable span leaves a gap, so it is never drawn as light sleep or as awake.
    public static func drawnSpans(_ stages: [String]) -> [Int] {
        stages.indices.filter { isKnown(stages[$0]) }
    }

    /// Where the stage chart ends span `index`, in seconds on the same clock as `starts` and `ends`. A span is
    /// drawn at least `minimumSeconds` wide, so a short waking stays visible, but never past the start of a
    /// later span whose stage can't be read: that gap keeps its true length (promise S8).
    public static func drawnEnd(_ index: Int, stages: [String], starts: [Double], ends: [Double],
                                minimumSeconds: Double = 180) -> Double {
        let widened = max(ends[index], starts[index] + minimumSeconds)
        let gaps = stages.indices.filter { $0 > index && !isKnown(stages[$0]) }.map { starts[$0] }
        guard let firstGap = gaps.filter({ $0 >= ends[index] }).min() else { return widened }
        return max(ends[index], min(widened, firstGap))
    }

    /// Where the stage chart draws a step line between two spans (the index of the later span): between two
    /// neighbouring readable spans of different stages, never into or out of a gap.
    public static func connectors(_ stages: [String]) -> [Int] {
        stages.indices.dropFirst().filter { k in
            isKnown(stages[k - 1]) && isKnown(stages[k]) && stages[k - 1] != stages[k]
        }
    }

    /// The line the Last night card shows for this case, or nil when the stages speak for themselves.
    public var line: String? {
        switch self {
        case .empty, .awakeOnly, .readable(unknownMinutes: 0):
            return nil
        case .unreadable:
            return "The ring recorded a session, but the sleep stages could not be read. "
                + "It is kept, so a later update can read it."
        case .readable(let m):
            let time = Wording.duration(minutes: m) ?? "\(m) min"
            return "\(time) had a sleep stage the app can't read yet and is not counted as sleep."
        }
    }
}
