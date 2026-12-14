import Accessibility
import Charts
import RingDiaryCore
import RingKit
import SwiftUI


// MARK: - Last night

struct LastNightCard: View {
    let page: DayPage
    /// The Ring tab's wake-up time on today's page, nil on any other day: "Tonight's bedtime" shows only
    /// with it.
    var wakeMinute: Int? = nil
    @ScaledMetric(relativeTo: .body) var chartHeight: CGFloat = 160
    @ScaledMetric(relativeTo: .body) var hrHeight: CGFloat = 160
    /// The width of a night chart's clock label ("02:00"), grown with the text size as the label's
    /// caption2 font is (`NightAxis.labelWidth` at the default size).
    @ScaledMetric(relativeTo: .caption2) var axisLabelWidth: CGFloat = CGFloat(NightAxis.labelWidth)
    @Environment(\.dynamicTypeSize) var typeSize

    /// A connector between two spans that sit on different rows, so the night reads as one line.
    struct Connector: Identifiable {
        let id: Int
        let time: Date
        let from: Double
        let to: Double
    }

    static func row(_ stage: String) -> Double {
        switch stage {
        case "deep": return 0
        case "rem": return 2
        case "awake": return 3
        default: return 1   // only readable stages are drawn (drawnSpans); light's row is the fallback
        }
    }

    static func rowLabel(_ row: Double) -> String {
        switch Int(row.rounded()) {
        case 0: return "Deep"
        case 2: return "REM"
        case 3: return "Awake"
        default: return "Light"
        }
    }

    /// Awake spans are drawn at least 3 minutes wide, or a short waking would vanish.
    /// A span that can't be read stays a gap of its true length (`SleepStagesState.drawnEnd`).
    static func drawnEnd(_ s: NightBlock.Span, in spans: [NightBlock.Span]) -> Date {
        guard let k = spans.firstIndex(where: { $0.id == s.id }) else { return max(s.end, s.start.addingTimeInterval(180)) }
        return Date(timeIntervalSinceReferenceDate: SleepStagesState.drawnEnd(
            k, stages: spans.map(\.stage), starts: spans.map { $0.start.timeIntervalSinceReferenceDate },
            ends: spans.map { $0.end.timeIntervalSinceReferenceDate }))
    }

    /// Step lines between neighbouring readable spans of different stages (`SleepStagesState.connectors`): none
    /// into or out of a span whose stage code the app can't read, which is left as a gap.
    static func connectors(_ spans: [NightBlock.Span]) -> [Connector] {
        SleepStagesState.connectors(spans.map(\.stage)).map { k in
            Connector(id: k, time: spans[k].start, from: row(spans[k - 1].stage), to: row(spans[k].stage))
        }
    }

    /// The spans the chart draws: only readable stages (`SleepStagesState.drawnSpans`).
    static func drawnSpans(_ spans: [NightBlock.Span]) -> [NightBlock.Span] {
        SleepStagesState.drawnSpans(spans.map(\.stage)).map { spans[$0] }
    }

    var body: some View {
        DashCard(title: "Last night", trailing: inBedLine) {
            if let night = page.night, !night.spans.isEmpty,
               case .unreadable = SleepStagesState.of(totals: night.totals),
               let line = SleepStagesState.of(totals: night.totals).line {
                // Only stage codes the app can't read (vilya #22): the session's times stay in the title row,
                // but no chart, no "Asleep" and no score, so nothing unknown is shown as sleep or as awake.
                EmptyState(line, symbol: "questionmark.circle")
            } else if let night = page.night, !night.spans.isEmpty {
                Module(title: "Sleep stages", info: .sleepStages) {
                    hypnogram(night)
                }
                VStack(alignment: .leading, spacing: Space.l) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Text("Asleep").font(DashFont.body).foregroundStyle(Ink.secondary)
                        Text(Wording.duration(minutes: night.asleep) ?? "–")
                            .font(DashFont.statNumber).foregroundStyle(Ink.primary)
                            .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)   // "12 h 30 m" never wraps
                    }
                    .accessibilityElement(children: .combine)
                    LazyVGrid(columns: typeSize.isAccessibilitySize
                                  ? [GridItem(.flexible(), alignment: .leading)]
                                  : [GridItem(.flexible(), spacing: Space.l, alignment: .topLeading),
                                     GridItem(.flexible(), spacing: Space.l, alignment: .topLeading)],
                              alignment: .leading, spacing: Space.l) {
                        ForEach(DashboardWording.stages, id: \.self) { stage in
                            StageTotalView(stage: stage, minutes: night.totals[stage] ?? 0, asleep: night.asleep)
                        }
                    }
                    if let unread = SleepStagesState.of(totals: night.totals).line {
                        Text(unread)
                            .font(.footnote)
                            .foregroundStyle(Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                EmptyState("No sleep recorded for this night. Wear the ring to bed and sync in the morning.",
                           symbol: "moon.zzz")
            }
            if let balance = page.balance { sleepBalance(balance) }
            if let bedtime = tonightBedtime { bedtimeModule(bedtime) }
            overnightHeartRate
        }
    }

    /// The Ring tab's wake-up time minus the sleep need Sleep debt uses, on today's page only, with enough
    /// nights for Sleep debt, not on the note's body-signals day, and never a time that points another way
    /// from the page's other bedtime lines: none on a day the note suggests the usual bedtime, and when the
    /// note, the Sleep card (a short night, low REM or a late or irregular bedtime) or a Sleep debt of 2 hours
    /// or more says early nights help, only a time earlier than last night's bedtime (docs/SCORES.md "Sleep
    /// debt and regularity").
    private var tonightBedtime: TonightBedtime.Line? {
        guard let b = page.balance else { return nil }
        let advice: TonightBedtime.Advice
        switch page.bedtimeHint {
        case .none: advice = .none
        case .earlier: advice = .earlier
        case .usualTime: advice = .usualTime
        }
        return TonightBedtime.line(wakeMinute: wakeMinute, needMinutes: b.needMinutes, debtMinutes: b.debtMinutes,
                                   bodySignals: page.bodySignals, advice: advice, lastBedISO: page.night?.startISO)
    }

    /// "Tonight's bedtime" with its time on the right and the line that says how it is counted.
    private func bedtimeModule(_ line: TonightBedtime.Line) -> some View {
        Module(title: TonightBedtime.title, value: line.value, caption: line.caption) {
            EmptyView()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TonightBedtime.title)
        .accessibilityValue(line.accessibilityValue)
    }

    /// One sentence on when the heart rate came within 2 bpm of its lowest inside the sleep record, or that
    /// it stayed in a narrow band (docs/SCORES.md "Overnight heart rate sentence"). Nil without a sleep
    /// record with stages (the card then says "No sleep recorded"), with a record under 3 or over 16 hours or
    /// too few readings in it, when the chart's lowest point is not inside the record, within 30 to 180 bpm
    /// and the lowest of the readings the sentence uses, and for a steady night when the chart draws a
    /// reading inside the record outside 30 to 180 bpm.
    private var overnightSentence: String? {
        guard let night = page.night, !night.spans.isEmpty else { return nil }
        func reading(_ p: ChartPoint) -> OvernightReading { OvernightReading(time: p.time, iso: p.iso, bpm: p.value) }
        return OvernightHRCurve.sentence(page.overnightHR.map(reading),
                                         record: OvernightRecord(start: night.start, end: night.end,
                                                                 startISO: night.startISO, endISO: night.endISO),
                                         chartLowest: page.lowestHR.map(reading))
    }

    /// Sleep debt and regularity over the last 7 nights: two titled rows with a line under each.
    private func sleepBalance(_ b: SleepBalance) -> some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Module(title: SleepBalanceWording.debtTitle, value: SleepBalanceWording.debtValue(b.debtMinutes),
                   caption: SleepBalanceWording.debtCaption(debt: b.debtMinutes, nights: b.nights,
                                                            need: b.needMinutes, needIsPersonal: b.needIsPersonal)) {
                EmptyView()
            }
            Module(title: SleepBalanceWording.regularityTitle,
                   value: SleepBalanceWording.regularityValue(b.regularity),
                   caption: SleepBalanceWording.regularityCaption(score: b.regularity, spread: b.spreadMinutes,
                                                                  nights: b.nights)) {
                EmptyView()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sleep debt and regularity")
        .accessibilityValue(SleepBalanceWording.spoken(debt: b.debtMinutes, regularity: b.regularity, nights: b.nights))
    }

    /// "22:59 → 05:35 · 6 h 36 m in bed": the whole night, awake minutes included (the morning note's
    /// number), so it never seems to contradict "Asleep 6 h 29 m" under it.
    private var inBedLine: String? {
        guard let night = page.night,
              let window = DashboardWording.sleepWindow(start: night.startISO, end: night.endISO) else { return nil }
        let minutes = Int((night.end.timeIntervalSince(night.start) / 60).rounded())
        return minutes > 0 ? window + " · " + DashboardWording.shortDuration(minutes) + " in bed" : window
    }

    /// One time axis for both night charts, so a moment in the stages sits right above the same moment
    /// in the heart rate.
    private var nightDomain: ClosedRange<Date>? {
        var times = page.overnightHR.map(\.time)
        if let night = page.night { times += [night.start, night.end] }
        guard let lo = times.min(), let hi = times.max(), lo < hi else { return nil }
        return lo...hi
    }

    private func hypnogram(_ night: NightBlock) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            // The reader gives the chart's width, for the room its clock labels need (`nightClockAxis`).
            GeometryReader { geo in
                Chart {
                    ForEach(Self.connectors(night.spans)) { c in
                        RuleMark(x: .value("Time", c.time), yStart: .value("Stage", c.from), yEnd: .value("Stage", c.to))
                            .foregroundStyle(Ink.secondary.opacity(0.3))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                    }
                    ForEach(Self.drawnSpans(night.spans)) { s in
                        RectangleMark(xStart: .value("Start", s.start), xEnd: .value("End", Self.drawnEnd(s, in: night.spans)),
                                      yStart: .value("Stage", Self.row(s.stage) - 0.36),
                                      yEnd: .value("Stage", Self.row(s.stage) + 0.36))
                            .foregroundStyle(Stage.color(s.stage))
                            .cornerRadius(Radius.mark)
                    }
                }
                .chartYScale(domain: -0.5...3.5)
                .chartYAxis {
                    // The stage names sit in the same right-hand column as every other chart's labels, so the
                    // hypnogram's plot lines up with the overnight heart rate under it.
                    AxisMarks(position: .trailing, values: [0.0, 1.0, 2.0, 3.0]) { v in
                        AxisValueLabel {
                            if let d = v.as(Double.self) {
                                Text(Self.rowLabel(d))
                                    .font(DashFont.axis)
                                    .foregroundStyle(Ink.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)   // "Awake" stays whole at the largest text sizes
                                    .frame(width: axisLabelColumn, alignment: .leading)
                            }
                        }
                    }
                }
                .chartXScale(domain: nightDomain ?? night.start...night.end)
                .chartXAxis {
                    nightClockAxis(every: 2, domain: nightDomain ?? night.start...night.end,
                                   labelRoom: nightLabelRoom(chartWidth: geo.size.width, labelWidth: axisLabelWidth))
                }
                .frame(height: chartHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Sleep stages")
                .accessibilityValue(stagesSummary(night))
            }
            .frame(height: chartHeight)
            ChartCaption(DashboardWording.Caption.hypnogram)
        }
    }

    private func stagesSummary(_ night: NightBlock) -> String {
        let parts = DashboardWording.stages.map { s in
            "\(DashboardWording.stageLabel(s)) \(Wording.duration(minutes: max(0, night.totals[s] ?? 0)) ?? "–")"
        }
        return "Asleep \(Wording.duration(minutes: night.asleep) ?? "–"). " + parts.joined(separator: ", ")
    }

    /// The person's 14-day average resting heart rate, for the dashed "14-day avg" line.
    private var usualRestingHR: Double? {
        page.vitals.first { $0.kind == .restingHR }?.mean
    }

    @ViewBuilder private var overnightHeartRate: some View {
        let low = page.lowestHR
        Module(title: "Overnight heart rate",
               value: low.map { DashboardWording.lowestHeartRate($0.value, at: $0.iso) }, ink: Metric.heartRateInk,
               caption: overnightSentence, info: .restingHeartRate) {
            if page.overnightHR.isEmpty {
                EmptyState("No overnight heart-rate readings.", context: "Overnight heart rate")
            } else {
                overnightChart(low: low)
            }
        }
    }

    private func overnightChart(low: ChartPoint?) -> some View {
        let values = page.overnightHR.map(\.value)
        let usual = usualRestingHR
        let lo = ((min(values.min() ?? 40, usual ?? 300) - 3) / 5).rounded(.down) * 5
        let top = ((max(values.max() ?? 80, usual ?? 0) + 3) / 5).rounded(.up) * 5
        // An even number of 5s, so the middle label is a whole number.
        let hi = lo + ((top - lo) / 10).rounded(.up) * 10
        let floor = lo
        let first = page.overnightHR.map(\.time).min() ?? Date(timeIntervalSince1970: 0)
        let xDomain = nightDomain ?? first...first.addingTimeInterval(3600)
        let points = page.overnightHR.map { LinePoint(id: $0.id, x: $0.time, y: $0.value, segment: $0.segment) }
        return VStack(alignment: .leading, spacing: Space.s) {
            // The reader gives the chart's width, for the room its clock labels need (`nightClockAxis`).
            GeometryReader { geo in
                Chart {
                    ForEach(page.overnightHR) { p in
                        AreaMark(x: .value("Time", p.time), yStart: .value("Floor", floor), yEnd: .value("Heart rate", p.value),
                                 series: .value("Segment", p.segment))
                            .foregroundStyle(LinearGradient(colors: [Metric.heartRate.opacity(0.22), Metric.heartRate.opacity(0)],
                                                            startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                    }
                    DashLine(points: points, color: Metric.heartRate, endDot: false)
                    if let usual {
                        RuleMark(y: .value("14-day average", usual))
                            .foregroundStyle(Ink.secondary.opacity(0.6))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .annotation(position: .top, alignment: .leading) {
                                Text("14-day avg \(DashboardWording.number(usual, decimals: 0))")
                                    .font(DashFont.axis).foregroundStyle(Ink.secondary)
                            }
                    }
                    if let low {
                        PointMark(x: .value("Time", low.time), y: .value("Heart rate", low.value))
                            .foregroundStyle(Surface.card)
                            .symbolSize(120)
                        PointMark(x: .value("Time", low.time), y: .value("Heart rate", low.value))
                            .foregroundStyle(Metric.heartRate)
                            .symbolSize(50)
                            .annotation(position: .bottom) {
                                Text(DashboardWording.number(low.value, decimals: 0))
                                    .font(DashFont.axis).foregroundStyle(Metric.heartRateInk)
                            }
                    }
                }
                .chartYScale(domain: lo...hi)
                .chartXScale(domain: xDomain)
                .chartYAxis { dashYAxis(threeTicks(lo...hi)) { DashboardWording.number($0, decimals: 0) } }
                .chartXAxis {
                    nightClockAxis(every: 2, domain: xDomain,
                                   labelRoom: nightLabelRoom(chartWidth: geo.size.width, labelWidth: axisLabelWidth))
                }
                .frame(height: hrHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Overnight heart rate")
                .accessibilityValue(DashboardWording.rangeSummary(values, unit: "bpm")
                    + (low.map { ". " + DashboardWording.lowestHeartRate($0.value, at: $0.iso) } ?? ""))
            }
            .frame(height: hrHeight)
            ChartCaption(DashboardWording.Caption.overnightHR)
        }
    }
}

/// One stage's total: its swatch and name, the time, and its line (its share of the time asleep and its
/// guide, with a tick when the guide is met; `DashboardWording.stageLine`).
struct StageTotalView: View {
    let stage: String
    let minutes: Int
    let asleep: Int

    var body: some View {
        let line = DashboardWording.stageLine(stage, minutes: minutes, asleep: asleep)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Swatch(color: Stage.color(stage))
                Text(DashboardWording.stageLabel(stage)).font(.footnote).foregroundStyle(Ink.secondary)
            }
            Text(DashboardWording.shortDuration(minutes)).font(DashFont.rowNumber).foregroundStyle(Ink.primary)
                .lineLimit(1).minimumScaleFactor(0.8)   // "1 h 50 m" in half a row never wraps
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: line.onTarget ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .imageScale(.small)
                    .foregroundStyle(line.onTarget ? Status.good : Status.fair)
                    .accessibilityHidden(true)
                Text(line.text)
                    .font(.footnote)
                    .foregroundStyle(line.onTarget ? Ink.secondary : Status.fairInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
