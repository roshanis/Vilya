// RingScores: the inputs for one day, as store.day_metrics builds them on the Mac.
// Source of truth: store.py (day_metrics, sleep_for_day, series) and docs/SCORES.md "Inputs for one day".
import RingTime

/// One sleep stage of a night: when it started, the stage name the decoder gave ("light", "deep",
/// "rem", "awake" or another code) and its length in minutes.
public struct SleepStage: Equatable, Sendable {
    public var start: WallMinute
    public var stage: String
    public var minutes: Int

    public init(start: WallMinute, stage: String, minutes: Int) {
        self.start = start
        self.stage = stage
        self.minutes = minutes
    }
}

/// One night's sleep record: `store.sleep_for_day`, the longest record that ended on a day, with
/// its stages in time order.
public struct SleepRecord: Equatable, Sendable {
    public var start: WallMinute
    public var end: WallMinute
    public var stages: [SleepStage]

    public init(start: WallMinute, end: WallMinute, stages: [SleepStage]) {
        self.start = start
        self.end = end
        self.stages = stages
    }

    /// Whole minutes from start to end (Python: `(end - start).total_seconds() // 60`).
    public var lengthMinutes: Int { end.minutes(since: start) }
}

/// One stored reading: `samples(kind, ts, value)`.
public struct Sample: Equatable, Sendable {
    public var time: WallMinute
    public var value: Double

    public init(time: WallMinute, value: Double) {
        self.time = time
        self.value = value
    }
}

/// `store.series(kind, start, end)`: the readings of one kind with start ≤ time < end, in time order.
public typealias SeriesReader = (_ kind: String, _ start: WallMinute, _ end: WallMinute) -> [Sample]

/// `store.day_metrics(d)`: what the scores read for one day. Nil means no data (not zero).
public struct DayMetrics: Equatable, Sendable {
    public var date: RingDay
    /// Sum of the day's 15-minute step slots.
    public var steps: Int?
    public var distanceM: Int?
    /// Clock hours with at least 250 steps.
    public var activeHours: Int?
    /// Median of the lowest 3 valid heart-rate readings in the night (protects against a single low spike).
    public var restingHR: Double?
    public var hrvNight: Double?
    public var tempNight: Double?
    public var spo2Night: Double?
    public var stressDay: Double?
    /// The night that ended on this day (`store.sleep_for_day`).
    public var sleep: SleepRecord?

    public init(date: RingDay, steps: Int? = nil, distanceM: Int? = nil, activeHours: Int? = nil,
                restingHR: Double? = nil, hrvNight: Double? = nil, tempNight: Double? = nil,
                spo2Night: Double? = nil, stressDay: Double? = nil, sleep: SleepRecord? = nil) {
        self.date = date
        self.steps = steps
        self.distanceM = distanceM
        self.activeHours = activeHours
        self.restingHR = restingHR
        self.hrvNight = hrvNight
        self.tempNight = tempNight
        self.spo2Night = spo2Night
        self.stressDay = stressDay
        self.sleep = sleep
    }

    /// `store._robust_resting_hr`: median of the lowest 3 valid (> 0) overnight heart-rate readings,
    /// falling back to the mean of 2 or the sole reading when fewer exist.
    public static func robustRestingHR(_ values: [Double]) -> Double? {
        let valid = values.filter { $0.isFinite && $0 > 0 }.sorted()
        guard !valid.isEmpty else { return nil }
        if valid.count >= 3 { return valid[1] }
        if valid.count == 2 { return (valid[0] + valid[1]) / 2.0 }
        return valid[0]
    }

    /// `store.day_metrics(db, day)`: the night is the sleep record's start to end, or 00:00 to 07:00
    /// of the day when there is none; steps, distance and stress use the whole day.
    public static func compute(day: RingDay, sleep: SleepRecord?, series: SeriesReader) -> DayMetrics {
        let day0 = day.midnight
        guard let day1 = day0.adding(days: 1), let seven = day0.adding(minutes: 7 * 60) else {
            return DayMetrics(date: day, sleep: sleep)
        }
        let n0 = sleep?.start ?? day0
        let n1 = sleep?.end ?? seven
        let steps = series("steps", day0, day1)
        // per_hour[t.hour] = per_hour.get(t.hour, 0) + v: plain additions in reading order
        var perHour: [Int: Double] = [:]
        for s in steps { perHour[s.time.hour] = (perHour[s.time.hour] ?? 0) + s.value }
        let nightHR = series("hr", n0, n1).map(\.value)
        // Night averages use only real readings above 0 (promise S6): a 0 or not-a-number sample is missing.
        let dist = series("distance", day0, day1).map(\.value)
        return DayMetrics(
            date: day,
            steps: steps.isEmpty ? nil : ScoreMath.toInt(ScoreMath.sum(steps.map(\.value))),
            distanceM: dist.isEmpty ? nil : ScoreMath.toInt(ScoreMath.sum(dist)),
            activeHours: steps.isEmpty ? nil : perHour.values.filter { $0 >= 250 }.count,
            restingHR: robustRestingHR(nightHR),
            hrvNight: ScoreMath.mean(series("hrv", n0, n1).map(\.value).filter { Scores.bodyValue($0) != nil }),
            tempNight: ScoreMath.mean(series("temp", n0, n1).map(\.value).filter { Scores.bodyValue($0) != nil }),
            spo2Night: ScoreMath.mean(series("spo2", n0, n1).map(\.value).filter { Scores.bodyValue($0) != nil }),
            stressDay: ScoreMath.mean(series("stress", day0, day1).map(\.value)),
            sleep: sleep)
    }
}

extension SleepRecord {
    /// `store.sleep_for_day`: of the records that ended on `day`, the longest (the first of equals).
    public static func longest(endingOn day: RingDay, in records: [SleepRecord]) -> SleepRecord? {
        var best: SleepRecord?
        for r in records where r.end.ringDay == day {
            if best == nil || r.lengthMinutes > best!.lengthMinutes { best = r }
        }
        return best
    }
}
