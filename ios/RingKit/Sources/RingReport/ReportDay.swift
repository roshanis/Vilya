// RingReport: one day of a report, taken from the numbers the app already shows for that day.
// Source of truth: RingScores.DayMetrics (store.day_metrics on the Mac) and docs/ACCURACY.md.
import RingScores
import RingTime

/// One night's sleep record as the report shows it: start to end, including time awake inside it.
public struct ReportNight: Equatable, Sendable {
    public let start: WallMinute
    public let end: WallMinute

    public init(start: WallMinute, end: WallMinute) {
        self.start = start
        self.end = end
    }

    public var minutes: Int { end.minutes(since: start) }

    /// The morning note's rule (docs/ACCURACY.md, "A valid night"): a sleep record of 3 to 16 hours.
    public static let validMinutes = (3 * 60)...(16 * 60)
}

/// One calendar day of the report. Nil means no reading that day (never zero). Night values belong to
/// the night that ended on this day, as everywhere in the app.
public struct ReportDay: Equatable, Sendable {
    public let date: RingDay
    /// The night that ended on this day, when it is a valid night (3 to 16 hours).
    public let night: ReportNight?
    /// Lowest heart-rate reading in the night, in beats per minute.
    public let restingHR: Double?
    /// Mean of the ring's HRV values in the night, in milliseconds.
    public let hrv: Double?
    /// Mean of the ring's SpO2 values in the night, in percent.
    public let spo2: Double?
    /// Mean of the ring's skin temperature values in the night, in degrees Celsius.
    public let skinTempC: Double?
    /// The day's steps, midnight to midnight.
    public let steps: Int?

    public init(date: RingDay, night: ReportNight? = nil, restingHR: Double? = nil, hrv: Double? = nil,
                spo2: Double? = nil, skinTempC: Double? = nil, steps: Int? = nil) {
        self.date = date
        self.night = night
        self.restingHR = restingHR
        self.hrv = hrv
        self.spo2 = spo2
        self.skinTempC = skinTempC
        self.steps = steps
    }

    /// The report's day from the app's day metrics. A night outside 3 to 16 hours is left out; the
    /// night readings stay, because they are read over the ring's night either way.
    public init(_ m: DayMetrics) {
        var night: ReportNight?
        if let sleep = m.sleep, ReportNight.validMinutes.contains(sleep.lengthMinutes) {
            night = ReportNight(start: sleep.start, end: sleep.end)
        }
        self.init(date: m.date, night: night, restingHR: m.restingHR, hrv: m.hrvNight, spo2: m.spo2Night,
                  skinTempC: m.tempNight, steps: m.steps)
    }

    /// The value of one measure on this day, in the measure's own unit (sleep in minutes).
    public func value(_ metric: ReportMetric) -> Double? {
        switch metric {
        case .sleep: return night.map { Double($0.minutes) }
        case .restingHR: return restingHR
        case .hrv: return hrv
        case .spo2: return spo2
        case .skinTemp: return skinTempC
        case .steps: return steps.map(Double.init)
        }
    }

    /// Whether the day has any reading the report uses.
    public var hasData: Bool { ReportMetric.allCases.contains { value($0) != nil } }
}
