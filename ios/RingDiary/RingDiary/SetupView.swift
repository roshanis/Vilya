import RingDiaryCore
import SwiftUI
import UniformTypeIdentifiers

/// First start: "Set up with my ring" (the main button), "Look around with sample data" (an interactive
/// tour on any iPhone without needing a ring), and "More options" for picking a Mac backups folder.
struct SetupView: View {
    @EnvironmentObject var model: SummaryModel
    @EnvironmentObject var ring: RingSyncModel
    @State var picking = false
    @State var showingSampleTour = false
    @State var showingMoreOptions = false
    @ScaledMetric(relativeTo: .footnote) var badge: CGFloat = 26

    var body: some View {
        GeometryReader { page in
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xxl) {
                    BrandMark(size: 96)
                    VStack(alignment: .leading, spacing: Space.s) {
                        Text("Raavu")
                            .font(.largeTitle.bold())
                            .foregroundStyle(Ink.primary)
                            .accessibilityAddTraits(.isHeader)
                        Text("Raavu reads your ring over Bluetooth and works out your scores on this phone.")
                            .font(DashFont.body)
                            .foregroundStyle(Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: Space.l) {
                        step(1, "Wear your ring and keep it close to this phone.")
                        step(2, "Tap Set up with my ring, then choose your ring's name in the list.")
                        step(3, "If your ring asks to pair with this iPhone, tap Pair.")
                    }
                    .dashCard()
                    if case .problem(let text) = model.state {
                        Banner(text: text, symbol: "exclamationmark.triangle")
                    }
                }
                .padding(.horizontal, Space.xxl)
                .padding(.vertical, Space.xxl)
                // Centred in the space above the button; it scrolls when the text is too large to fit.
                .frame(maxWidth: .infinity, minHeight: page.size.height, alignment: .leading)
            }
        }
        .background(Surface.page)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: Space.m) {
                Button {
                    ring.startWithRing()
                } label: {
                    // White on deep green; near-white on a raised green in dark mode (Surface.prominent).
                    Text("Set up with my ring")
                        .foregroundStyle(Ink.onProminent)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Surface.prominent)
                .controlSize(.large)
                Button {
                    showingSampleTour = true
                } label: {
                    Text("Look around with sample data")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                DisclosureGroup("More options", isExpanded: $showingMoreOptions) {
                    VStack(alignment: .leading, spacing: Space.s) {
                        Button {
                            picking = true
                        } label: {
                            Text("Use my Mac's backups folder")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        Text("Only if your own Mac syncs your ring. Raavu only reads that folder and never changes it.")
                            .font(.footnote)
                            .foregroundStyle(Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, Space.s)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(Ink.secondary)
                Label(SampleTour.privacyDisclosure, systemImage: "lock")
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Space.xxl)
            .padding(.top, Space.m)
            .padding(.bottom, Space.s)
            .background(Surface.page)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                model.usePickedFolder(url)
            }
        }
        .sheet(isPresented: $showingSampleTour) {
            SampleTourSheet(onSetUpRing: {
                showingSampleTour = false
                ring.startWithRing()
            })
        }
    }

    /// One numbered step: its number in a small disc, then the words. No symbol as well: the number is
    /// the one marker, and every step's words start at the same place.
    func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Text("\(n)")
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Ink.primary)
                .frame(width: badge, height: badge)
                .background(Surface.track, in: Circle())
            Text(text)
                .font(DashFont.body)
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(n). \(text)")
    }
}

/// Calm night-sanctuary card shown on Today during the user's night window (between bedtime and wake-up).
struct NightSanctuaryBanner: View {
    let state: NightSanctuaryState
    let onReveal: () -> Void
    @Environment(\.redactionReasons) private var redactionReasons

    private var isPlaceholderRedacted: Bool {
        redactionReasons.contains(.placeholder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                Image(systemName: "moon.stars")
                    .foregroundStyle(Ink.secondary)
                    .accessibilityHidden(true)
                Text(state.title)
                    .font(DashFont.cardTitle)
                    .foregroundStyle(Ink.primary)
            }
            Text(state.subtitle)
                .font(DashFont.body)
                .foregroundStyle(Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(isPlaceholderRedacted)
            if let batteryNote = state.batteryNote {
                Text(batteryNote)
                    .font(DashFont.caption)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(isPlaceholderRedacted)
            }
            Button(state.revealAction, action: onReveal)
                .font(DashFont.caption.weight(.medium))
                .foregroundStyle(Ink.secondary)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                .disabled(isPlaceholderRedacted)
                .accessibilityHidden(isPlaceholderRedacted)
        }
        .dashCard()
    }
}

/// Interactive self-contained sample tour opened from SetupView so anyone can explore Raavu
/// across Morning, Day, Evening, and Night without pairing hardware.
private struct SampleTourSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var moment: CircadianMoment = .morning
    @State private var showNightDetails = false
    let onSetUpRing: () -> Void

    private let data = SampleTour.sample
    private var schedule: CircadianSchedule {
        CircadianSchedule(wakeMinute: data.wakeMinute, sleepNeedMinutes: CircadianSchedule.defaultSleepNeedMinutes)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    Banner(text: SampleTour.tourBanner, symbol: "sparkles")
                    Picker("Moment", selection: $moment) {
                        ForEach(CircadianMoment.allCases, id: \.self) { m in
                            Text(m.label).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: moment) { _, _ in
                        showNightDetails = false
                    }

                    if moment == .night && !showNightDetails {
                        NightSanctuaryBanner(
                            state: schedule.nightSanctuary(batteryPercent: data.battery.percent)
                        ) {
                            showNightDetails = true
                        }
                    } else {
                        tourHero
                        tourFoldedRows
                    }

                    DashCard(title: "Sample week") {
                        VStack(alignment: .leading, spacing: Space.s) {
                            ForEach(data.days) { day in
                                let detail = "Readiness \(day.readiness) · Sleep \(day.sleep) · "
                                    + "\(DashboardWording.shortDuration(day.asleepMinutes)) · "
                                    + "\(CardFolding.stepsSummary(day.steps) ?? "")"
                                if typeSize.isAccessibilitySize {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(day.label)
                                            .font(DashFont.body.weight(.medium))
                                            .foregroundStyle(Ink.primary)
                                        Text(detail)
                                            .font(DashFont.caption)
                                            .monospacedDigit()
                                            .foregroundStyle(Ink.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                } else {
                                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                                        Text(day.label)
                                            .font(DashFont.body.weight(.medium))
                                            .foregroundStyle(Ink.primary)
                                        Spacer(minLength: Space.s)
                                        Text(detail)
                                            .font(DashFont.caption)
                                            .monospacedDigit()
                                            .foregroundStyle(Ink.secondary)
                                            .multilineTextAlignment(.trailing)
                                    }
                                }
                            }
                        }
                    }

                    DashCard(title: "Personal experiment") {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text(data.experiment.title)
                                .font(DashFont.body.weight(.semibold))
                                .foregroundStyle(Ink.primary)
                            Text(data.experiment.progressLine)
                                .font(DashFont.caption)
                                .foregroundStyle(Ink.secondary)
                            Text(data.experiment.summaryLine)
                                .font(DashFont.caption)
                                .foregroundStyle(Ink.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    DashCard(title: "Ring battery") {
                        Text(data.battery.statusLine)
                            .font(DashFont.body)
                            .foregroundStyle(Ink.primary)
                    }

                    Button {
                        onSetUpRing()
                    } label: {
                        Text("Set up with my ring")
                            .foregroundStyle(Ink.onProminent)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Surface.prominent)
                    .controlSize(.large)
                }
                .padding(.horizontal, Space.l)
                .padding(.vertical, Space.l)
            }
            .background(Surface.page)
            .navigationTitle("Sample tour")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var tourHero: some View {
        let today = data.today
        return DashCard(title: "\(moment.label) · \(AutoSyncPolicy.clock(SampleTour.sampleMinute(for: moment)))") {
            VStack(alignment: .leading, spacing: Space.m) {
                Text(moment.headlinePrompt)
                    .font(DashFont.caption)
                    .foregroundStyle(Ink.secondary)
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: Space.s) {
                        metricPill("Readiness", value: "\(today.readiness)", ink: Metric.readinessInk)
                        metricPill("Sleep", value: "\(today.sleep)", ink: Metric.sleepInk)
                        metricPill("Activity", value: "\(today.activity)", ink: Metric.activityInk)
                    }
                } else {
                    HStack(spacing: Space.xl) {
                        metricPill("Readiness", value: "\(today.readiness)", ink: Metric.readinessInk)
                        metricPill("Sleep", value: "\(today.sleep)", ink: Metric.sleepInk)
                        metricPill("Activity", value: "\(today.activity)", ink: Metric.activityInk)
                    }
                }
                Text(moment == .evening
                     ? (AmbientLook.eveningRecap(steps: today.steps, readiness: today.readiness, usual: nil) ?? today.headline)
                     : today.headline)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var tourFoldedRows: some View {
        let today = data.today
        let activityInProgress = moment == .morning || moment == .day
        let summaries: [String: String] = [
            "Readiness": CardFolding.scoreSummary(score: today.readiness, label: Wording.band(today.readiness).rawValue),
            "Sleep": CardFolding.scoreSummary(score: today.sleep, label: Wording.band(today.sleep).rawValue),
            "Activity": CardFolding.scoreSummary(
                score: today.activity,
                label: activityInProgress ? "In progress" : Wording.band(today.activity).rawValue,
                inProgress: activityInProgress
            ),
            "night": CardFolding.nightSummary(asleepMinutes: today.asleepMinutes, inBedMinutes: today.inBedMinutes) ?? "",
            "vitals": CardFolding.vitalsSummary(restingHR: Double(today.restingHR), hrv: Double(today.hrv)) ?? "",
            "activity": CardFolding.stepsSummary(today.steps) ?? "",
            "day": CardFolding.throughTheDaySummary(
                stressCount: today.stressCount,
                hrvCount: today.hrvCount,
                tempCount: today.tempCount
            ) ?? "",
            "timeline": CardFolding.timelineSummary(hasSleep: true, activeHours: today.activeHours) ?? "",
        ]
        return DashCard(title: "Today's cards") {
            VStack(alignment: .leading, spacing: Space.s) {
                ForEach(CardFolding.cards, id: \.key) { item in
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(DashFont.body.weight(.medium))
                                .foregroundStyle(Ink.primary)
                            if let summary = summaries[item.key], !summary.isEmpty {
                                Text(summary)
                                    .font(DashFont.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(Ink.secondary)
                            }
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                            Text(item.title)
                                .font(DashFont.body)
                                .foregroundStyle(Ink.primary)
                            Spacer(minLength: Space.s)
                            if let summary = summaries[item.key], !summary.isEmpty {
                                Text(summary)
                                    .font(DashFont.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(Ink.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func metricPill(_ title: String, value: String, ink: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title2.bold())
                .monospacedDigit()
                .foregroundStyle(ink)
            Text(title)
                .font(DashFont.caption)
                .foregroundStyle(Ink.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
