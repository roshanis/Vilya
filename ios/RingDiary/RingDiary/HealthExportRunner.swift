import Foundation
import RingDiaryCore
import RingHealth
import RingKit

// The Apple Health export's worker, apart from the screens so it builds anywhere Foundation does: the
// runner that owns the ledger, the phone's time zone as RingHealth's zone rules, the version high-water
// mark in the app's settings storage, and a writer that refuses to call Health unless the app is on screen
// and the phone unlocked (and, for a run's writes, the switch is on). HealthExportModel (HealthExport.swift)
// decides when a run or a removal starts.

/// The phone's time zone as RingHealth's zone rules (`TimeZone.current` when the run starts).
struct PhoneZoneRules: ZoneRules {
    let zone: TimeZone

    var identifier: String { zone.identifier }

    func secondsFromGMT(atUnix: Int64) -> Int {
        zone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(atUnix)))
    }
}

/// The version high-water mark (`health.version-high`) in the app's settings storage.
struct DefaultsHighWater: VersionHighWater {
    static let key = "health.version-high"

    func load() -> Int64? {
        (UserDefaults.standard.object(forKey: Self.key) as? NSNumber)?.int64Value
    }

    func store(_ value: Int64) {
        UserDefaults.standard.set(NSNumber(value: value), forKey: Self.key)
    }
}

/// A writer that asks before every call to Health and throws instead of calling it when the answer is no.
/// `mayCall`, asked before `deleteAllFromThisApp` (the removal, which turns the switch off before it
/// deletes): the app is on screen and the phone unlocked. `mayWrite`, asked before every save and delete of
/// a run: the same, and the switch is still on, so turning the switch off during a run stops it. A run that
/// meets a no stops like any failed run (`HealthExporter.run`): the group in hand keeps its ledger marks,
/// and the next run that plans it writes it again. A call already sent to Health when the phone locks or
/// the switch goes off is not stopped.
struct ForegroundOnlyWriter: HealthWriting {
    struct NotInForeground: Error {}

    let base: any HealthWriting
    let mayCall: @Sendable () async -> Bool
    let mayWrite: @Sendable () async -> Bool
    /// Per-kind opt-in filter (Sleep / Steps independent switches in the Health card).
    /// Reads UserDefaults (`health.export-sleep`, `health.export-steps`), defaulting true when unset.
    var isKindEnabled: @Sendable (HealthKind) -> Bool = { kind in
        let key = kind == .sleep ? "health.export-sleep" : "health.export-steps"
        return (UserDefaults.standard.object(forKey: key) as? Bool) ?? true
    }

    func status(_ kind: HealthKind) -> HealthShareStatus {
        guard isKindEnabled(kind) else { return .refused }
        return base.status(kind)
    }

    func save(_ samples: [HealthSample]) async throws {
        guard await mayWrite() else { throw NotInForeground() }
        try await base.save(samples)
    }

    func delete(syncIDs: [String], kind: HealthKind) async throws -> Int {
        guard await mayWrite() else { throw NotInForeground() }
        return try await base.delete(syncIDs: syncIDs, kind: kind)
    }

    func deleteAllFromThisApp(_ kind: HealthKind, knownIDs: [String]) async throws -> Int {
        guard await mayCall() else { throw NotInForeground() }
        return try await base.deleteAllFromThisApp(kind, knownIDs: knownIDs)
    }
}

/// Runs the export and the removal, one at a time. It owns the ledger (`health-export.db`), opened at the
/// first use.
///
/// One at a time: an actor runs one call at a time only up to its first `await`; while a run waits for
/// Health, another call could start. So `run` and `remove` each set `working` before their first `await`
/// and clear it when they return, and a call that finds it set does nothing and returns nil. The model
/// (`HealthWorkQueue`) never asks for a second job while one is in progress; this flag makes sure of it
/// here too, so a removal can never run between a run's save and its ledger write.
actor HealthExportRunner {
    /// What a run came to.
    enum RunOutcome: Sendable {
        /// The run went through `HealthExporter.run` (or failed before it could); its report is to be stored.
        case ran(HealthExportReport)
        /// The phone's ring store was syncing; nothing was read or sent, and nothing is to be stored.
        case storeBusy
    }

    static let ledgerFileName = "health-export.db"

    private let writer: any HealthWriting
    private let ledgerURL: URL
    private var ledger: HealthLedger?
    private var working = false

    init(writer: any HealthWriting, ledgerURL: URL) {
        self.writer = writer
        self.ledgerURL = ledgerURL
    }

    /// The ledger's place: `Library/Application Support/Ring/health-export.db`, in the folder `ring.db` is in
    /// (protected until the phone is first unlocked after a restart); in sample mode, a file in the app's
    /// temporary folder.
    static func ledgerURL(sample: Bool) throws -> URL {
        let fm = FileManager.default
        if sample { return fm.temporaryDirectory.appendingPathComponent("health-export-sample.db") }
        let base = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent("Ring", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return dir.appendingPathComponent(ledgerFileName)
    }

    private func openLedger() throws -> HealthLedger {
        if let ledger { return ledger }
        let opened = try HealthLedger(path: ledgerURL.path)
        ledger = opened
        return opened
    }

    /// The window: the phone's local today and the 29 days before it.
    private static func window(now: Date, zone: TimeZone) -> ClosedRange<RingDay>? {
        WallMinute(instant: now, timeZone: zone).map { HealthMapping.window(today: $0.ringDay) }
    }

    /// One export run over the last 30 days, read from `store`. Nil when a run or a removal is in progress.
    func run(store: PhoneRingStore, now: Date) async -> RunOutcome? {
        guard !working else { return nil }
        working = true
        defer { working = false }
        let zone = TimeZone.current
        let seconds = Int64(now.timeIntervalSince1970)
        guard let window = Self.window(now: now, zone: zone) else {
            return .ran(HealthExportReport(at: seconds, failed: true))
        }
        let rows: HealthSourceRows
        do {
            rows = try await store.healthSource(window: window)
        } catch PhoneRingStore.StoreError.busy {
            return .storeBusy
        } catch {
            return .ran(HealthExportReport(at: seconds, failed: true))
        }
        guard let ledger = try? openLedger() else { return .ran(HealthExportReport(at: seconds, failed: true)) }
        let rules = PhoneZoneRules(zone: zone)
        let sets = ClockSetLog.parse(UserDefaults.standard.stringArray(forKey: ClockSetLog.key) ?? [])
        let report = await HealthExporter.run(rows: rows, ledger: ledger, writer: writer, highWater: DefaultsHighWater(),
                                              map: RingClockMap(sets: sets, zone: rules), zone: rules, now: seconds)
        return .ran(report)
    }

    /// "Remove what Roshi Ring sent to Health" (`HealthExporter.removeAll`) over the ledger and the window
    /// of the last 30 days. Nil when a run or a removal is in progress.
    func remove(now: Date) async -> HealthRemoval? {
        guard !working else { return nil }
        working = true
        defer { working = false }
        guard let window = Self.window(now: now, zone: TimeZone.current), let ledger = try? openLedger() else {
            return HealthRemoval(removed: 0, failed: true)
        }
        // Remove takes back both kinds, also one whose Export switch is off: with the switch read as
        // "refused" here, that kind's entries would stay in Health while its ledger rows went.
        var removeWriter: any HealthWriting = writer
        if var gated = writer as? ForegroundOnlyWriter {
            gated.isKindEnabled = { _ in true }
            removeWriter = gated
        }
        let result = await HealthExporter.removeAll(ledger: ledger, writer: removeWriter, window: window)
        return HealthRemoval(removed: result.removed, failed: result.failed)
    }
}
