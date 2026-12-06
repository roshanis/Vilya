// RingHealth: from the rows the phone stores to the samples wanted in Health. Steps: at most one sample per
// stored 15-minute slot. Sleep: for each wake day, either nothing or one in-bed sample and one sample per
// written stage of the night the app shows. Every time is placed in real time by `RingClockMap`.
// Source of truth: docs/PROTOCOL.md §6.1 (steps slots, u16 steps) and §7.3 (sleep stages), RingStore's rows
// (`series`, `sleepForDay`), and RingScores' stage names (light, deep and REM count as sleep).
import RingStore
import RingTime

/// The stored rows the mapping reads: the steps slots of the window and each wake day's night.
public struct HealthSourceRows: Sendable {
    /// The ring days and wake days to map.
    public var window: ClosedRange<RingDay>
    /// The "steps" series: one point per stored slot, at the slot's wall start.
    public var steps: [SeriesPoint]
    /// Wake day to the night the app shows for it (`RingDatabase.sleepForDay`).
    public var nights: [RingDay: SleepSession]

    public init(window: ClosedRange<RingDay>, steps: [SeriesPoint], nights: [RingDay: SleepSession]) {
        self.window = window
        self.steps = steps
        self.nights = nights
    }
}

/// What the mapping wants in Health, and what it left alone.
public struct HealthWanted: Sendable, Equatable {
    /// The samples wanted, each at version 0.
    public var samples: [HealthSample]
    /// Whole groups to leave as they are: nights not placed by the clock map, nights whose written stages
    /// overlap or number more than `HealthIDs.maxStages`, and nights whose real in-bed end is more than
    /// `HealthMapping.futureToleranceSeconds` after now.
    public var skippedGroups: Set<HealthGroup>
    /// Identifiers of single steps slots to leave as they are: slots not placed by the clock map, placed
    /// slots that overlap another placed slot, and slots whose real end is more than
    /// `HealthMapping.futureToleranceSeconds` after now.
    public var keepIDs: Set<String>
    /// Steps slots not written: a value that is not a step count (0, negative, not whole, above 65535),
    /// not placed by the clock map, or overlapping another placed slot. Slots kept because of their end
    /// are not counted.
    public var skippedSlots: Int
    /// Nights not written: not placed by the clock map, overlapping written stages, or more than
    /// `HealthIDs.maxStages` written stages. Nights with no written stage and nights kept because of their
    /// end are not counted.
    public var skippedNights: Int
    /// Slots and nights the clock map does not place, and placed slots that overlap another placed slot.
    public var clockSkips: Int

    public init(samples: [HealthSample] = [], skippedGroups: Set<HealthGroup> = [], keepIDs: Set<String> = [],
                skippedSlots: Int = 0, skippedNights: Int = 0, clockSkips: Int = 0) {
        self.samples = samples
        self.skippedGroups = skippedGroups
        self.keepIDs = keepIDs
        self.skippedSlots = skippedSlots
        self.skippedNights = skippedNights
        self.clockSkips = clockSkips
    }

    mutating func add(_ other: HealthWanted) {
        samples += other.samples
        skippedGroups.formUnion(other.skippedGroups)
        keepIDs.formUnion(other.keepIDs)
        skippedSlots += other.skippedSlots
        skippedNights += other.skippedNights
        clockSkips += other.clockSkips
    }
}

public enum HealthMapping {
    /// How many days the export covers, today included.
    public static let windowDays = 30
    /// A slot or night is wanted only when its real end is at most this many seconds after now.
    public static let futureToleranceSeconds: Int64 = 300
    /// The length of one steps slot.
    public static let slotSeconds: Int64 = 900
    /// The largest step count one slot can hold (u16).
    public static let maxSlotSteps = 65_535

    /// `today` and the 29 days before it (fewer only near 0001-01-01).
    public static func window(today: RingDay) -> ClosedRange<RingDay> {
        (today.adding(days: -(windowDays - 1)) ?? today)...today
    }

    /// One sample per stored slot: from the slot's wall start placed by `map`, for 900 seconds, with the
    /// stored value as its steps.
    ///
    /// - A value of 0, below 0, not whole or above 65535 is not wanted, and counted in `skippedSlots`.
    /// - A slot the map does not place is kept (`keepIDs`) and counted in `skippedSlots` and `clockSkips`.
    /// - Placed slots that overlap each other in real time are all kept and counted the same way.
    /// - A slot whose real end is more than `futureToleranceSeconds` after `now` is kept and not counted.
    /// Steps samples carry no time zone.
    public static func stepSamples(_ steps: [SeriesPoint], map: RingClockMap, now: Int64) -> HealthWanted {
        var out = HealthWanted()
        var placed: [HealthSample] = []
        for point in steps {
            let v = point.value
            guard v.isFinite, v.rounded() == v, v >= 1, v <= Double(maxSlotSteps) else {
                out.skippedSlots += 1
                continue
            }
            let id = HealthIDs.steps(slot: point.ts)
            guard case .placed(let offset) = map.placeSlot(start: point.ts, minutes: 15) else {
                out.keepIDs.insert(id)
                out.skippedSlots += 1
                out.clockSkips += 1
                continue
            }
            let start = point.ts.timegm - Int64(offset)
            placed.append(HealthSample(syncID: id, kind: .steps, day: point.ts.ringDay, start: start,
                                       end: start + slotSeconds, steps: Int(v)))
        }
        // The safety net: placed slots that overlap in real time are all left out.
        let order = placed.indices.sorted { (placed[$0].start, $0) < (placed[$1].start, $1) }
        var overlapping = Set<Int>()
        for (k, i) in order.enumerated() {
            for j in order[(k + 1)...] {
                guard placed[j].start < placed[i].end else { break }
                overlapping.insert(i)
                overlapping.insert(j)
            }
        }
        for (i, sample) in placed.enumerated() {
            if overlapping.contains(i) {
                out.keepIDs.insert(sample.syncID)
                out.skippedSlots += 1
                out.clockSkips += 1
            } else if sample.end > now + futureToleranceSeconds {
                out.keepIDs.insert(sample.syncID)
            } else {
                out.samples.append(sample)
            }
        }
        return out
    }

    /// The samples of one night: one per written stage, from its stored start for its minutes, and one in
    /// bed from the night's start to the later of its stored end and the last written stage's end. All placed
    /// with the one offset `map.placeNight` gives for that span.
    ///
    /// - Written stages: light (core), deep, rem (REM) and awake with at least 1 minute. Other stage codes
    ///   and stages of fewer than 1 minute are not written. Stages are not clipped to the night.
    /// - Places: the written stages in time order get places 000, 001, ... in their identifiers.
    /// - No written stage: nothing is wanted for the night.
    /// - The whole group is left as it is (`skippedGroups`) when written stages overlap, when there are
    ///   more than `HealthIDs.maxStages` of them, or when the map does not place the night (each counted
    ///   in `skippedNights`; the last also in `clockSkips`), and when the real in-bed end is more than
    ///   `futureToleranceSeconds` after `now` (not counted).
    /// - Time zone: when `zone`'s offset at the night's real start equals the offset used, every sample of
    ///   the night carries `zone.identifier`; otherwise none does.
    public static func sleepSamples(_ night: SleepSession, wakeDay: RingDay, map: RingClockMap,
                                    now: Int64, zone: any ZoneRules) -> HealthWanted {
        let group = HealthGroup(kind: .sleep, day: wakeDay)
        var out = HealthWanted()
        // Stored stages carry their start; a missing one follows the previous stage.
        var cursor = night.start
        var written: [(start: WallMinute, minutes: Int, value: HealthSleepValue)] = []
        for stage in night.stages {
            let start = stage.start ?? cursor
            cursor = start.adding(minutes: stage.minutes) ?? start
            guard stage.minutes >= 1, let value = sleepValue(stage.stage) else { continue }
            written.append((start, stage.minutes, value))
        }
        guard !written.isEmpty else { return out }
        let ordered = written.enumerated()
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }
            .map(\.element)
        var inBedEnd = night.end
        for (k, stage) in ordered.enumerated() {
            let end = WallMinute(minutesSince1970: stage.start.minutesSince1970 + stage.minutes) ?? stage.start
            if k + 1 < ordered.count, ordered[k + 1].start < end {
                out.skippedGroups.insert(group)
                out.skippedNights += 1
                return out
            }
            inBedEnd = max(inBedEnd, end)
        }
        guard ordered.count <= HealthIDs.maxStages else {
            out.skippedGroups.insert(group)
            out.skippedNights += 1
            return out
        }
        guard case .placed(let offset) = map.placeNight(start: night.start, end: inBedEnd) else {
            out.skippedGroups.insert(group)
            out.skippedNights += 1
            out.clockSkips += 1
            return out
        }
        let o = Int64(offset)
        let bedStart = night.start.timegm - o
        let bedEnd = inBedEnd.timegm - o
        guard bedEnd <= now + futureToleranceSeconds else {
            out.skippedGroups.insert(group)
            return out
        }
        let zoneID = zone.secondsFromGMT(atUnix: bedStart) == offset ? zone.identifier : nil
        out.samples.append(HealthSample(syncID: HealthIDs.bed(wakeDay: wakeDay), kind: .sleep, day: wakeDay,
                                        start: bedStart, end: bedEnd, sleep: .inBed, timeZoneID: zoneID))
        for (place, stage) in ordered.enumerated() {
            let start = stage.start.timegm - o
            out.samples.append(HealthSample(syncID: HealthIDs.stage(wakeDay: wakeDay, place: place), kind: .sleep,
                                            day: wakeDay, start: start, end: start + Int64(stage.minutes) * 60,
                                            sleep: stage.value, timeZoneID: zoneID))
        }
        return out
    }

    /// Everything wanted for `kinds`: the steps slots whose ring day is in `rows.window` (in the order of
    /// `rows.steps`), then the night of each wake day in the window (by wake day). Rows outside the window
    /// are left out.
    public static func wanted(_ rows: HealthSourceRows, kinds: Set<HealthKind>, map: RingClockMap,
                              now: Int64, zone: any ZoneRules) -> HealthWanted {
        var out = HealthWanted()
        if kinds.contains(.steps) {
            out.add(stepSamples(rows.steps.filter { rows.window.contains($0.ts.ringDay) }, map: map, now: now))
        }
        if kinds.contains(.sleep) {
            for (day, night) in rows.nights.sorted(by: { $0.key < $1.key }) where rows.window.contains(day) {
                out.add(sleepSamples(night, wakeDay: day, map: map, now: now, zone: zone))
            }
        }
        return out
    }

    /// The written value of a stored stage name, or nil for a stage that is not written.
    static func sleepValue(_ stage: String) -> HealthSleepValue? {
        switch stage {
        case "light": return .core
        case "deep": return .deep
        case "rem": return .rem
        case "awake": return .awake
        default: return nil
        }
    }
}
