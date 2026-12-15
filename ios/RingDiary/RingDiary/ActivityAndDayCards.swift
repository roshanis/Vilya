import Accessibility
import Charts
import RingDiaryCore
import RingKit
import SwiftUI


// MARK: - Activity

struct ActivityCard: View {
    let page: DayPage
    var isToday = false
    /// When today's steps were last read from the ring, already checked by the caller
    /// (`TodayView.todaysStepsReadAt`, `DashboardWording.stepsAsOfShown`): set only on today's card, for a
    /// read made today. The steps then say "As of 07:42" and the steps chart shades the hours since then
    /// as not synced yet, so they never look like hours without steps.
    var stepsReadAt: Date? = nil
    @AppStorage(UnitSystem.storageKey) private var unitSystemRaw = UnitSystem.metric.rawValue
    @AppStorage(DisplayPreferences.hideCaloriesKey) private var hideCalories = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) var chartHeight: CGFloat = 120

    /// `stepsReadAt`, on today's card only.
    private var asOf: Date? { isToday ? stepsReadAt : nil }

    /// "As of 07:42", 24-hour like every other time in the app: the steps are what the ring had counted then.
    private func asOfLine(_ read: Date) -> some View {
        Text(DashboardWording.stepsAsOf(RingWording.hourMinute(read)))
            .font(.footnote).foregroundStyle(Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        DashCard(title: "Activity") {
            if let steps = page.steps {
                let target = dailyTarget
                VStack(alignment: .leading, spacing: Space.s) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(Wording.steps(steps) ?? "0").font(DashFont.statNumber).foregroundStyle(Ink.primary)
                            .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)   // "10,000" never wraps
                            .contentTransition(.numericText())
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: steps)
                        Text("of \(Wording.steps(DashboardWording.stepGoal) ?? "10,000") steps")
                            .font(DashFont.body).foregroundStyle(Ink.secondary)
                    }
                    PercentBar(value: min(steps * 100 / DashboardWording.stepGoal, 100), color: Metric.activity, height: 8)
                    Text(UnitFormatting.activityDetails(distanceM: page.distanceM, kcal: page.kcal,
                                                        activeHours: page.activeHours,
                                                        system: UnitSystem.from(raw: unitSystemRaw),
                                                        hideCalories: hideCalories))
                        .font(.footnote).foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let pace = stepPace {
                        Text(pace.summaryLine)
                            .font(.footnote).foregroundStyle(Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(cardioOrTargetLine(target: target))
                        .font(.footnote).foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let asOf { asOfLine(asOf) }
                }
                .accessibilityElement(children: .combine)
                if let hourly = page.hourly {
                    Module(title: "Steps per hour", value: DashboardWording.busiestTitle(hourly),
                           ink: Metric.activityInk, info: .stepsCalories) {
                        stepsChart(hourly)
                    }
                }
            } else {
                EmptyState("No step data for this day.", symbol: "figure.walk")
                // Today before the first steps: the time of the read, so "nothing counted yet" never looks
                // like "not synced".
                if let asOf { asOfLine(asOf) }
            }
        }
    }

    /// Today's steps against the same hours of the 14 days before (`StepPaceComparison`), through the last
    /// whole hour before the steps were read, so a morning read is never compared with a whole afternoon.
    /// Nil before 07:00's read, after 22:00, or with fewer than 3 days to compare with.
    private var stepPace: StepPaceSummary? {
        guard isToday, let hourly = page.hourly, let history = page.stepHistory, let read = stepsReadAt,
              let readAt = WallMinute(instant: read, timeZone: .current), readAt.ringDay.iso == page.iso
        else { return nil }
        let throughHour = readAt.hour - 1
        return StepPaceComparison.compute(todayISO: page.iso, todayHourly: hourly, throughHour: throughHour,
                                          history: history)
    }

    /// Daily step and load target aligned with Readiness, normal-range flags, body signals (D9), and early-warning drift (S12).
    private var dailyTarget: DynamicDailyTarget {
        DynamicDailyTarget.forDay(
            readiness: page.readiness.score,
            flagged: page.bodySignals || !page.readiness.flagged.isEmpty,
            earlyWarning: page.drift != nil
        )
    }

    /// Cardio load (when 5-minute logging is present) or observed cadence notice plus the daily target.
    private func cardioOrTargetLine(target: DynamicDailyTarget) -> String {
        guard !page.dayHR.isEmpty else {
            return CardioStrainWording.targetOnlyLine(target: target)
        }
        let rhr = page.vitals.first { $0.kind == .restingHR }?.mean
            ?? page.vitals.first { $0.kind == .restingHR }?.value
            ?? 60.0
        let samples = page.dayHR.map { p -> CardioHRSample in
            let c = DashboardDates.calendar.dateComponents([.hour, .minute], from: p.time)
            return CardioHRSample(minuteOfDay: (c.hour ?? 0) * 60 + (c.minute ?? 0), bpm: p.value)
        }
        let strain = CardioStrain.compute(samples: samples, restingHR: rhr)
        return CardioStrainWording.summaryLine(strain: strain, target: target)
    }

    /// The hour of the day now on the ring's wall clock, for the "now" line on today's chart.
    private var nowHour: Double { DashboardDates.nowHour() }

    private func stepsChart(_ hourly: [Int]) -> some View {
        let top = Double(hourly.max() ?? 0)
        let hi = max(1000, (top / 1000).rounded(.up) * 1000)
        // Only hours with steps get a column, from 0 up to the hour's steps. An hour with none (or one
        // that hasn't happened yet) stays empty, so the space right of "now" reads as "not yet".
        let walked = hourly.indices.filter { hourly[$0] > 0 }
        // Today: from the last read of the steps to now, lightly shaded, so hours the ring has not handed
        // over yet never look like hours without steps.
        let now = nowHour
        var unsynced: ClosedRange<Double>? = nil
        var spoken = DashboardWording.busiestHour(hourly)
        if let read = asOf,
           let span = DashboardWording.unsyncedSpan(readHour: DashboardDates.nowHour(read), nowHour: now) {
            unsynced = span
            spoken += ". " + DashboardWording.notSyncedSince(RingWording.hourMinute(read))
        }
        return VStack(alignment: .leading, spacing: Space.s) {
            Chart {
                if let span = unsynced {
                    RectangleMark(xStart: .value("Hour", span.lowerBound), xEnd: .value("Hour", span.upperBound),
                                  yStart: .value("Steps", 0.0), yEnd: .value("Steps", hi))
                        .foregroundStyle(Surface.band)
                    // Named in the caption below; VoiceOver reads it in the chart's value (`spoken`), as
                    // the chart is one element.
                }
                ForEach(walked, id: \.self) { h in
                    RectangleMark(xStart: .value("Hour", Double(h) + 0.15), xEnd: .value("Hour", Double(h) + 0.85),
                                  yStart: .value("Steps", 0.0), yEnd: .value("Steps", Double(hourly[h])))
                        .foregroundStyle(Metric.activity)
                        .cornerRadius(3)
                }
                if isToday {
                    RuleMark(x: .value("Now", now))
                        .foregroundStyle(Ink.secondary.opacity(0.4))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                        // Kept inside the chart's frame, so it never runs into the module's title above.
                        .annotation(position: .top, alignment: .center, spacing: 2,
                                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            Text("now").font(DashFont.axis).foregroundStyle(Ink.secondary)
                        }
                }
            }
            .chartXScale(domain: 0.0...24.0)
            .chartYScale(domain: 0...hi)
            .chartXAxis {
                AxisMarks(values: [0.0, 6.0, 12.0, 18.0]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        .foregroundStyle(Surface.hairline)
                    AxisValueLabel(centered: false, anchor: .top) {
                        if let h = value.as(Double.self) {
                            Text(String(format: "%02d:00", Int(h))).font(DashFont.axis).foregroundStyle(Ink.secondary)
                        }
                    }
                }
            }
            .chartYAxis { dashYAxis(threeTicks(0...hi)) { Wording.steps(Int($0)) ?? "0" } }
            .frame(height: chartHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Steps per hour")
            .accessibilityValue(spoken)
            ChartCaption(unsynced == nil ? DashboardWording.Caption.stepsPerHour : DashboardWording.stepsPerHourShaded)
        }
    }
}

// MARK: - Through the day

/// Stress, HRV and skin temperature through the chosen day: three modules on one 24-hour axis. One
/// crosshair runs across all three while a finger moves on any of them.
struct ThroughTheDayCard: View {
    let page: DayPage
    /// Called while the crosshair moves, so the day swipe can ignore that drag.
    var onScrub: () -> Void = {}
    @AppStorage(DisplayPreferences.hideStressKey) private var hideStress = false
    @AppStorage(UnitSystem.storageKey) private var unitSystemRaw = UnitSystem.metric.rawValue
    @State var scrub: Date? = nil

    private var unitSystem: UnitSystem { UnitSystem.from(raw: unitSystemRaw) }

    private var tempPoints: [ChartPoint] {
        guard unitSystem == .imperial else { return page.temp }
        return page.temp.map { p in
            ChartPoint(id: p.id, time: p.time,
                       value: UnitFormatting.temperatureValue(celsius: p.value, system: .imperial),
                       iso: p.iso, segment: p.segment)
        }
    }

    var body: some View {
        let shownStress = hideStress ? [] : page.stress
        let temps = tempPoints
        DashCard(title: "Through the day") {
            if shownStress.isEmpty && page.hrv.isEmpty && temps.isEmpty {
                EmptyState("No daytime readings for this day.")
            } else {
                if !hideStress {
                    SeriesChart(title: "Stress", points: page.stress, unit: "", decimals: 0, color: Metric.stress,
                                ink: Metric.stressInk, start: page.windowStart, end: page.windowEnd,
                                domain: 0...100, caption: DashboardWording.Caption.stress, scrub: $scrub,
                                haptics: true, info: .stress)
                }
                SeriesChart(title: "HRV", points: page.hrv, unit: "ms", decimals: 0, color: Metric.hrv,
                            ink: Metric.hrvInk, start: page.windowStart, end: page.windowEnd,
                            domain: niceDomain(page.hrv.map(\.value), minSpan: 20, step: 10),
                            caption: DashboardWording.Caption.hrv, scrub: $scrub, info: .hrv)
                SeriesChart(title: "Skin temperature", points: temps,
                            unit: UnitFormatting.temperatureUnit(system: unitSystem), decimals: 1,
                            color: Metric.temperature, ink: Metric.temperatureInk, start: page.windowStart,
                            end: page.windowEnd,
                            // 2 °C (or 4 °F) tall: a normal night's few tenths stay a gentle line, not a zigzag.
                            domain: niceDomain(temps.map(\.value), minSpan: unitSystem == .imperial ? 4.0 : 2.0, step: 1.0),
                            caption: DashboardWording.Caption.temperature, scrub: $scrub,
                            info: .skinTemperature)
            }
        }
        .onChange(of: scrub) { _, new in
            if new != nil { onScrub() }
        }
        .onChange(of: page.iso) { _, _ in scrub = nil }
    }
}
