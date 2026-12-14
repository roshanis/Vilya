import Accessibility
import Charts
import RingDiaryCore
import RingKit
import SwiftUI


// MARK: - Trends

/// The 14-day range of one day, for the trend charts' neutral band.
struct TrendBand: Identifiable {
    var id: String { iso }
    let iso: String
    let label: String
    let low: Double
    let high: Double
}

/// A trend's points, one per day with a value, broken where a day has none.
func trendPoints(_ days: [TrendDay], _ value: (TrendDay) -> Double?) -> [LinePoint<String>] {
    var out: [LinePoint<String>] = []
    var segment = 0
    for (k, d) in days.enumerated() {
        if let v = value(d) {
            out.append(LinePoint(id: k, x: d.label, y: v, segment: segment))
        } else if let last = out.last, last.segment == segment {
            segment += 1
        }
    }
    return out
}

/// How a trend chart's y axis is set: a fixed range with its labels, or the smallest tidy range.
enum TrendScale {
    case fixed(ClosedRange<Double>, ticks: [Double])
    case nice(minSpan: Double, step: Double)

    func resolve(_ values: [Double], bands: [ClosedRange<Double>]) -> (domain: ClosedRange<Double>, ticks: [Double]) {
        switch self {
        case .fixed(let d, let ticks):
            return (d, ticks)
        case .nice(let span, let step):
            let d = niceDomain(values, band: bands, minSpan: span, step: step)
            return (d, threeTicks(d))
        }
    }
}

struct ScoreTrendRow: View {
    let title: String
    let color: Color
    let ink: Color
    let days: [TrendDay]
    let value: (TrendDay) -> Int?
    let showsAxis: Bool
    let inProgress: Bool
    /// The explainer card behind the info button next to the title.
    var info: Explainer? = nil
    @State var scrub: String? = nil
    @ScaledMetric(relativeTo: .body) var rowHeight: CGFloat = 56

    private var points: [LinePoint<String>] { trendPoints(days) { d in value(d).map { Double($0) } } }

    /// This row's own range, never below 0: from a round 10 under its lowest settled score (at most 50)
    /// to just above 100, so a line at 100 doesn't merge with the top gridline. Today's in-progress
    /// Activity is left out: a morning's 7 would flatten the whole row.
    private var domain: ClosedRange<Double> {
        let settled = inProgress ? Array(days.dropLast()) : days
        let lowest = settled.compactMap(value).min().map { Double($0) } ?? 50
        let lo = max(0, min(50, ((lowest - 10) / 10).rounded(.down) * 10))
        return lo...104
    }

    private var titleValue: String? {
        if let scrub {
            let v = days.first { $0.label == scrub }.flatMap(value)
            return scrub + " · " + (v.map(String.init) ?? "no score")
        }
        guard let last = points.last else { return nil }
        let number = DashboardWording.number(last.y, decimals: 0)
        if last.x != days.last?.label { return last.x + " · " + number }   // not today's: say which day
        return number + (inProgress ? " so far" : "")
    }

    var body: some View {
        let pts = points
        let scale = domain
        let open = inProgress && pts.last?.x == days.last?.label
        // Today's partial score is drawn (dashed, hollow dot) only when it falls inside the row's range;
        // otherwise the title alone says "7 so far" and the line ends on yesterday.
        let showTail = open && (pts.last.map { scale.contains($0.y) } ?? false)
        let solid = open ? Array(pts.dropLast()) : pts
        let tail: [LinePoint<String>] = {
            guard showTail, pts.count >= 2, pts[pts.count - 2].segment == pts[pts.count - 1].segment else { return [] }
            return Array(pts.suffix(2))
        }()
        VStack(alignment: .leading, spacing: Space.s) {
            ChartTitle(title: title, value: titleValue, color: ink, info: info)
            if pts.isEmpty {
                Text("No scores in these days.").font(.footnote).foregroundStyle(Ink.secondary)
                    .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
            } else {
                let chart = Chart {
                    DashLine(points: solid, color: color, endDot: !showTail)
                    ForEach(tail) { p in
                        LineMark(x: .value("X", p.x), y: .value("Value", p.y), series: .value("Segment", -1))
                            .foregroundStyle(color)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 3]))
                    }
                    if showTail, let last = pts.last {
                        PointMark(x: .value("X", last.x), y: .value("Value", last.y))
                            .foregroundStyle(color)
                            .symbolSize(64)
                        PointMark(x: .value("X", last.x), y: .value("Value", last.y))
                            .foregroundStyle(Surface.card)
                            .symbolSize(22)
                    }
                    ScrubRule(x: scrub)
                }
                .chartXScale(domain: days.map(\.label))
                .chartYScale(domain: scale)
                .chartYAxis {
                    // Only the bottom is labelled; 100 keeps its gridline but no label, so the row's value
                    // above it never reads as "90 / 100" (the caption says scores are out of 100).
                    dashYAxis([scale.lowerBound]) { DashboardWording.number($0, decimals: 0) }
                    quietGridLine(100)
                }
                .chartXSelection(value: $scrub)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(title) over \(days.count) days")
                .accessibilityValue(DashboardWording.rangeSummary(pts.map(\.y), unit: "")
                    + (open ? ". Today's Activity is still in progress." : ""))
                if showsAxis {
                    chart
                        .chartXAxis { dayAxis(days.map(\.label)) }
                        .frame(height: rowHeight + 18)
                } else {
                    chart
                        .chartXAxis(.hidden)
                        .frame(height: rowHeight)
                }
            }
        }
    }
}

/// The three scores as three small rows in the module pattern (each row's title is its legend).
/// Today's Activity in progress (until its steps were read at or after 21:00) ends in a dashed line and a
/// hollow dot, "so far".
struct ScoresTrendCard: View {
    let days: [TrendDay]
    /// The last day is today and its Activity is still in progress.
    let activityInProgress: Bool

    var body: some View {
        DashCard(title: "Scores") {
            if days.allSatisfy({ $0.readiness == nil && $0.sleep == nil && $0.activity == nil }) {
                EmptyState("No scores in these days.", context: "Scores")
            } else {
                VStack(alignment: .leading, spacing: Space.l) {
                    ScoreTrendRow(title: "Readiness", color: Metric.readiness, ink: Metric.readinessInk, days: days,
                                  value: { $0.readiness }, showsAxis: false, inProgress: false, info: .readiness)
                    ScoreTrendRow(title: "Sleep", color: Metric.sleep, ink: Metric.sleepInk, days: days,
                                  value: { $0.sleep }, showsAxis: false, inProgress: false, info: .sleep)
                    ScoreTrendRow(title: "Activity", color: Metric.activity, ink: Metric.activityInk, days: days,
                                  value: { $0.activity }, showsAxis: true,
                                  inProgress: activityInProgress, info: .activity)
                    ChartCaption(DashboardWording.Caption.scoresTrend)
                }
            }
        }
    }
}

/// One measure over the chosen days, in the module pattern, with the person's usual range as a neutral
/// band where there is one.
struct TrendChart: View {
    let title: String
    let unit: String
    let decimals: Int
    let color: Color
    let ink: Color
    let days: [TrendDay]
    let value: (TrendDay) -> Double?
    let band: (TrendDay) -> ClosedRange<Double>?
    let scale: TrendScale
    let caption: String
    /// The explainer card behind the info button next to the title.
    var info: Explainer? = nil
    @State var scrub: String? = nil
    @ScaledMetric(relativeTo: .body) var chartHeight: CGFloat = 120

    private var unitSuffix: String { unit.isEmpty ? "" : (unit == "%" ? "%" : " " + unit) }

    private func titleValue(_ pts: [LinePoint<String>]) -> String? {
        if let scrub {
            let v = days.first { $0.label == scrub }.flatMap(value)
            return scrub + " · " + (v.map { DashboardWording.number($0, decimals: decimals) + unitSuffix } ?? "no data")
        }
        guard let last = pts.last else { return nil }
        let v = DashboardWording.number(last.y, decimals: decimals) + unitSuffix
        // "latest 39" only when it is the last day shown; otherwise say which day it is ("15 Nov · 39").
        return last.x == days.last?.label ? "latest " + v : last.x + " · " + v
    }

    var body: some View {
        let pts = trendPoints(days, value)
        let bands = days.compactMap { d in
            band(d).map { TrendBand(iso: d.iso, label: d.label, low: $0.lowerBound, high: $0.upperBound) }
        }
        let axis = scale.resolve(pts.map(\.y), bands: bands.map { $0.low...$0.high })
        Module(title: title, value: titleValue(pts), ink: ink, info: info) {
            if pts.isEmpty {
                EmptyState("No data in these days.", context: title)
            } else {
                Chart {
                    ForEach(bands) { b in
                        AreaMark(x: .value("Day", b.label), yStart: .value("Low", b.low), yEnd: .value("High", b.high))
                            .foregroundStyle(Surface.band)
                            .interpolationMethod(.linear)
                    }
                    DashLine(points: pts, color: color)
                    ScrubRule(x: scrub)
                }
                .chartXScale(domain: days.map(\.label))
                .chartYScale(domain: axis.domain)
                .chartXAxis { dayAxis(days.map(\.label)) }
                .chartYAxis { dashYAxis(axis.ticks) { DashboardWording.number($0, decimals: decimals) } }
                .chartXSelection(value: $scrub)
                .frame(height: chartHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(title) over \(days.count) days")
                .accessibilityValue(DashboardWording.rangeSummary(pts.map(\.y), unit: unit, decimals: decimals))
            }
            ChartCaption(caption)
        }
    }
}

/// Steps per day, against the dashed 10,000 goal (labelled on the axis). Today's bar, until its steps
/// were read at or after 21:00, is faded and called "so far", the same rule as today's Activity score.
struct StepsTrend: View {
    let days: [TrendDay]
    var inProgress = false
    @Environment(\.colorScheme) var colorScheme
    @State var scrub: String? = nil
    @ScaledMetric(relativeTo: .body) var chartHeight: CGFloat = 120

    private struct Bar: Identifiable {
        var id: String { iso }
        let iso: String
        let label: String
        let value: Double
    }

    var body: some View {
        let bars = days.compactMap { d in d.steps.map { Bar(iso: d.iso, label: d.label, value: Double($0)) } }
        let top = max(Double(DashboardWording.stepGoal), bars.map(\.value).max() ?? 0)
        let goal = Double(DashboardWording.stepGoal)
        let hi = (top / 5000).rounded(.up) * 5000
        // Three labels with the goal always one of them, so the dashed goal line has its number.
        let ticks: [Double] = hi > goal ? [0, goal, hi] : [0, goal / 2, goal]
        let todayISO = days.last?.iso
        let shown: String? = {
            if let scrub {
                let v = days.first { $0.label == scrub }?.steps
                return scrub + " · " + (v.flatMap { Wording.steps($0) } ?? "no data")
            }
            guard let last = bars.last else { return nil }
            let n = Wording.steps(Int(last.value)) ?? "0"
            if last.iso != todayISO { return last.label + " · " + n }
            return inProgress ? n + " so far" : "latest " + n
        }()
        Module(title: "Steps", value: shown, ink: Metric.activityInk, info: .stepsCalories) {
            if bars.isEmpty {
                EmptyState("No steps in these days.", symbol: "figure.walk", context: "Steps")
            } else {
                Chart {
                    ForEach(bars) { b in
                        BarMark(x: .value("Day", b.label), y: .value("Steps", b.value), width: .ratio(0.6))
                            .foregroundStyle(Metric.activity.opacity(inProgress && b.iso == todayISO
                                                                     ? inProgressOpacity(colorScheme) : 1))
                            .cornerRadius(3)
                    }
                    RuleMark(y: .value("Goal", goal))
                        .foregroundStyle(Ink.secondary.opacity(0.7))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    ScrubRule(x: scrub)
                }
                .chartXScale(domain: days.map(\.label))
                .chartYScale(domain: 0...hi)
                .chartXAxis { dayAxis(days.map(\.label)) }
                .chartYAxis { dashYAxis(ticks) { compactCount($0) } }
                .chartXSelection(value: $scrub)
                .frame(height: chartHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Steps over \(days.count) days")
                .accessibilityValue(DashboardWording.rangeSummary(bars.map(\.value), unit: "steps"))
            }
            ChartCaption(DashboardWording.Caption.stepsTrend)
        }
    }
}
