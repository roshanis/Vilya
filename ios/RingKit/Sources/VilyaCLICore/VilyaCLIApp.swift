// VilyaCLICore: native Swift CLI operating directly on RingKit SQLite databases and iPhone backups.
// The iPhone app is the single Bluetooth collector; this CLI reads, inspects, backs up, reparses,
// imports, and exports doctor reports without touching Bluetooth or Python.
import Foundation
import RingKit
import RingReport
import RingScores
import RingStore
import RingTime

public struct CLIResult: Equatable, Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String

    public init(exitCode: Int32 = 0, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum VilyaCLIApp {
    public static let version = "0.2.0"

    public static func run(arguments: [String]) -> CLIResult {
        let args = Array(arguments.dropFirst())
        guard let cmd = args.first else {
            return CLIResult(exitCode: 0, stdout: usageText())
        }
        let rest = Array(args.dropFirst())
        switch cmd {
        case "help", "-h", "--help":
            return CLIResult(exitCode: 0, stdout: usageText())
        case "version", "-v", "--version":
            return CLIResult(exitCode: 0, stdout: "vilya-cli \(version) (RingKit)\n")
        case "summary":
            return runSummary(rest)
        case "nights":
            return runNights(rest)
        case "reparse":
            return runReparse(rest)
        case "import":
            return runImport(rest)
        case "backup":
            return runBackup(rest)
        case "report":
            return runReport(rest)
        case "demo":
            return runDemo(rest)
        default:
            return CLIResult(exitCode: 2, stderr: "Unknown command '\(cmd)'. Run `vilya-cli help` for usage.\n")
        }
    }

    public static func usageText() -> String {
        """
        vilya-cli \(version) — native Swift toolkit on RingKit (iPhone is the single BLE collector)

        USAGE:
          vilya-cli summary (--db PATH | --backups DIR) [--day YYYY-MM-DD] [--json]
          vilya-cli nights  (--db PATH | --backups DIR) [--days N]
          vilya-cli reparse --db PATH
          vilya-cli import  --db PATH --from BACKUP_PATH
          vilya-cli backup  --db PATH --out OUTPUT_FILE
          vilya-cli report  (--db PATH | --backups DIR) --out-dir DIR [--days 30|60|90] [--name LABEL]
          vilya-cli demo    [--days N] [--drift] [--json] [--write-db PATH]
          vilya-cli version

        No Bluetooth commands are sent by vilya-cli; sync the ring on iPhone and point --backups at your
        iCloud Drive backups folder or pass a local SQLite copy via --db.
        """
    }

    // MARK: - Argument helpers

    private static func value(of flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func hasFlag(_ flag: String, in args: [String]) -> Bool {
        args.contains(flag)
    }

    private static func openSnapshot(from args: [String]) throws -> OpenedRingSnapshot {
        if let db = value(of: "--db", in: args) {
            return try BackupSource.openReadOnly(at: db)
        }
        if let dir = value(of: "--backups", in: args) {
            return try BackupSource.openReadOnly(at: dir)
        }
        throw BackupSourceError.unreadable("pass --db PATH or --backups DIR")
    }

    // MARK: - Subcommands

    private static func runSummary(_ args: [String]) -> CLIResult {
        do {
            let snap = try openSnapshot(from: args)
            let day: RingDay
            if let iso = value(of: "--day", in: args) {
                guard let parsed = RingDay(iso: iso) else {
                    return CLIResult(exitCode: 2, stderr: "Invalid --day '\(iso)' (expected YYYY-MM-DD).\n")
                }
                day = parsed
            } else if let latest = snap.latestDay {
                day = latest
            } else {
                return CLIResult(exitCode: 0, stdout: "No readings found in \(snap.sourceURL.lastPathComponent).\n")
            }
            let report = try snap.history.report(for: day)
            let drift = try snap.history.bodyDrift(for: day)
            let nowMin = WallMinute(day: day, hour: 8, minute: 0) ?? day.midnight
            let battery = try snap.history.batteryProjection(now: nowMin)
            let output = hasFlag("--json", in: args)
                ? formatSummaryJSON(report: report, drift: drift, battery: battery, source: snap.sourceURL.lastPathComponent)
                : formatSummaryText(report: report, drift: drift, battery: battery, source: snap.sourceURL.lastPathComponent)
            return CLIResult(exitCode: 0, stdout: output)
        } catch {
            return CLIResult(exitCode: 1, stderr: "\(error.localizedDescription)\n")
        }
    }

    private static func runNights(_ args: [String]) -> CLIResult {
        do {
            let snap = try openSnapshot(from: args)
            let count = max(1, min(Int(value(of: "--days", in: args) ?? "") ?? 7, 90))
            guard let endDay = snap.latestDay else {
                return CLIResult(exitCode: 0, stdout: "No nights recorded in \(snap.sourceURL.lastPathComponent).\n")
            }
            let reports = try snap.history.reports(through: endDay, count: count)
            var lines: [String] = []
            lines.append("DATE        READY  SLEEP  ACT   ASLEEP   RHR    HRV   TEMP    STEPS")
            for r in reports {
                let s = r.scores
                let m = s.metrics
                let ready = s.readiness.score.map { String(format: "%3d", $0) } ?? "  -"
                let sleep = s.sleep.score.map { String(format: "%3d", $0) } ?? "  -"
                let act = s.activity.score.map { String(format: "%3d", $0) } ?? "  -"
                let asleep: String = {
                    guard let sl = m.sleep else { return "     -" }
                    let mins = sl.stages.filter { $0.stage != "awake" && ["light", "deep", "rem"].contains($0.stage) }
                        .reduce(0) { $0 + $1.minutes }
                    let hm = Scores.hm(mins)
                    return String(repeating: " ", count: max(0, 6 - hm.count)) + hm
                }()
                let rhr = m.restingHR.map { String(format: "%4.0f", $0) } ?? "   -"
                let hrv = m.hrvNight.map { String(format: "%4.0f", $0) } ?? "   -"
                let temp = m.tempNight.map { String(format: "%5.1f", $0) } ?? "    -"
                let steps = m.steps.map { String(format: "%7d", $0) } ?? "      -"
                lines.append("\(s.date.iso)   \(ready)    \(sleep)   \(act)  \(asleep)  \(rhr)   \(hrv)  \(temp)  \(steps)")
            }
            return CLIResult(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")
        } catch {
            return CLIResult(exitCode: 1, stderr: "\(error.localizedDescription)\n")
        }
    }

    private static func runReparse(_ args: [String]) -> CLIResult {
        guard let dbPath = value(of: "--db", in: args) else {
            return CLIResult(exitCode: 2, stderr: "Usage: vilya-cli reparse --db PATH\n")
        }
        do {
            let history = try RingHistory(path: dbPath)
            let result = try history.reparse()
            let totalRows = result.totals.values.reduce(0, +)
            var out = "Reparsed \(dbPath): \(totalRows) derived rows across \(result.totals.count) kinds"
            if !result.errors.isEmpty {
                out += " (\(result.errors.count) errors)"
            }
            return CLIResult(exitCode: 0, stdout: out + "\n")
        } catch {
            return CLIResult(exitCode: 1, stderr: "Reparse failed: \(error)\n")
        }
    }

    private static func runImport(_ args: [String]) -> CLIResult {
        guard let dbPath = value(of: "--db", in: args), let fromPath = value(of: "--from", in: args) else {
            return CLIResult(exitCode: 2, stderr: "Usage: vilya-cli import --db PATH --from BACKUP_PATH\n")
        }
        do {
            let history = try RingHistory(path: dbPath)
            let now = WallMinute(instant: Date(), timeZone: .current) ?? RingDay(iso: "2026-12-14")!.midnight
            let report = try history.importPhoneBackup(atPath: fromPath, now: now)
            if report.alreadyImported {
                return CLIResult(exitCode: 0, stdout: "Backup already imported (\(report.sourceName)). Nothing changed.\n")
            }
            return CLIResult(exitCode: 0, stdout: "Imported \(report.rowsAdded) new rows from \(report.sourceName).\n")
        } catch {
            return CLIResult(exitCode: 1, stderr: "Import failed: \(error)\n")
        }
    }

    private static func runBackup(_ args: [String]) -> CLIResult {
        guard let dbPath = value(of: "--db", in: args), let outPath = value(of: "--out", in: args) else {
            return CLIResult(exitCode: 2, stderr: "Usage: vilya-cli backup --db PATH --out OUTPUT_FILE\n")
        }
        do {
            let history = try RingHistory(path: dbPath)
            let copy = try history.writeBackup(toPath: outPath)
            return CLIResult(exitCode: 0, stdout: "Wrote verified backup: \(copy.path) (\(copy.bytes) bytes, sha256=\(copy.sha256.prefix(12))…)\n")
        } catch {
            return CLIResult(exitCode: 1, stderr: "Backup failed: \(error)\n")
        }
    }

    private static func runReport(_ args: [String]) -> CLIResult {
        guard let outDir = value(of: "--out-dir", in: args) else {
            return CLIResult(exitCode: 2, stderr: "Usage: vilya-cli report (--db PATH | --backups DIR) --out-dir DIR [--days 30|60|90] [--name LABEL]\n")
        }
        let daysArg = Int(value(of: "--days", in: args) ?? "") ?? 30
        guard let length = ReportLength(rawValue: daysArg) else {
            return CLIResult(exitCode: 2, stderr: "Invalid --days '\(daysArg)': choose 30, 60, or 90.\n")
        }
        let name = value(of: "--name", in: args)
        do {
            let snap = try openSnapshot(from: args)
            guard let endDay = snap.latestDay else {
                return CLIResult(exitCode: 1, stderr: "No readings found to build a report.\n")
            }
            let window = ReportWindow(lastDay: endDay, length: length)
            let made = WallMinute(day: endDay, hour: 8, minute: 0) ?? endDay.midnight
            let report = try DoctorReport.build(window: window, made: made, name: name) { day in
                try snap.history.metrics(for: day)
            }
            let fm = FileManager.default
            let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
            try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)

            let stem = report.fileStem
            let pdfURL = dirURL.appendingPathComponent("\(stem).pdf")
            let fhirURL = dirURL.appendingPathComponent("\(stem).fhir.json")
            let csvURL = dirURL.appendingPathComponent("\(DataExport.fileStem(report)).csv")
            let jsonURL = dirURL.appendingPathComponent("\(DataExport.fileStem(report)).json")

            try Data(ReportPDF.bytes(report)).write(to: pdfURL)
            let offsetSeconds: (WallMinute) -> Int = { _ in TimeZone.current.secondsFromGMT() }
            let fhir = FHIRReport.json(report, seed: "vilya-cli-\(endDay.iso)", offsetSeconds: offsetSeconds)
            try Data(fhir.utf8).write(to: fhirURL)
            try Data(try DataExport.csv(report).utf8).write(to: csvURL)
            try Data(try DataExport.json(report).utf8).write(to: jsonURL)

            let msg = """
            Wrote doctor report and plain exports to \(dirURL.path):
              - \(pdfURL.lastPathComponent)
              - \(fhirURL.lastPathComponent)
              - \(csvURL.lastPathComponent)
              - \(jsonURL.lastPathComponent)
            """
            return CLIResult(exitCode: 0, stdout: msg + "\n")
        } catch {
            return CLIResult(exitCode: 1, stderr: "Report failed: \(error)\n")
        }
    }

    private static func runDemo(_ args: [String]) -> CLIResult {
        let days = Int(value(of: "--days", in: args) ?? "") ?? 35
        let drift = hasFlag("--drift", in: args)
        let endDay: RingDay
        if let iso = value(of: "--day", in: args) {
            guard let parsed = RingDay(iso: iso) else {
                return CLIResult(exitCode: 2, stderr: "Invalid --day '\(iso)' (expected YYYY-MM-DD).\n")
            }
            endDay = parsed
        } else {
            endDay = RingDay(iso: "2026-12-14")!
        }
        do {
            if let writePath = value(of: "--write-db", in: args) {
                try SyntheticRingData.writeDatabase(toPath: writePath, days: days, endDay: endDay, includeDrift: drift)
                return CLIResult(exitCode: 0, stdout: "Wrote \(days)-day synthetic database to \(writePath)\n")
            }
            let history = try SyntheticRingData.inMemory(days: days, endDay: endDay, includeDrift: drift)
            let report = try history.report(for: endDay)
            let bodyDrift = try history.bodyDrift(for: endDay)
            let battery = try history.batteryProjection(now: WallMinute(day: endDay, hour: 8, minute: 0)!)
            let output = hasFlag("--json", in: args)
                ? formatSummaryJSON(report: report, drift: bodyDrift, battery: battery, source: "synthetic-demo")
                : formatSummaryText(report: report, drift: bodyDrift, battery: battery, source: "synthetic-demo")
            return CLIResult(exitCode: 0, stdout: output)
        } catch {
            return CLIResult(exitCode: 1, stderr: "Demo failed: \(error)\n")
        }
    }

    // MARK: - Formatting

    private static func formatSummaryText(report: DayReport, drift: BodyDrift?, battery: BatteryProjection, source: String) -> String {
        let s = report.scores
        let m = s.metrics
        func fmtScore(_ v: Int?) -> String { v.map { "\($0)/100" } ?? "—" }
        var lines: [String] = []
        lines.append("Vilya Summary — \(s.date.iso) (\(source))")
        lines.append("  Readiness : \(fmtScore(s.readiness.score))  \(report.insights.readiness)")
        lines.append("  Sleep     : \(fmtScore(s.sleep.score))  \(report.insights.sleep)")
        lines.append("  Activity  : \(fmtScore(s.activity.score))  \(report.insights.activity)")
        if let rhr = m.restingHR { lines.append(String(format: "  Resting HR: %.0f bpm", rhr)) }
        if let hrv = m.hrvNight { lines.append(String(format: "  HRV       : %.0f ms", hrv)) }
        if let temp = m.tempNight { lines.append(String(format: "  Skin Temp : %.1f °C", temp)) }
        if let spo2 = m.spo2Night { lines.append(String(format: "  SpO2      : %.0f %%", spo2)) }
        if let steps = m.steps { lines.append("  Steps     : \(steps)") }
        if let rate = battery.ratePercentPerHour, let daysLeft = battery.daysLeft {
            lines.append(String(format: "  Battery   : %.2f %%/h (~%.1f days left)", rate, daysLeft))
        }
        if let drift {
            lines.append("  Nudge     : \(drift.headline)")
        }
        if !report.noteText.isEmpty {
            lines.append("")
            lines.append("Morning Note:")
            lines.append("  \(report.noteText)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private struct JSONSummaryPayload: Encodable {
        var source: String
        var date: String
        var readiness: Int?
        var sleep: Int?
        var activity: Int?
        var calibrating: Bool
        var restingHR: Double?
        var hrvNight: Double?
        var tempNight: Double?
        var spo2Night: Double?
        var steps: Int?
        var note: String
        var driftNights: Int?
        var batteryDaysLeft: Double?
    }

    private static func formatSummaryJSON(report: DayReport, drift: BodyDrift?, battery: BatteryProjection, source: String) -> String {
        let s = report.scores
        let m = s.metrics
        let payload = JSONSummaryPayload(
            source: source,
            date: s.date.iso,
            readiness: s.readiness.score,
            sleep: s.sleep.score,
            activity: s.activity.score,
            calibrating: s.readiness.calibrating,
            restingHR: m.restingHR,
            hrvNight: m.hrvNight,
            tempNight: m.tempNight,
            spo2Night: m.spo2Night,
            steps: m.steps,
            note: report.noteText,
            driftNights: drift?.nights,
            batteryDaysLeft: battery.daysLeft
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(payload), let str = String(data: data, encoding: .utf8) {
            return str + "\n"
        }
        return "{}\n"
    }
}
