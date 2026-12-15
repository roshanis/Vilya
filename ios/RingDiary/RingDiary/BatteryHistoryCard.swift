import Accessibility
import Charts
import RingDiaryCore
import RingKit
import SwiftUI


// MARK: - Battery

/// The Ring tab's battery history: the level line, the Nights list, and the drain dots behind "Drain
/// details".
struct BatteryHistory: View {
    let battery: BatteryPage
    @ScaledMetric(relativeTo: .body) var levelHeight: CGFloat = 110
    @ScaledMetric(relativeTo: .body) var drainHeight: CGFloat = 110
    @State var showDrain = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xxl) {
            if !battery.levels.isEmpty {
                Module(title: "Level", value: battery.levels.last.map { "latest " + DashboardWording.number($0.value, decimals: 0) + "%" },
                       ink: Metric.batteryInk, info: .battery) {
                    levelChart
                }
            }
            if !battery.nights.isEmpty {
                nightsList
            }
            if !battery.drain.isEmpty {
                DisclosureGroup(isExpanded: $showDrain) {
                    Module(title: "Drain",
                           value: battery.rate.map { "recent " + DashboardWording.number($0, decimals: 1) + " %/h" },
                           ink: Metric.batteryInk) {
                        drainChart
                    }
                    .padding(.top, Space.m)
                } label: {
                    Text("Drain details").font(DashFont.body).foregroundStyle(Ink.primary)
                }
                .tint(Ink.secondary)
            }
        }
    }

    private var levelChart: some View {
        let points = battery.levels.map { LinePoint(id: $0.id, x: $0.time, y: $0.value, segment: 0) }
        return VStack(alignment: .leading, spacing: Space.s) {
            Chart {
                ForEach(battery.levels) { p in
                    AreaMark(x: .value("Time", p.time), yStart: .value("Floor", 0.0), yEnd: .value("Level", p.value))
                        .foregroundStyle(LinearGradient(colors: [Metric.battery.opacity(0.22), Metric.battery.opacity(0)],
                                                        startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.linear)
                }
                DashLine(points: points, color: Metric.battery, interpolation: .linear)
            }
            .chartYScale(domain: 0...100)
            .chartXScale(domain: battery.span)
            .chartXAxis { batteryAxis(battery.span) }
            .chartYAxis { dashYAxis([0, 50, 100]) { DashboardWording.number($0, decimals: 0) + "%" } }
            .frame(height: levelHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Battery level over the last 30 days")
            .accessibilityValue(DashboardWording.rangeSummary(battery.levels.map(\.value), unit: "%"))
            ChartCaption(DashboardWording.Caption.batteryLevel)
        }
    }

    private var drainChart: some View {
        let top = max(2, (battery.drain.map(\.value).max() ?? 0).rounded(.up))
        let hi = (top / 2).rounded(.up) * 2
        return VStack(alignment: .leading, spacing: Space.s) {
            Chart {
                // One dot per stretch between two readings, on the level chart's time axis: bars an hour wide
                // would be hairlines across 30 days.
                ForEach(battery.drain) { p in
                    PointMark(x: .value("Time", p.time), y: .value("% per hour", p.value))
                        .foregroundStyle(Metric.battery.opacity(0.5))
                        .symbolSize(12)
                }
                if let rate = battery.rate {
                    RuleMark(y: .value("Recent", rate))
                        .foregroundStyle(Metric.batteryInk)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .chartYScale(domain: 0...hi)
            .chartXScale(domain: battery.span)
            .chartXAxis { batteryAxis(battery.span) }
            .chartYAxis { dashYAxis(threeTicks(0...hi)) { DashboardWording.number($0, decimals: 1) } }
            .frame(height: drainHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Battery drain")
            .accessibilityValue(DashboardWording.rangeSummary(battery.drain.map(\.value), unit: "% per hour", decimals: 1))
            ChartCaption(DashboardWording.Caption.batteryDrain)
        }
    }

    /// The battery used each recent night, newest first. A list, not a chart: its title is a heading
    /// VoiceOver reads (Module and ChartTitle hide theirs, because a chart summary speaks it).
    private var nightsList: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Nights")
                .font(DashFont.moduleTitle)
                .foregroundStyle(Ink.primary)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(battery.nights.enumerated()), id: \.element.id) { k, night in
                    if k > 0 { Hairline() }
                    BatteryNightRow(night: night)
                }
            }
            ChartCaption(DashboardWording.Caption.batteryNights)
        }
    }
}

/// One night of the battery history's Nights list: the day over the two clock times on the left, and
/// the % per hour (or why there is none) over the two levels on the right. At accessibility sizes the
/// right half moves under the left, as VitalRow moves its value under its name. VoiceOver reads the
/// row as one sentence.
struct BatteryNightRow: View {
    let night: BatteryNightItem
    @Environment(\.dynamicTypeSize) var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Space.xs) {
                    dayAndTimes
                    result(alignment: .leading)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                    dayAndTimes
                        .frame(maxWidth: .infinity, alignment: .leading)
                    result(alignment: .trailing)
                        .layoutPriority(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Space.s)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(BatteryWording.nightSpoken(day: DashboardWording.longDay(night.id),
                                                       start: WallClock.clock(night.start),
                                                       end: WallClock.clock(night.end),
                                                       startPercent: night.startPercent, endPercent: night.endPercent,
                                                       rate: night.rate, reason: night.reason))
    }

    /// "Tue 17 Nov" over "22:41 → 07:35".
    private var dayAndTimes: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(DashboardWording.longDay(night.id))
                .font(DashFont.body)
                .foregroundStyle(Ink.primary)
            Text(DashboardWording.sleepWindow(start: night.start, end: night.end) ?? "")
                .font(DashFont.caption)
                .foregroundStyle(Ink.secondary)
        }
    }

    /// "4.2 %/h" (or "On the charger") over "92% → 55%". A rate is in the primary ink and a reason in
    /// the secondary one, as a missing number is everywhere else (the battery's own ink is the same
    /// grey as the secondary ink in dark mode, so it could not tell the two apart). Beside the day it
    /// is kept on one line; under it, at accessibility sizes, a reason may wrap between words rather
    /// than be cut short on a narrow phone (as VitalRow's "No reading").
    private func result(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(BatteryWording.nightResult(rate: night.rate, reason: night.reason))
                .font(DashFont.moduleValue)
                .foregroundStyle(night.rate == nil ? Ink.secondary : Ink.primary)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: typeSize.isAccessibilitySize)
            Text(BatteryWording.nightLevels(start: night.startPercent, end: night.endPercent))
                .font(DashFont.caption)
                .foregroundStyle(Ink.secondary)
        }
    }
}

/// The battery charts' time axis: a label a week, as the ring's calendar day, counted back from the
/// last reading's day, each centred under its line. The last day itself gets no label: it sits at the
/// chart's right edge, next to the level labels, where it would be cut off ("N…"). Nor does a week
/// within 2 days of the first reading: its centred label would hang off the left edge.
func batteryAxis(_ span: ClosedRange<Date>) -> some AxisContent {
    AxisMarks(values: weeksBefore(span).filter { $0.timeIntervalSince(span.lowerBound) > 2 * 86_400 }) { value in
        AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            .foregroundStyle(Surface.hairline)
        AxisValueLabel(centered: false, anchor: .top) {
            if let date = value.as(Date.self) {
                Text(date, format: DashboardDates.dayMonth).font(DashFont.axis).foregroundStyle(Ink.secondary)
            }
        }
    }
}

/// Midnights 7, 14, 21… days before the last day of `span`, oldest first, within `span`.
func weeksBefore(_ span: ClosedRange<Date>) -> [Date] {
    let cal = DashboardDates.calendar
    let last = cal.startOfDay(for: span.upperBound)
    var out: [Date] = []
    var k = 1
    while let d = cal.date(byAdding: .day, value: -7 * k, to: last), d >= span.lowerBound {
        out.insert(d, at: 0)
        k += 1
    }
    return out
}

extension String {
    /// "very low" -> "Very low"; "76%" stays.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
