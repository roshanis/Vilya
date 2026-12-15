// VilyaMacCore: shared Apple-platform state store for the macOS menu-bar and dashboard app.
// Reads iPhone backups or a local ring.db strictly read-only, runs the exact same RingKit scores
// and RingDiaryCore Daily Tags + Weekly Review engines as iOS, and makes zero network or BLE calls.
import Foundation
import RingDiaryCore
import RingKit
import RingReport
import RingScores
import RingStore
import RingTime
import VilyaCLICore

public enum MacSourceMode: Equatable, Sendable {
    case demo(includeDrift: Bool)
    case path(URL)

    public var label: String {
        switch self {
        case .demo(let drift):
            return drift ? "Demo Data (Body Drift)" : "Demo Data"
        case .path(let url):
            return url.lastPathComponent
        }
    }
}

public struct MacDaySnapshot: Identifiable, Equatable, Sendable {
    public var id: String { day.iso }
    public var day: RingDay
    public var dashboard: DashboardDay
    public var noteText: String

    public init(day: RingDay, dashboard: DashboardDay, noteText: String) {
        self.day = day
        self.dashboard = dashboard
        self.noteText = noteText
    }
}

@MainActor
public final class MacDashboardStore: ObservableObject {
    @Published public private(set) var mode: MacSourceMode = .demo(includeDrift: false)
    @Published public private(set) var resolvedFileName: String = "Synthetic 35-day sample"
    @Published public private(set) var days: [MacDaySnapshot] = []
    @Published public var selectedDayISO: String?
    @Published public private(set) var battery: BatteryOverview?
    @Published public private(set) var sleepBalance: RingScores.SleepBalance?
    @Published public private(set) var weekReview: WeekReview?
    @Published public private(set) var tagLog: DayTagLog = DayTagLog()
    @Published public private(set) var tagRows: [TagComparison.Row] = []
    @Published public private(set) var tagProgressLine: String = ""
    @Published public private(set) var lastLoadedAt: Date?
    @Published public private(set) var statusError: String?

    private let watcher: FolderWatcher
    private let tagsURL: URL
    private var tagFileContents: DayTagFile.Contents = .none
    private var openSnapshot: OpenedRingSnapshot?
    private var demoHistory: RingHistory?

    public init(tagsDirectory: URL? = nil, watchDebounceSeconds: TimeInterval = 0.6) {
        self.watcher = FolderWatcher(debounceSeconds: watchDebounceSeconds)
        let dir = tagsDirectory ?? Self.defaultAppSupportDir()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.tagsURL = dir.appendingPathComponent(DayTagFile.name)
        loadTagsFromDisk()
        loadDemo(includeDrift: false)
    }

    public static func defaultAppSupportDir() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("VilyaMac", isDirectory: true)
    }

    /// Currently selected day snapshot, falling back to the latest day.
    public var selectedDay: MacDaySnapshot? {
        if let iso = selectedDayISO, let found = days.first(where: { $0.id == iso }) {
            return found
        }
        return days.last
    }

    /// Most recent day snapshot (for the Menu Bar Extra).
    public var latestDay: MacDaySnapshot? { days.last }

    /// Compact menu-bar label (e.g. "86" or "–").
    public var menuBarScoreText: String {
        if let score = latestDay?.dashboard.scores.readiness.score {
            return "\(score)"
        }
        return "–"
    }

    // MARK: - Loading sources

    public func loadDemo(includeDrift: Bool = false) {
        watcher.stop()
        openSnapshot = nil
        mode = .demo(includeDrift: includeDrift)
        statusError = nil
        do {
            let endDay = RingDay(iso: "2026-12-14")!
            let history = try SyntheticRingData.inMemory(days: 35, endDay: endDay, includeDrift: includeDrift)
            demoHistory = history
            resolvedFileName = includeDrift ? "Synthetic 35-day sample (body drift)" : "Synthetic 35-day sample"
            try populate(from: history, endDay: endDay)
        } catch {
            statusError = error.localizedDescription
        }
    }

    /// Opens a user-chosen local `ring.db`, `.db.gz`, or iPhone backups folder read-only and starts
    /// live folder watching so new iCloud Drive backups automatically trigger a refresh.
    public func loadPath(_ url: URL) {
        mode = .path(url)
        demoHistory = nil
        reloadPath(url)
        watcher.watch(url) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, case .path(let watched) = self.mode else { return }
                self.reloadPath(watched)
            }
        }
    }

    public func reload() {
        switch mode {
        case .demo(let drift):
            loadDemo(includeDrift: drift)
        case .path(let url):
            reloadPath(url)
        }
    }

    private func reloadPath(_ url: URL) {
        statusError = nil
        do {
            let snap = try BackupSource.openReadOnly(at: url.path)
            openSnapshot = snap
            resolvedFileName = snap.sourceURL.lastPathComponent
            guard let endDay = snap.latestDay else {
                days = []
                battery = nil
                sleepBalance = nil
                weekReview = nil
                statusError = "No recorded nights or samples found in \(snap.sourceURL.lastPathComponent)."
                lastLoadedAt = Date()
                return
            }
            try populate(from: snap.history, endDay: endDay)
        } catch {
            statusError = error.localizedDescription
        }
    }

    private func populate(from history: RingHistory, endDay: RingDay) throws {
        let dashDays = try history.dashboardDays(through: endDay, count: 35)
        let reports = try history.reports(through: endDay, count: 35)
        let notesByDay = Dictionary(uniqueKeysWithValues: reports.map { ($0.scores.date, $0.noteText) })

        let snapshots = dashDays.map { d in
            MacDaySnapshot(day: d.date, dashboard: d, noteText: notesByDay[d.date] ?? "")
        }
        days = snapshots
        if selectedDayISO == nil || !snapshots.contains(where: { $0.id == selectedDayISO }) {
            selectedDayISO = snapshots.last?.id
        }

        let nowMin = WallMinute(day: endDay, hour: 8, minute: 0) ?? endDay.midnight
        battery = try history.batteryOverview(through: endDay, count: 30, now: nowMin)
        sleepBalance = try history.sleepBalance(for: endDay)
        weekReview = computeWeekReview(snapshots: snapshots, endDay: endDay)
        recomputeTagComparisons()
        lastLoadedAt = Date()
    }

    // MARK: - Weekly Review (shared RingDiaryCore engine)

    private func computeWeekReview(snapshots: [MacDaySnapshot], endDay: RingDay) -> WeekReview? {
        guard let weekEndISO = WeekReview.weekEnd(today: endDay.iso) else { return nil }
        let weekDays: [WeekDay] = snapshots.map { snap in
            let d = snap.dashboard
            let s = d.scores
            let m = s.metrics
            let nightMinutes = m.sleep.map { $0.end.minutes(since: $0.start) }
            let startMin = m.sleep.map { $0.start.hour * 60 + $0.start.minute }
            let endMin = m.sleep.map { $0.end.hour * 60 + $0.end.minute }
            let stages = Dictionary(uniqueKeysWithValues: d.stageTotals.map { ($0.stage, $0.minutes) })
            let learning = s.readiness.ranges.map {
                $0.hrv.state == .learning || $0.restingHR.state == .learning
            } ?? false
            return WeekDay(
                iso: snap.id,
                hasData: d.hasData,
                sleep: s.sleep.score,
                readiness: s.readiness.score,
                readinessCalibrating: s.readiness.calibrating,
                readinessLearning: learning,
                activity: s.activity.score,
                steps: m.steps,
                restingHR: m.restingHR,
                hrvNight: m.hrvNight,
                nightMinutes: nightMinutes,
                nightStartMinute: startMin,
                nightEndMinute: endMin,
                stageMinutes: stages
            )
        }
        return WeekReview.compute(
            weekEnd: weekEndISO,
            days: weekDays,
            regularity: sleepBalance?.regularity,
            regularityNights: sleepBalance?.nights ?? 0
        )
    }

    // MARK: - Daily Tags (shared RingDiaryCore engine)

    public func toggleTag(_ tag: TagKind, on dayISO: String) {
        tagLog.toggle(tag, on: dayISO)
        persistTags()
        recomputeTagComparisons()
    }

    public func toggleNothingToTag(on dayISO: String) {
        tagLog.toggleNothing(on: dayISO)
        persistTags()
        recomputeTagComparisons()
    }

    private func loadTagsFromDisk() {
        let contents = DayTagFile.read(tagsURL)
        tagFileContents = contents
        tagLog = contents.shownLog ?? DayTagLog()
    }

    private func persistTags() {
        do {
            try DayTagFile.save(tagLog, to: tagsURL, was: tagFileContents)
            tagFileContents = .log(tagLog)
        } catch {
            statusError = TagComparison.saveFailed
        }
    }

    private func recomputeTagComparisons() {
        guard let todayISO = days.last?.id else {
            tagRows = []
            tagProgressLine = ""
            return
        }
        let nights: [TagComparison.Night] = days.map { snap in
            let m = snap.dashboard.scores.metrics
            let inBed = m.sleep.map { $0.end.minutes(since: $0.start) }
            return TagComparison.Night(day: snap.id, inBedMinutes: inBed, restingHR: m.restingHR)
        }
        tagRows = TagComparison.rows(log: tagLog, nights: nights, today: todayISO, lastNightIn: true)
        let prog = TagComparison.progress(log: tagLog, nights: nights, today: todayISO, lastNightIn: true)
        tagProgressLine = TagComparison.progressLine(days: prog.days, tags: prog.tags)
    }

    // MARK: - Doctor Report Export (shared RingReport engine)

    public func exportDoctorReport(to directory: URL, length: ReportLength, label: String? = nil) throws -> [URL] {
        guard let history = openSnapshot?.history ?? demoHistory,
              let endDay = days.last?.day else {
            throw BackupSourceError.unreadable("no data loaded")
        }
        let window = ReportWindow(lastDay: endDay, length: length)
        let made = WallMinute(day: endDay, hour: 8, minute: 0) ?? endDay.midnight
        let report = try DoctorReport.build(window: window, made: made, name: label) { day in
            try history.metrics(for: day)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let pdfURL = directory.appendingPathComponent("\(report.fileStem).pdf")
        let fhirURL = directory.appendingPathComponent("\(report.fileStem).fhir.json")
        let csvURL = directory.appendingPathComponent("\(DataExport.fileStem(report)).csv")
        let jsonURL = directory.appendingPathComponent("\(DataExport.fileStem(report)).json")

        try Data(ReportPDF.bytes(report)).write(to: pdfURL)
        let offsetSeconds: (WallMinute) -> Int = { _ in TimeZone.current.secondsFromGMT() }
        try Data(FHIRReport.json(report, seed: "vilya-mac-\(endDay.iso)", offsetSeconds: offsetSeconds).utf8).write(to: fhirURL)
        try Data(try DataExport.csv(report).utf8).write(to: csvURL)
        try Data(try DataExport.json(report).utf8).write(to: jsonURL)
        return [pdfURL, fhirURL, csvURL, jsonURL]
    }
}
