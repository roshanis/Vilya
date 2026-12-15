import Charts
import RingDiaryCore
import SwiftUI
import UniformTypeIdentifiers


// MARK: - Score revision notice & smart nudges

struct ScoreRevisionNoticeCard: View {
    let revision: ScoreRevision
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: Space.s) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(DashFont.body)
                    .foregroundStyle(Metric.sleepInk)
                VStack(alignment: .leading, spacing: 2) {
                    Text(revision.headline)
                        .font(DashFont.body.weight(.semibold))
                        .foregroundStyle(Ink.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(revision.reasonLine)
                        .font(DashFont.caption)
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Space.xs)
                Image(systemName: "chevron.right")
                    .font(DashFont.caption)
                    .foregroundStyle(Ink.secondary)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dashCard()
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows what changed between syncs.")
    }
}

struct ScoreRevisionSheet: View {
    let revision: ScoreRevision
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    Text(revision.headline)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Ink.primary)
                    Text(revision.reasonLine)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Grid(alignment: .leading, horizontalSpacing: Space.l, verticalSpacing: Space.s) {
                        GridRow {
                            Text("Measurement").font(DashFont.caption.weight(.semibold)).foregroundStyle(Ink.secondary)
                            Text("Previous").font(DashFont.caption.weight(.semibold)).foregroundStyle(Ink.secondary)
                            Text("Updated").font(DashFont.caption.weight(.semibold)).foregroundStyle(Ink.secondary)
                        }
                        ForEach(revision.rows) { row in
                            GridRow {
                                Text(row.label).font(DashFont.body).foregroundStyle(Ink.secondary)
                                Text(row.previousValue).font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.primary)
                                Text(row.updatedValue).font(DashFont.body.monospacedDigit().weight(.semibold)).foregroundStyle(Ink.primary)
                            }
                        }
                    }
                    .dashCard()
                    ChartCaption("Recorded at \(revision.previous.recordedAt), updated at \(revision.updatedAt). Stored only on this iPhone.")
                }
                .padding(Space.l)
            }
            .dashPage()
            .navigationTitle("Why this score changed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct SmartNudgeRow: View {
    let nudge: SmartNudge

    var body: some View {
        HStack(alignment: .top, spacing: Space.s) {
            Image(systemName: nudge.symbol)
                .font(DashFont.body)
                .foregroundStyle(Status.fairInk)
            Text(nudge.message)
                .font(DashFont.caption)
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dashCard()
    }
}

// MARK: - Interactive daily timeline

struct DailyTimelineCard: View {
    let page: DayPage
    let readsTags: Bool
    var onScrub: () -> Void = {}

    /// The crosshair's hour (0 to 24), from the chart's own selection, as on the other day charts: a drag
    /// that starts on the chart still scrolls the page.
    @State private var scrubHour: Double? = nil
    private var scrubMinute: Int? { scrubHour.map { Int((max(0.0, min(23.98, $0)) * 60.0).rounded()) } }
    @State private var tagsForDay: [TagKind] = []
    @ScaledMetric(relativeTo: .body) private var chartHeight: CGFloat = 110

    private var timeline: DailyTimeline {
        let wakeMinute: Int? = page.night.map { n in
            let c = DashboardDates.calendar.dateComponents([.hour, .minute], from: n.end)
            return (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }
        let hrPts = page.dayHR.map { p -> TimelinePoint in
            let c = DashboardDates.calendar.dateComponents([.hour, .minute], from: p.time)
            return TimelinePoint(minuteOfDay: (c.hour ?? 0) * 60 + (c.minute ?? 0), value: p.value)
        }
        let stressPts = page.stress.map { p -> TimelinePoint in
            let c = DashboardDates.calendar.dateComponents([.hour, .minute], from: p.time)
            return TimelinePoint(minuteOfDay: (c.hour ?? 0) * 60 + (c.minute ?? 0), value: p.value)
        }
        return DailyTimelineBuilder.build(
            wakeMinute: wakeMinute,
            asleepMinutes: page.night?.asleep,
            hourlySteps: page.hourly,
            dayHR: hrPts,
            dayStress: stressPts,
            tags: tagsForDay
        )
    }

    var body: some View {
        let tl = timeline
        if tl.hasContent {
            let maxStep = max(500.0, Double(tl.hourlySteps.max() ?? 0))
            DashCard(title: "Daily timeline") {
                VStack(alignment: .leading, spacing: Space.m) {
                    if let m = scrubMinute {
                        Text(tl.reading(at: m).summaryLine)
                            .font(DashFont.caption.monospacedDigit())
                            .foregroundStyle(Ink.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ChartCaption("Drag across the timeline to inspect heart rate, stress and steps.")
                    }

                    Chart {
                        ForEach(0..<24, id: \.self) { h in
                            if h < tl.hourlySteps.count, tl.hourlySteps[h] > 0 {
                                let norm = min(100.0, Double(tl.hourlySteps[h]) / maxStep * 85.0)
                                RectangleMark(
                                    xStart: .value("Hour", Double(h) + 0.15),
                                    xEnd: .value("Hour", Double(h) + 0.85),
                                    yStart: .value("Level", 0.0),
                                    yEnd: .value("Level", norm)
                                )
                                .foregroundStyle(Metric.activity.opacity(0.32))
                                .cornerRadius(2)
                            }
                        }
                        ForEach(Array(tl.stressPoints.enumerated()), id: \.offset) { _, p in
                            PointMark(
                                x: .value("Hour", Double(p.minuteOfDay) / 60.0),
                                y: .value("Level", min(100.0, p.value))
                            )
                            .foregroundStyle(Metric.stress)
                            .symbolSize(24)
                        }
                        ForEach(Array(tl.hrPoints.enumerated()), id: \.offset) { _, p in
                            let normHR = max(0.0, min(100.0, (p.value - 40.0) / 140.0 * 100.0))
                            LineMark(
                                x: .value("Hour", Double(p.minuteOfDay) / 60.0),
                                y: .value("Level", normHR)
                            )
                            .foregroundStyle(Metric.heartRate)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                        }
                        if let m = scrubMinute {
                            RuleMark(x: .value("Selected", Double(m) / 60.0))
                                .foregroundStyle(Ink.primary.opacity(0.65))
                                .lineStyle(StrokeStyle(lineWidth: 1.5))
                        }
                    }
                    .chartXScale(domain: 0.0...24.0)
                    .chartYScale(domain: 0.0...100.0)
                    .chartYAxis(.hidden)
                    .chartXAxis {
                        AxisMarks(values: [0, 6, 12, 18, 24]) { val in
                            AxisValueLabel {
                                if let h = val.as(Int.self) {
                                    Text(String(format: "%02d:00", h == 24 ? 0 : h))
                                        .font(DashFont.axis)
                                        .foregroundStyle(Ink.secondary)
                                }
                            }
                        }
                    }
                    .frame(height: chartHeight)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Daily timeline of heart rate, steps and stress")
                    .accessibilityValue(tl.events.isEmpty
                        ? "Readings recorded through the day."
                        : tl.events.map { "\($0.timeLabel) \($0.title)" }.joined(separator: ", "))
                    .chartXSelection(value: $scrubHour)
                    .onChange(of: scrubHour) { _, new in
                        if new != nil { onScrub() }
                    }

                    ChartCaption("Heart rate, hourly steps and stress from midnight to midnight.")

                    HStack(spacing: Space.m) {
                        Label("HR", systemImage: "heart.fill").foregroundStyle(Metric.heartRateInk)
                        Label("Steps", systemImage: "figure.walk").foregroundStyle(Metric.activityInk)
                        Label("Stress", systemImage: "waveform.path.ecg").foregroundStyle(Metric.stressInk)
                    }
                    .font(DashFont.caption)

                    if !tl.events.isEmpty {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            ForEach(tl.events) { ev in
                                HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                                    Text(ev.timeLabel)
                                        .font(DashFont.caption.monospacedDigit())
                                        .foregroundStyle(Ink.secondary)
                                        .frame(width: 44, alignment: .leading)
                                    Image(systemName: ev.kind.symbol)
                                        .font(DashFont.caption)
                                        .foregroundStyle(Ink.secondary)
                                        .frame(width: 16)
                                    Text(ev.detail.map { "\(ev.title) (\($0))" } ?? ev.title)
                                        .font(DashFont.body)
                                        .foregroundStyle(Ink.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }

                    if !tl.loggedTags.isEmpty {
                        ChartCaption("Logged tags: \(tl.loggedTags.map(\.label).joined(separator: ", ")).")
                    }
                }
            }
            .onAppear { loadTags() }
            .onChange(of: page.iso) { _, _ in
                scrubHour = nil
                loadTags()
            }
        }
    }

    private func loadTags() {
        guard readsTags else { tagsForDay = []; return }
        if let log = DayTagStore.read().shownLog {
            tagsForDay = TagKind.allCases.filter { log.tags(on: page.iso).contains($0) }
        } else {
            tagsForDay = []
        }
    }
}

// MARK: - Morning check-in

private enum MorningCheckInStore {
    static func url() throws -> URL {
        let fm = FileManager.default
        let base = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent("Ring", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return dir.appendingPathComponent(MorningCheckInFile.name)
    }

    static func read() -> MorningCheckInFile.Contents {
        guard let file = try? url() else { return .unreadable }
        return MorningCheckInFile.read(file)
    }
}

struct MorningCheckInCard: View {
    let day: String
    let trends: [TrendDay]
    let saves: Bool
    let readsFile: Bool
    /// Today's numbers are covered until this card is answered or skipped (CheckInFirst).
    var waiting = false
    /// Tells Today what is known about the day's answer, after each read and each pick.
    var onAnswer: (CheckInFirst.Answer) -> Void = { _ in }
    var onSkip: () -> Void = {}

    @State private var contents: MorningCheckInFile.Contents? = nil
    @State private var saveFailed = false
    /// Open again after an answer, to change it.
    @State private var changing = false

    private var readinessByDay: [String: Int] {
        var out: [String: Int] = [:]
        for t in trends {
            if let r = t.readiness { out[t.iso] = r }
        }
        return out
    }

    var body: some View {
        DashCard(title: "Morning check-in") {
            if let contents, let log = contents.shownLog, let answered = log.feeling(on: day), !changing {
                HStack(alignment: .firstTextBaseline) {
                    Label("This morning: \(answered.label)", systemImage: answered.symbol)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.primary)
                    Spacer(minLength: Space.s)
                    Button("Change") { changing = true }
                        .font(DashFont.caption.weight(.semibold))
                }
            } else if let contents, let log = contents.shownLog {
                VStack(alignment: .leading, spacing: Space.m) {
                    ChartCaption("How did you feel this morning?")
                    HStack(spacing: Space.s) {
                        ForEach(MorningFeeling.allCases) { feeling in
                            let selected = log.feeling(on: day) == feeling
                            Button {
                                pick(feeling)
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: feeling.symbol)
                                        .font(DashFont.body)
                                    Text(feeling.label)
                                        .font(DashFont.caption.weight(selected ? .semibold : .regular))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .foregroundStyle(selected ? Ink.onProminent : Ink.primary)
                                .background(selected ? Surface.prominent : Surface.track,
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    if let agreement = CheckInAgreement.evaluate(log: log, readinessByDay: readinessByDay) {
                        Text(agreement.summaryLine)
                            .font(DashFont.caption)
                            .foregroundStyle(Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if !log.days.isEmpty {
                        ChartCaption("Log at least \(CheckInAgreement.minPairedDays) mornings to see how Readiness lines up with how you feel.")
                    }
                    if saveFailed {
                        ChartCaption("That check-in could not be saved. Try again.")
                    }
                    if waiting {
                        ChartCaption(CheckInFirst.waitingLine)
                        Button(CheckInFirst.skip) { onSkip() }
                            .font(DashFont.body)
                            .frame(minHeight: 44)
                            .accessibilityHint(CheckInFirst.spokenCovered)
                    }
                }
            } else if contents == .unreadable {
                VStack(alignment: .leading, spacing: Space.s) {
                    ChartCaption("Your check-ins could not be read just now.")
                    Button("Try again") { load() }
                        .font(DashFont.body)
                }
            }
        }
        .onAppear { load() }
        // A new day (midnight with the app open) reads again, so Today learns that day's answer.
        .onChange(of: day) { _, _ in load() }
    }

    private func load() {
        saveFailed = false
        contents = readsFile ? MorningCheckInStore.read() : .none
        report()
    }

    private func report() {
        guard let log = contents?.shownLog else { return onAnswer(.unreadable) }
        onAnswer(log.feeling(on: day) == nil ? .notYet : .answered)
    }

    private func pick(_ feeling: MorningFeeling) {
        guard let was = contents, var log = was.shownLog else { return }
        log.select(feeling, on: day)
        changing = false
        guard saves else {
            contents = .log(log)
            saveFailed = false
            report()
            return
        }
        do {
            try MorningCheckInFile.save(log, to: try MorningCheckInStore.url(), was: was)
            contents = .log(log)
            saveFailed = false
            report()
        } catch {
            saveFailed = true
        }
    }
}
