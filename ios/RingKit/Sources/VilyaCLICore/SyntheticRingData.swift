// VilyaCLICore: deterministic synthetic ring history generator for demo mode, CLI testing,
// Simulator screenshots, and macOS companion preview. Synthetic data only — never real readings.
import Foundation
import RingKit
import RingProtocol
import RingStore
import RingTime

public enum SyntheticRingData {
    /// Generates `days` of deterministic synthetic ring history ending on `endDay` inside `history`.
    /// Populates steps, heart rate, HRV, skin temperature, SpO2, stress, sleep stages, and battery log.
    /// When `includeDrift` is true, the final 3 nights shift upward in RHR/temp and downward in HRV so
    /// the early-warning body drift card can be previewed cleanly.
    public static func populate(_ history: RingHistory,
                                days: Int = 35,
                                endDay: RingDay = RingDay(iso: "2026-12-14")!,
                                includeDrift: Bool = false) throws {
        let count = max(1, min(days, 365))
        let startDay = endDay.adding(days: -(count - 1)) ?? endDay
        let db = history.database

        for idx in 0..<count {
            let day = startDay.adding(days: idx) ?? endDay
            let isDrift = includeDrift && idx >= count - 3
            let wave = Double((idx * 7) % 11 - 5) // deterministic variation -5...5

            // Sleep window: ~23:10 to ~06:50 with realistic light / deep / REM / awake stages
            let prev = day.adding(days: -1) ?? day
            let bedMinuteOffset = (idx % 3) * 10
            let sleepStart = WallMinute(day: prev, hour: 23, minute: 5 + bedMinuteOffset)!
            let light1 = 125 + (idx % 4) * 8
            let deep = 75 + (idx % 3) * 10
            let rem = 85 + (idx % 4) * 6
            let awake = 14 + (idx % 3) * 4
            let light2 = 135 + (idx % 5) * 6
            var cursor = sleepStart
            var stages: [RingStore.SleepStage] = []
            for (name, mins) in [("light", light1), ("deep", deep), ("rem", rem), ("awake", awake), ("light", light2)] {
                stages.append(RingStore.SleepStage(start: cursor, stage: name, minutes: mins))
                cursor = cursor.adding(minutes: mins)!
            }
            _ = try db.upsertSleep([RingStore.SleepSession(start: sleepStart, end: cursor, stages: stages)])

            // Overnight vitals (HR every 15 min, HRV every 30 min, temp every 30 min, SpO2 hourly)
            let baseRHR = isDrift ? 62.0 : (56.0 + wave * 0.35)
            let baseHRV = isDrift ? 39.0 : (52.0 - wave * 0.8)
            let baseTemp = isDrift ? 36.65 : (36.15 + wave * 0.02)

            var hrRows: [SeriesPoint] = []
            var hrvRows: [SeriesPoint] = []
            var tempRows: [SeriesPoint] = []
            var spo2Rows: [SeriesPoint] = []
            var stressRows: [SeriesPoint] = []

            let nightMinutes = cursor.minutes(since: sleepStart)
            var m = 0
            while m < nightMinutes {
                if let t = sleepStart.adding(minutes: m) {
                    let dip = abs(m - nightMinutes / 2) < 90 ? -1.5 : 1.0
                    hrRows.append(SeriesPoint(ts: t, value: (baseRHR + dip + Double((m / 15) % 3) * 0.5).rounded()))
                    if m % 30 == 0 {
                        hrvRows.append(SeriesPoint(ts: t, value: max(18.0, (baseHRV + Double((m / 30) % 4)).rounded())))
                        tempRows.append(SeriesPoint(ts: t, value: (baseTemp * 10).rounded() / 10))
                    }
                    if m % 60 == 0 {
                        spo2Rows.append(SeriesPoint(ts: t, value: Double(97 + ((idx + m / 60) % 3))))
                    }
                }
                m += 15
            }

            // Daytime heart rate, stress, and 15-minute step slots (08:00 to 21:00)
            var stepRows: [StepRow] = []
            for hour in 8..<21 {
                let active = (hour >= 8 && hour <= 10) || (hour >= 12 && hour <= 14) || (hour >= 17 && hour <= 19)
                let baseSteps = active ? (520 + (idx % 5) * 90 + (hour % 3) * 60) : (120 + (idx % 4) * 30)
                if let t0 = WallMinute(day: day, hour: hour, minute: 0),
                   let t30 = WallMinute(day: day, hour: hour, minute: 30) {
                    stepRows.append(StepRow(start: t0, steps: baseSteps, calories: baseSteps * 42, distance: baseSteps * 7 / 10))
                    stepRows.append(StepRow(start: t30, steps: baseSteps / 2, calories: (baseSteps / 2) * 42, distance: (baseSteps / 2) * 7 / 10))
                    hrRows.append(SeriesPoint(ts: t0, value: Double(active ? 78 + (hour % 11) : 66 + (hour % 5))))
                    stressRows.append(SeriesPoint(ts: t0, value: Double(24 + ((idx + hour) % 22))))
                }
            }

            _ = try db.upsertSeries(kind: "hr", rows: hrRows)
            _ = try db.upsertSeries(kind: "hrv", rows: hrvRows)
            _ = try db.upsertSeries(kind: "temp", rows: tempRows)
            _ = try db.upsertSeries(kind: "spo2", rows: spo2Rows)
            _ = try db.upsertSeries(kind: "stress", rows: stressRows)
            _ = try db.upsertSteps(stepRows)

            // Realistic battery cycle (drains ~12%/day, recharges when <= 24%)
            let cycleDay = idx % 6
            let morningPct = max(20, 96 - cycleDay * 13)
            let eveningPct = max(16, morningPct - 5)
            try db.addBattery(ts: WallMinute(day: day, hour: 7, minute: 42)!, percent: morningPct,
                              charging: cycleDay == 0, source: "sync")
            if idx < count - 1 {
                try db.addBattery(ts: WallMinute(day: day, hour: 22, minute: 15)!, percent: eveningPct,
                                  charging: false, source: "sync")
            }
            try db.recordRun(ts: WallMinute(day: day, hour: 7, minute: 42)!, status: "ok",
                             battery: morningPct, notesJSON: "{\"synthetic\":true}")
        }
    }

    /// Creates an in-memory `RingHistory` pre-populated with synthetic sample data.
    public static func inMemory(days: Int = 35,
                                endDay: RingDay = RingDay(iso: "2026-12-14")!,
                                includeDrift: Bool = false) throws -> RingHistory {
        let history = try RingHistory.inMemory()
        try populate(history, days: days, endDay: endDay, includeDrift: includeDrift)
        return history
    }

    /// Writes a new SQLite file pre-populated with synthetic sample data to `path`.
    public static func writeDatabase(toPath path: String,
                                     days: Int = 35,
                                     endDay: RingDay = RingDay(iso: "2026-12-14")!,
                                     includeDrift: Bool = false) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: path) {
            try fm.removeItem(atPath: path)
        }
        let history = try RingHistory(path: path)
        try populate(history, days: days, endDay: endDay, includeDrift: includeDrift)
    }
}
