// VilyaMac: native macOS 14+ menu-bar and dashboard companion app powered by RingKit + RingDiaryCore.
// iPhone is the single Bluetooth collector; VilyaMac reads iPhone backups read-only with live folder
// watching, native Dark Mode, Daily Tags, Weekly Review, Swift Charts trends, and Doctor Report export.
import AppKit
import Charts
import RingDiaryCore
import RingKit
import RingReport
import RingScores
import SwiftUI
import VilyaMacCore

enum MacSection: String, CaseIterable, Identifiable {
    case today = "Today"
    case trends = "Trends & Weekly"
    case tags = "Daily Tags"
    case nights = "Nights"
    case report = "Doctor Report"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .today: return "sun.max"
        case .trends: return "chart.line.uptrend.xyaxis"
        case .tags: return "tag"
        case .nights: return "moon.stars"
        case .report: return "doc.text"
        }
    }
}

@main
struct VilyaMacApp: App {
    @StateObject private var store = MacDashboardStore()
    @AppStorage("vilya.mac.appearance") private var appearanceRaw = MacAppearance.system.rawValue

    private var appearance: MacAppearance {
        MacAppearance(rawValue: appearanceRaw) ?? .system
    }

    var body: some Scene {
        WindowGroup("Vilya", id: "dashboard") {
            MacDashboardRootView(store: store, appearanceRaw: $appearanceRaw)
                .preferredColorScheme(appearance.colorScheme)
                .frame(minWidth: 880, minHeight: 620)
        }
        .defaultSize(width: 1060, height: 740)

        MenuBarExtra {
            MacMenuBarPopover(store: store)
                .preferredColorScheme(appearance.colorScheme)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "circle.circle")
                Text(store.menuBarScoreText)
                    .monospacedDigit()
            }
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - Menu Bar Popover

struct MacMenuBarPopover: View {
    @ObservedObject var store: MacDashboardStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Vilya")
                        .font(.headline)
                    Text(store.latestDay?.id ?? "No data")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(store.mode.label)
                    .font(.caption2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }

            if let snap = store.latestDay {
                let s = snap.dashboard.scores
                HStack(spacing: 12) {
                    miniPill("Readiness", s.readiness.score, MacPalette.readiness)
                    miniPill("Sleep", s.sleep.score, MacPalette.sleep)
                    miniPill("Activity", s.activity.score, MacPalette.activity)
                }
                if let drift = snap.dashboard.drift {
                    Label(drift.headline, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(MacPalette.driftTint)
                }
                if !snap.noteText.isEmpty {
                    Text(snap.noteText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
            } else if let err = store.statusError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack {
                Button("Open Dashboard") {
                    openWindow(id: "dashboard")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(.borderedProminent)
                Spacer()
                Button("Reload") {
                    store.reload()
                }
                Button("Quit") {
                    NSApp.terminate(nil)
                }
            }
        }
        .padding(14)
        .frame(width: 310)
    }

    private func miniPill(_ label: String, _ value: Int?, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value.map(String.init) ?? "–")
                .font(.title3.bold().monospacedDigit())
                .foregroundStyle(color)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Main Dashboard Window

struct MacDashboardRootView: View {
    @ObservedObject var store: MacDashboardStore
    @Binding var appearanceRaw: String
    @State private var section: MacSection = .today

    var body: some View {
        NavigationSplitView {
            List(MacSection.allCases, selection: $section) { item in
                Label(item.rawValue, systemImage: item.symbol)
                    .tag(item)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Divider()
                    Text("Source: \(store.resolvedFileName)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Button("Open iPhone Backups Folder…") {
                        chooseSource(canChooseDirectories: true, canChooseFiles: true)
                    }
                    .controlSize(.small)
                    HStack(spacing: 6) {
                        Button("Demo") { store.loadDemo(includeDrift: false) }
                            .controlSize(.small)
                        Button("Demo + Drift") { store.loadDemo(includeDrift: true) }
                            .controlSize(.small)
                    }
                }
                .padding(12)
            }
        } detail: {
            Group {
                switch section {
                case .today:
                    MacTodayView(store: store)
                case .trends:
                    MacTrendsAndWeeklyView(store: store)
                case .tags:
                    MacDailyTagsView(store: store)
                case .nights:
                    MacNightsView(store: store)
                case .report:
                    MacReportExportView(store: store)
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .automatic) {
                    if !store.days.isEmpty {
                        Picker("Day", selection: Binding(
                            get: { store.selectedDay?.id ?? "" },
                            set: { store.selectedDayISO = $0 }
                        )) {
                            ForEach(store.days.reversed()) { snap in
                                Text(snap.id).tag(snap.id)
                            }
                        }
                        .frame(width: 135)
                    }

                    Picker("Appearance", selection: $appearanceRaw) {
                        ForEach(MacAppearance.allCases) { a in
                            Text(a.rawValue).tag(a.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 175)

                    Button {
                        store.reload()
                    } label: {
                        Label("Reload", systemImage: "arrow.clockwise")
                    }
                }
            }
        }
    }

    private func chooseSource(canChooseDirectories: Bool, canChooseFiles: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = canChooseDirectories
        panel.canChooseFiles = canChooseFiles
        panel.allowsMultipleSelection = false
        panel.message = "Choose your iPhone backups folder (for live reload) or a local ring.db / .db.gz file."
        if panel.runModal() == .OK, let url = panel.url {
            store.loadPath(url)
        }
    }
}

// MARK: - Today Tab

struct MacTodayView: View {
    @ObservedObject var store: MacDashboardStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let err = store.statusError {
                    MacCard {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(MacPalette.driftTint)
                    }
                }

                if let snap = store.selectedDay {
                    let d = snap.dashboard
                    let s = d.scores
                    let m = s.metrics

                    // Hero scores
                    MacCard("Scores — \(snap.id)") {
                        HStack(alignment: .top, spacing: 24) {
                            ScoreRingView(title: "Readiness", score: s.readiness.score,
                                          subtitle: d.insights.readiness, color: MacPalette.readiness)
                            Spacer()
                            ScoreRingView(title: "Sleep", score: s.sleep.score,
                                          subtitle: d.insights.sleep, color: MacPalette.sleep)
                            Spacer()
                            ScoreRingView(title: "Activity", score: s.activity.score,
                                          subtitle: d.insights.activity, color: MacPalette.activity)
                        }
                        .padding(.vertical, 6)
                    }

                    // Early-warning body drift nudge
                    if let drift = d.drift {
                        MacCard("Early-warning nudge") {
                            Label(drift.headline, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(MacPalette.driftTint)
                                .font(.subheadline.weight(.semibold))
                            ForEach(drift.signals, id: \.self) { sig in
                                Text("• \(sig.words)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            if !drift.doctorLine.isEmpty {
                                Text(drift.doctorLine)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    // Morning note
                    if !snap.noteText.isEmpty {
                        MacCard("Morning note") {
                            Text(snap.noteText)
                                .font(.body)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    // Overnight vitals & sleep stages
                    HStack(alignment: .top, spacing: 16) {
                        MacCard("Overnight vitals") {
                            vitalRow("Resting HR", m.restingHR.map { String(format: "%.0f bpm", $0) } ?? "–")
                            vitalRow("HRV", m.hrvNight.map { String(format: "%.0f ms", $0) } ?? "–")
                            vitalRow("Skin Temp", m.tempNight.map { String(format: "%.1f °C", $0) } ?? "–")
                            vitalRow("SpO2", m.spo2Night.map { String(format: "%.0f %%", $0) } ?? "–")
                            vitalRow("Steps", m.steps.map { "\(Wording.steps($0) ?? "\($0)")" } ?? "–")
                        }

                        MacCard("Sleep stages") {
                            if d.stageTotals.isEmpty {
                                Text("No sleep record for this day.")
                                    .foregroundStyle(.secondary)
                            } else {
                                let totalMins = max(1, d.stageTotals.reduce(0) { $0 + $1.minutes })
                                GeometryReader { geo in
                                    HStack(spacing: 2) {
                                        ForEach(d.stageTotals, id: \.stage) { item in
                                            RoundedRectangle(cornerRadius: 4)
                                                .fill(stageColor(item.stage))
                                                .frame(width: max(4, geo.size.width * CGFloat(item.minutes) / CGFloat(totalMins)))
                                        }
                                    }
                                }
                                .frame(height: 18)

                                ForEach(d.stageTotals, id: \.stage) { item in
                                    HStack {
                                        Circle().fill(stageColor(item.stage)).frame(width: 8, height: 8)
                                        Text(item.stage.capitalized)
                                        Spacer()
                                        Text(Scores.hm(item.minutes))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                    .font(.subheadline)
                                }
                            }
                        }
                    }

                    // Battery summary
                    if let bat = store.battery {
                        MacCard("Ring battery (from iPhone syncs)") {
                            HStack(spacing: 24) {
                                vitalColumn("Last level", bat.lastPercent.map { "\($0)%" } ?? "–")
                                vitalColumn("Drain rate", bat.projection.ratePercentPerHour.map { String(format: "%.2f %%/h", $0) } ?? "–")
                                vitalColumn("Est. left", bat.projection.daysLeft.map { String(format: "%.1f days", $0) } ?? "–")
                            }
                        }
                    }

                    Text("iPhone is the single Bluetooth collector. VilyaMac reads your backups folder read-only and makes zero network requests. \(Wording.notMedical)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(22)
        }
        .navigationTitle("Today")
    }

    private func vitalRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.medium).monospacedDigit()
        }
        .font(.subheadline)
    }

    private func vitalColumn(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold().monospacedDigit())
        }
    }

    private func stageColor(_ stage: String) -> Color {
        switch stage {
        case "deep": return MacPalette.deep
        case "rem": return MacPalette.rem
        case "light": return MacPalette.light
        case "awake": return MacPalette.awake
        default: return .gray
        }
    }
}

// MARK: - Trends & Weekly Review Tab

struct MacTrendsAndWeeklyView: View {
    @ObservedObject var store: MacDashboardStore
    @State private var rangeDays = 30

    private var shown: [MacDaySnapshot] {
        Array(store.days.suffix(rangeDays))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let review = store.weekReview {
                    MacCard("Weekly Review — \(WeekReviewWording.range(review))") {
                        Text(WeekReviewWording.headline(review))
                            .font(.subheadline.weight(.semibold))
                        Text(WeekReviewWording.coverage(review))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        let rows = WeekReviewWording.mainRows(review)
                        ForEach(rows, id: \.id) { row in
                            HStack(alignment: .firstTextBaseline) {
                                Text(row.title)
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(row.value).monospacedDigit()
                                    if !row.caption.isEmpty {
                                        Text(row.caption).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(row.spoken)
                            Divider()
                        }
                    }
                }

                Picker("Window", selection: $rangeDays) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                }
                .pickerStyle(.segmented)
                .frame(width: 220)

                MacCard("Scores (\(rangeDays) days)") {
                    Chart {
                        ForEach(shown) { snap in
                            if let r = snap.dashboard.scores.readiness.score {
                                LineMark(x: .value("Day", snap.id), y: .value("Score", r), series: .value("Metric", "Readiness"))
                                    .foregroundStyle(MacPalette.readiness)
                            }
                            if let sl = snap.dashboard.scores.sleep.score {
                                LineMark(x: .value("Day", snap.id), y: .value("Score", sl), series: .value("Metric", "Sleep"))
                                    .foregroundStyle(MacPalette.sleep)
                            }
                            if let a = snap.dashboard.scores.activity.score {
                                LineMark(x: .value("Day", snap.id), y: .value("Score", a), series: .value("Metric", "Activity"))
                                    .foregroundStyle(MacPalette.activity)
                            }
                        }
                    }
                    .chartYScale(domain: 0...100)
                    .chartXAxis(.hidden)
                    .frame(height: 210)
                }

                HStack(spacing: 16) {
                    MacCard("Resting HR (bpm)") {
                        Chart(shown) { snap in
                            if let hr = snap.dashboard.scores.metrics.restingHR {
                                LineMark(x: .value("Day", snap.id), y: .value("bpm", hr))
                                    .foregroundStyle(MacPalette.heart)
                            }
                        }
                        .chartXAxis(.hidden)
                        .frame(height: 150)
                    }
                    MacCard("Overnight HRV (ms)") {
                        Chart(shown) { snap in
                            if let hrv = snap.dashboard.scores.metrics.hrvNight {
                                LineMark(x: .value("Day", snap.id), y: .value("ms", hrv))
                                    .foregroundStyle(MacPalette.readiness)
                            }
                        }
                        .chartXAxis(.hidden)
                        .frame(height: 150)
                    }
                }
            }
            .padding(22)
        }
        .navigationTitle("Trends & Weekly")
    }
}

// MARK: - Daily Tags Tab

struct MacDailyTagsView: View {
    @ObservedObject var store: MacDashboardStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let snap = store.selectedDay {
                    let active = store.tagLog.tags(on: snap.id)
                    let isNothing = store.tagLog.isNothing(on: snap.id)

                    MacCard("Daily Tags — \(snap.id)") {
                        Text(TagComparison.prompt(day: snap.id))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], spacing: 10) {
                            ForEach(TagKind.allCases, id: \.self) { tag in
                                let selected = active.contains(tag)
                                Button {
                                    store.toggleTag(tag, on: snap.id)
                                } label: {
                                    Label(tag.label, systemImage: tag.symbol)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                }
                                .buttonStyle(.bordered)
                                .tint(selected ? MacPalette.readiness : .secondary)
                            }

                            Button {
                                store.toggleNothingToTag(on: snap.id)
                            } label: {
                                Label(DayTagLog.nothingLabel, systemImage: "minus.circle")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                            }
                            .buttonStyle(.bordered)
                            .tint(isNothing ? .primary : .secondary)
                        }
                    }

                    MacCard("Your patterns (last \(TagComparison.windowDays) days)") {
                        if store.tagRows.isEmpty {
                            Text(store.tagProgressLine.isEmpty ? "Tag days to compare against your own following nights." : store.tagProgressLine)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(store.tagRows, id: \.tag) { row in
                                VStack(alignment: .leading, spacing: 4) {
                                    Label(row.tag.label, systemImage: row.tag.symbol)
                                        .font(.subheadline.weight(.semibold))
                                    ForEach(row.comparisons, id: \.measure) { cmp in
                                        Text("• \(TagComparison.sentence(cmp))")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Divider()
                            }
                        }
                        Text(TagComparison.footer)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(22)
        }
        .navigationTitle("Daily Tags")
    }
}

// MARK: - Nights Table Tab

struct MacNightsView: View {
    @ObservedObject var store: MacDashboardStore

    var body: some View {
        Table(store.days.reversed()) {
            TableColumn("Date") { Text($0.id).monospacedDigit() }
            TableColumn("Readiness") { Text($0.dashboard.scores.readiness.score.map(String.init) ?? "–").monospacedDigit() }
            TableColumn("Sleep") { Text($0.dashboard.scores.sleep.score.map(String.init) ?? "–").monospacedDigit() }
            TableColumn("Activity") { Text($0.dashboard.scores.activity.score.map(String.init) ?? "–").monospacedDigit() }
            TableColumn("RHR") { Text($0.dashboard.scores.metrics.restingHR.map { String(format: "%.0f", $0) } ?? "–").monospacedDigit() }
            TableColumn("HRV") { Text($0.dashboard.scores.metrics.hrvNight.map { String(format: "%.0f", $0) } ?? "–").monospacedDigit() }
            TableColumn("Temp") { Text($0.dashboard.scores.metrics.tempNight.map { String(format: "%.1f °C", $0) } ?? "–").monospacedDigit() }
            TableColumn("Steps") { Text($0.dashboard.scores.metrics.steps.map(String.init) ?? "–").monospacedDigit() }
        }
        .navigationTitle("Nights (\(store.days.count))")
    }
}

// MARK: - Doctor Report Export Tab

struct MacReportExportView: View {
    @ObservedObject var store: MacDashboardStore
    @State private var length: ReportLength = .days30
    @State private var nameLabel = ""
    @State private var exportedFiles: [URL] = []
    @State private var exportError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                MacCard("Export Doctor Report & Plain Data") {
                    Text("Generates the exact same PDF summary, FHIR R4 JSON bundle, CSV, and JSON files as the iPhone app via RingReport — completely offline.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Picker("Window", selection: $length) {
                        ForEach(ReportLength.allCases, id: \.self) { l in
                            Text(l.label).tag(l)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 280)

                    TextField("Optional name on report (leave blank to omit)", text: $nameLabel)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 360)

                    Button("Export to Folder…") {
                        exportReport()
                    }
                    .buttonStyle(.borderedProminent)

                    if let exportError {
                        Text(exportError).foregroundStyle(.red).font(.caption)
                    }
                    if !exportedFiles.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Exported:")
                                .font(.caption.weight(.semibold))
                            ForEach(exportedFiles, id: \.self) { file in
                                Text("• \(file.lastPathComponent)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .padding(22)
        }
        .navigationTitle("Doctor Report")
    }

    private func exportReport() {
        exportError = nil
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        do {
            let trimmed = nameLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            exportedFiles = try store.exportDoctorReport(to: dir, length: length, label: trimmed.isEmpty ? nil : trimmed)
        } catch {
            exportError = error.localizedDescription
        }
    }
}
