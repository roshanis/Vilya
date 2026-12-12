import Charts
import RingDiaryCore
import SwiftUI

/// The Trends tab: the last 7 or 30 days with data, as three cards. Scores (three small rows),
/// Recovery (resting heart rate, HRV, skin temperature, blood oxygen, each against its 14-day range),
/// and Stress and steps. The same values as the Mac's trend charts. Above them, once there is a week to
/// show, the "Last week" card (WeekReviewCard).
struct TrendsScreen: View {
    @EnvironmentObject var model: SummaryModel
    @EnvironmentObject var ring: RingSyncModel
    @ObservedObject var dash: DashboardModel
    @Environment(\.scenePhase) private var scenePhase
    @State var range = 7
    @State var scrolled = false

    /// What last week's read depends on: new data, a new day, and whether the app is in front (a read
    /// starts only then). A struct, because a mixed array literal would not be Equatable.
    struct WeekLoadKey: Equatable {
        let version: Int
        let today: String?
        let active: Bool
    }

    /// The week end while the card shows its rows (the week is ready and has enough days), else nil.
    private var shownWeek: String? {
        guard let week = dash.week, week.enoughDays, ring.weekSettled(week.weekEnd) else { return nil }
        return week.weekEnd
    }

    private var pageSubtitle: String? {
        // No day list yet: while a sync runs, the header's spinner gets the words Today uses for it, so
        // it never turns alone.
        guard dash.index != nil else { return ring.isSyncing ? "Your ring is syncing…" : nil }
        let span = range == 7 ? "The last 7 days with data" : "The last 30 days with data"
        if ring.source(macSummary: model.summary) == .mac {
            return "From this phone · " + span
        }
        return span
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.xl) {
                        // The page's own large title, as on Today: nothing depends on how the system
                        // draws a large title, which left an empty band at the top of this tab.
                        PageHeader(title: "Trends", subtitle: pageSubtitle, updating: ring.isSyncing)
                        // Why the last sync did not finish, as on Today: a pull down here starts one too.
                        if let problem = ring.syncProblemText {
                            Banner(text: problem, symbol: "link")
                        }
                        if let week = dash.week {
                            WeekReviewCard(review: week, settled: ring.weekSettled(week.weekEnd),
                                           openMore: model.isDemo ? (model.demoScreen == "trends-week"
                                               || model.demoScreen == "trends-week-more") : nil)
                        }
                        if let index = dash.index {
                            Picker("Range", selection: $range) {
                                Text("7 days").tag(7)
                                Text("30 days").tag(30)
                            }
                            .pickerStyle(.segmented)
                            content(index)
                        } else {
                            DashCard(title: "Trends") {
                                EmptyState("No trends yet. They fill in as the ring records more days.",
                                           symbol: "chart.line.uptrend.xyaxis")
                            }
                        }
                    }
                    .padding(.top, Space.xs)
                    .padding(.bottom, Space.xxl + Space.xl)
                }
                .dashPage()
                .onScrollGeometryChange(for: Bool.self) { g in
                    g.contentOffset.y + g.contentInsets.top > 44
                } action: { _, isScrolled in
                    scrolled = isScrolled
                }
                .refreshable {
                    await PullToSync.run(summary: model, dash: dash, ring: ring)
                }
                .task(id: WeekLoadKey(version: ring.phoneDataVersion, today: dash.index?.today,
                                      active: scenePhase == .active)) {
                    // A read of last week starts only while the app is in front.
                    guard scenePhase == .active else { return }
                    dash.loadWeek(store: ring.dashboardStore)
                }
                .task(id: shownWeek) {
                    // The card showed this week's rows: remembered here, never while the body is drawn.
                    guard let end = shownWeek else { return }
                    ring.markWeekSeen(end)
                }
                .task {
                    // Sample mode only: the lower cards, the lower half of Recovery, or the open "More
                    // about last week", for a screenshot. It waits, up to 3 seconds, for the days and for
                    // last week, so a card that arrives in that time does not move the anchor down; the
                    // limit keeps the shot working when there is no week.
                    guard model.isDemo, let screen = model.demoScreen,
                          screen == "trends-day" || screen == "trends-recovery" || screen == "trends-week-more"
                    else { return }
                    for _ in 0..<30 where dash.index == nil || dash.week == nil {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    try? await Task.sleep(for: .milliseconds(400))
                    proxy.scrollTo(screen, anchor: .top)
                }
            }
            .navigationTitle(scrolled ? "Trends" : "")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder func content(_ index: DashboardIndex) -> some View {
        let shown = Array(index.trends.suffix(range))
        // Today is still in progress until its steps were read at or after 21:00 (the same rule as the
        // score's band on Today): judged by the time of the read, not the clock now.
        let todayInProgress = DashboardWording.activityInProgress(day: index.today, today: index.today,
                                                                  stepsReadAt: ring.stepsAsOf)
        let activityInProgress = shown.last?.iso == index.today && shown.last?.activity != nil && todayInProgress
        // Today's steps are "so far" by the same rule (steps can come without a score).
        let stepsInProgress = shown.last?.iso == index.today && todayInProgress
        // 90 to 100 for ordinary nights (values of 95 to 98 then fill the chart instead of hugging its
        // top); lower, in steps of 5, only when a night needs it. Only the view changes, never a value.
        let spo2Low = min(90, (((shown.compactMap(\.spo2).min() ?? 90) - 2) / 5).rounded(.down) * 5)
        if shown.allSatisfy({ $0.sleep == nil && $0.readiness == nil && $0.activity == nil && $0.steps == nil
            && $0.restingHR == nil }) {
            DashCard(title: "Trends") {
                EmptyState("No trends yet. They fill in as the ring records more days.",
                           symbol: "chart.line.uptrend.xyaxis")
            }
        } else {
            ScoresTrendCard(days: shown, activityInProgress: activityInProgress)
            DashCard(title: "Recovery") {
                TrendChart(title: "Resting heart rate", unit: "bpm", decimals: 0, color: Metric.heartRate,
                           ink: Metric.heartRateInk, days: shown, value: { $0.restingHR }, band: { $0.restingBand },
                           scale: .nice(minSpan: 12, step: 5), caption: DashboardWording.Caption.restingHRTrend,
                           info: .restingHeartRate)
                TrendChart(title: "HRV", unit: "ms", decimals: 0, color: Metric.hrv, ink: Metric.hrvInk,
                           days: shown, value: { $0.hrv }, band: { $0.hrvBand },
                           scale: .nice(minSpan: 20, step: 10), caption: DashboardWording.Caption.hrvTrend,
                           info: .hrv)
                TrendChart(title: "Skin temperature", unit: "°C", decimals: 1, color: Metric.temperature,
                           ink: Metric.temperatureInk, days: shown, value: { $0.temp }, band: { $0.tempBand },
                           scale: .nice(minSpan: 1.0, step: 0.5), caption: DashboardWording.Caption.tempTrend,
                           info: .skinTemperature)
                    .id("trends-recovery")
                TrendChart(title: "Blood oxygen", unit: "%", decimals: 0, color: Metric.spo2, ink: Metric.spo2Ink,
                           days: shown, value: { $0.spo2 }, band: { _ in nil },
                           scale: .fixed(spo2Low...100, ticks: [spo2Low, 100]),
                           caption: DashboardWording.Caption.spo2Trend, info: .bloodOxygen)
            }
            DashCard(title: "Stress and steps") {
                TrendChart(title: "Stress", unit: "", decimals: 0, color: Metric.stress, ink: Metric.stressInk,
                           days: shown, value: { $0.stress }, band: { _ in nil },
                           scale: .fixed(0...100, ticks: [0, 50, 100]), caption: DashboardWording.Caption.stressTrend,
                           info: .stress)
                StepsTrend(days: shown, inProgress: stepsInProgress)
            }
            .id("trends-day")
            WeekendSleepCard(trends: index.trends)
            DataCoverageCard(trends: index.trends, throughISO: index.today)
        }
    }
}

// MARK: - Weekend vs weekday sleep

struct WeekendSleepCard: View {
    let trends: [TrendDay]

    private var summary: WeekendSleepSummary? {
        let timing: [SleepTimingDay] = trends.compactMap { d in
            guard let bed = d.bedtimeMinute, let wake = d.wakeMinute, let mins = d.nightMinutes else { return nil }
            return SleepTimingDay(iso: d.iso, bedtimeMinute: bed, wakeMinute: wake,
                                  inBedMinutes: mins, asleepMinutes: d.asleepMinutes)
        }
        return WeekendSleepComparison.compute(days: timing)
    }

    var body: some View {
        if let s = summary {
            DashCard(title: "Weekdays vs weekends") {
                VStack(alignment: .leading, spacing: Space.m) {
                    Text(s.summaryLine)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Grid(alignment: .leading, horizontalSpacing: Space.m, verticalSpacing: Space.xs) {
                        GridRow {
                            Text("")
                            Text("Weekdays").font(DashFont.caption.weight(.semibold)).foregroundStyle(Ink.secondary)
                            Text("Weekends").font(DashFont.caption.weight(.semibold)).foregroundStyle(Ink.secondary)
                        }
                        GridRow {
                            Text("Bedtime").font(DashFont.body).foregroundStyle(Ink.secondary)
                            Text(s.weekdayBedtime).font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.primary)
                            Text(s.weekendBedtime).font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.primary)
                        }
                        GridRow {
                            Text("Wake time").font(DashFont.body).foregroundStyle(Ink.secondary)
                            Text(s.weekdayWake).font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.primary)
                            Text(s.weekendWake).font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.primary)
                        }
                        GridRow {
                            Text(s.usesAsleepMinutes ? "Time asleep" : "Time in bed")
                                .font(DashFont.body).foregroundStyle(Ink.secondary)
                            Text(Wording.duration(minutes: s.weekdayDurationMinutes) ?? "")
                                .font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.primary)
                            Text(Wording.duration(minutes: s.weekendDurationMinutes) ?? "")
                                .font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.primary)
                        }
                    }
                    ChartCaption("From \(s.weekdayNights) weekday nights and \(s.weekendNights) weekend nights in the last 30 days.")
                }
            }
        }
    }
}

// MARK: - Data coverage calendar

struct DataCoverageCard: View {
    let trends: [TrendDay]
    let throughISO: String
    @State private var selectedCell: CoverageCell? = nil

    private var grid: CoverageGrid {
        let inputs = trends.map { d in
            CoverageDayInput(
                iso: d.iso,
                sleepMinutes: d.nightMinutes,
                hasSleepScore: d.sleep != nil,
                restingHR: d.restingHR,
                hrv: d.hrv,
                steps: d.steps,
                temperature: d.temp
            )
        }
        return DataCoverageCalendar.build(days: inputs, throughISO: throughISO, windowDays: 7)
    }

    private func dotColor(_ state: CoverageState) -> Color {
        switch state {
        case .recorded: return Status.goodInk
        case .partial: return Status.fairInk
        case .missing: return Ink.secondary.opacity(0.35)
        }
    }

    var body: some View {
        let g = grid
        DashCard(title: "Data coverage") {
            VStack(alignment: .leading, spacing: Space.m) {
                Text(g.summaryLine)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .center, horizontalSpacing: Space.s, verticalSpacing: Space.xs) {
                    GridRow {
                        Text("").gridColumnAlignment(.leading)
                        ForEach(g.dayHeaders, id: \.iso) { header in
                            Text(header.weekdayShort)
                                .font(DashFont.caption)
                                .foregroundStyle(Ink.secondary)
                        }
                    }
                    ForEach(g.rows) { row in
                        GridRow {
                            Text(row.metric.label)
                                .font(DashFont.caption)
                                .foregroundStyle(Ink.secondary)
                                .gridColumnAlignment(.leading)
                            ForEach(row.cells) { cell in
                                Button {
                                    selectedCell = (selectedCell?.id == cell.id) ? nil : cell
                                } label: {
                                    Circle()
                                        .fill(dotColor(cell.state))
                                        .frame(width: 14, height: 14)
                                        .overlay {
                                            if selectedCell?.id == cell.id {
                                                Circle().stroke(Ink.primary, lineWidth: 1.5)
                                            }
                                        }
                                        .padding(4)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(cell.metric.fullLabel), \(cell.weekdayShort), \(cell.state.label)")
                            }
                        }
                    }
                }
                if let cell = selectedCell {
                    Text(cell.explanation)
                        .font(DashFont.caption)
                        .foregroundStyle(Ink.primary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ChartCaption("Tap any dot to see what was recorded on that day.")
                }
            }
        }
    }
}
