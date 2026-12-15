import Foundation
import RingDiaryCore
import RingKit
import RingSync
import UIKit
import UserNotifications

#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

/// Identifiers shared with Info.plist (Config/Info.plist).
enum RingBackground {
    /// The background refresh that arms the morning sync (BGTaskSchedulerPermittedIdentifiers).
    static let refreshTaskID = "ringdiary.morning-sync"
}

/// The phone's own ring sync (docs/IPHONE.md, step 2): reads, plus the ring clock once a day.
///
/// - Owns the phone's database (`PhoneRingStore`, on one actor) and one
///   `CoreBluetoothLink` with a restore identifier, made only once a ring is chosen (or when the person
///   taps Choose my ring), so the Bluetooth question is never asked before then.
/// - Choose my ring lists rings by name only: first a ring iOS has paired to this phone ("Paired to this
///   iPhone"; such a ring does not advertise), then rings nearby. The one tapped is pinned in this app's
///   UserDefaults: by the address in its advertisement, or, for a paired ring, by this phone's identifier
///   for it. When more than one listed ring could be the chosen one, the app names them and does not
///   guess. A paired ring that can't be shown to be the ring chosen before (it may be someone else's) is
///   marked so, and the app asks before it replaces the chosen ring with it.
/// - The ring asks the phone to pair, as it did with the Mac, and iOS then keeps its own link to it. That
///   is normal: the Ring section says "Paired to this iPhone" and every sync goes through that link.
/// - Automatic sync: while the app runs, and after iOS relaunches it for Bluetooth, a pending connect to
///   the pinned ring waits whenever a sync is due (`AutoSyncPolicy`: at most once every 6 hours, never in
///   the night before the wake time, 07:30 unless the person chose another), so the phone syncs when the ring comes into range. The rules are in
///   RingDiaryCore and tested there.
/// - The 08:30 "Tap to load last night" reminder (an hour after the wake time), only when the person turns it on.
/// - The Monday "Tap to see your week" notification (the wake time plus 90 minutes, `WeekReminder`), only when
///   the person turns it on.
/// - Last night again: the morning's full pull may come before the night is over (a lie-in, or the person
///   had only just got up), so a later whole sync reads the night once more, and again while a read still
///   changes it; opening the app runs one for it (`AutoSyncPolicy.rereadsNight` and `opensForNight`: at
///   most 3 tries after a morning's pull, at least 45 minutes apart, none from 22:00 on).
/// - Opening the app early, and by day (`SmartWakeSync`): from 04:00 to the wake time, while no night is
///   stored for today, opening the app runs one whole sync a morning that also reads the night. That
///   early read does not count for the automatic syncs, so the morning's full pull keeps the wake time.
///   Sync now in those hours reads the night too. From the wake time to 22:00, opening the app runs a
///   whole sync instead of a steps read when the last whole sync is 3 hours old or more.
/// - If another ring is paired to this phone and the chosen ring was not reached, it says how to choose
///   the right ring (or Forget the other one) and waits 6 hours. A ring the Mac holds just isn't found,
///   and the "not found" line says why.
/// - Sync, Choose my ring and the Mac import each have their own flag, so one ending never clears another.
/// - Ring nearby (RingNearbyPage.swift) holds the ring's link for itself while a session runs
///   (`exclusiveLinkUse`): no sync, pending connect or search for rings starts then, and a Sync now tapped
///   meanwhile runs once the session has let the ring go.
@MainActor
final class RingSyncModel: ObservableObject {
    static let shared = RingSyncModel()

    /// The last sync that stored data, as Settings shows it.
    struct LastSync: Codable, Equatable {
        var at: Date
        var battery: Int?
        /// When `battery` was actually measured (nil for entries persisted before this field existed,
        /// or when no battery reading has been stored). Stays unchanged if a later sync gets no battery
        /// reply so an old percentage is never presented as newly measured.
        var batteryAt: Date?
        var rows: Int

        init(at: Date, battery: Int?, batteryAt: Date? = nil, rows: Int) {
            self.at = at
            self.battery = battery
            self.batteryAt = batteryAt
            self.rows = rows
        }
    }

    struct ImportSummary: Equatable {
        var title: String
        var lines: [String]
    }

    /// Choose my ring is scanning.
    @Published var isFinding = false
    /// A page holds the ring's link for itself (a Ring nearby session), from its start until its run has
    /// let the ring go (`endExclusiveUse`). While it is true no sync, pending connect, search for rings or
    /// test starts. Not behind any build flag.
    @Published var exclusiveLinkUse = false
    /// Sync now was asked for while a page held the link: it runs once the page has let the ring go. The
    /// Ring tab shows it as syncing meanwhile (`isSyncing`).
    @Published var syncNowAsked = false
    /// The Mac import is copying or importing.
    @Published var isImporting = false
    /// The running sync's progress, 0...1; nil while no sync runs.
    @Published var syncFraction: Double? = nil
    /// Current human-readable sync stage ("Connecting…", "Reading sleep…", "Updating scores…"); nil when idle.
    @Published var syncStageLabel: String? = nil
    /// Why the last sync did not finish (nil when it did), shown in Settings, on Today and on Trends.
    @Published var syncProblem: SyncProblem? = nil
    @Published var candidates: [RingCandidate] = []
    /// A Choose my ring search finished (so an empty list means nothing was found).
    @Published var searched = false
    /// The chosen ring's advertised name, for display only.
    @Published var ringName: String? = nil
    /// iOS has the chosen ring paired to this phone ("Paired to this iPhone"): the normal state once the
    /// ring has paired with the phone. Shown while iOS holds its link to the ring (in range).
    @Published var pairedToThisPhone = false
    /// A ring the person tapped that needs a yes first (`RingChoice.confirm`): Settings asks.
    @Published var confirming: RingCandidate? = nil
    @Published var lastSync: LastSync? = nil
    /// When today's steps were last read from the ring (the start of the last sync whose activity reply
    /// for today came in whole): the Activity card's "as of", and the time that decides whether today's
    /// Activity is still "so far". Nil before a sync of this build recorded it.
    @Published var stepsReadAt: Date? = nil
    @Published var message: String? = nil
    @Published var importSummary: ImportSummary? = nil
    /// Result of the last phone-backup restore in Ring tab > Your backups.
    @Published var restoreSummary: ImportSummary? = nil
    @Published private(set) var phoneSummary: TodaySummary? = nil
    @Published private(set) var phoneHasToday = false
    /// The phone holds ring data of its own (then Today shows the phone's dashboard by default). Kept in
    /// the app's storage and read at launch, so the first frame already shows This phone: the database is
    /// read off the main thread after the first frame (and, without WAL, can't be asked while a sync
    /// runs), and the stale Mac summary (or Setup) must never flash first.
    @Published private(set) var phoneHasData = false
    /// Goes up each time the phone's summary is read again (after a sync or an import), so the
    /// dashboard reloads.
    @Published private(set) var phoneDataVersion = 0
    @Published var remindersOn: Bool
    /// The Monday notification of the weekly summary is on (Ring tab > Mornings > Weekly summary). Off until
    /// the person turns it on.
    @Published var weekReminderOn: Bool
    /// The early-warning notice's switch (`DriftNotice`), off unless turned on.
    @Published var driftNoticeOn: Bool
    /// The early-warning notice being handed to iOS, if any.
    var driftSending = DriftNotice.Sending()
    /// The person's choice on the Today screen when both summaries exist.
    @Published var preferredSource: TodaySource? = nil
    /// The tab a tap on a notification asked for (`NotificationRouter`). The tabs or the first screen,
    /// whichever shows, set it back to nil at once.
    @Published var requestedTab: AppTab? = nil
    /// The person's wake time, minutes after midnight (Ring tab). Automatic syncs wait for it; the
    /// morning reminder comes an hour later.
    @Published var wakeMinute: Int
    /// The person chose "Set up with my ring" on the first screen: the app opens on the tabs (the Ring
    /// tab's Choose my ring) without a Mac backups folder. Their phone, their ring, nobody else's data.
    @Published var startedWithRing: Bool
    /// What the ring's logging settings were at the last whole sync ("Heart rate every 30 min · SpO2 on …"),
    /// and whether they match "Turn on overnight logging". Nil before a sync has read them.
    @Published var loggingSummary: String?
    @Published var loggingIsOn: Bool?
    /// User-configurable sensor logging profile (defaults to 30-min HR + SpO2 + stress + HRV + temperature).
    @Published private(set) var loggingPrefs: RingLoggingPreferences

    /// Sample mode for Simulator screenshots (RING_DIARY_DEMO_FILE): made-up values, no Bluetooth.
    private(set) var isDemo = false
    /// Sample mode with a synthetic phone database (RING_DIARY_DEMO_DB), read like the real one.
    private var demoDatabase = false

    let defaults = UserDefaults.standard
    let pinStore = UserDefaultsPinStore()
    /// The notification delegate. The notification center does not keep its delegate alive, so the model does.
    private let router = NotificationRouter()
    /// Ring tab > Your backups (`PhoneBackupModel`): a copy of the phone's data in a folder its owner chose,
    /// only when they choose the folder or tap Back up now.
    let backups: PhoneBackupModel
    private(set) var store: PhoneRingStore?
    private(set) var link: CoreBluetoothLink?
    var log: PhoneSyncLog
    /// What the phone holds of last night, as of the last look at its data: `refreshPhoneSummary` (after
    /// every sync and import and whenever the app comes to the front), and the look every whole sync
    /// takes for itself before it decides (`runSync`). Unknown until the first look. A summary that
    /// cannot be read (the data is busy, or a read failed) keeps the value from before; a sync whose
    /// own look fails sets it to unknown. Opening the app and the reminders go by it. Opening the app
    /// reads the summary first, so it usually decides on that read; only when that read fails does it
    /// decide on what was seen last: an earlier read that worked or a whole sync's own look, whichever
    /// came later.
    var night: NightOnPhone = .unknown
    /// The last read of the phone's summary that worked (`refreshPhoneSummary`), for the home screen widget's
    /// file; nil until one has worked since launch.
    private(set) var lastPhoneSnapshot: PhoneRingStore.Snapshot?
    private var started = false
    /// The first start's work (the summary read, the pairing check and the sync plan), which a background
    /// refresh waits for after a launch.
    private var startTask: Task<Void, Never>?
    var syncTask: Task<Void, Never>?
    var armTimer: Task<Void, Never>?
    /// Serialized notification plans; each waits for the previous one so stale plans never overwrite newer state.
    var reminderPlan: Task<Void, Never>?
    var weekPlan: Task<Void, Never>?
    var expiryPlan: Task<Void, Never>?
    var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    enum Key {
        static let log = "ringsync.log"
        static let lastSync = "ringsync.last-sync"
        static let ringName = "ringsync.ring-name"
        static let reminders = "ringsync.morning-reminder"
        static let holdMeaning = "ringsync.hold-meaning"
        static let phoneHasData = "ringsync.phone-has-data"
        static let wakeMinute = "ringsync.wake-minute"
        static let startedWithRing = "ringsync.started-with-ring"
        static let loggingSummary = "ringsync.logging-summary"
        static let loggingIsOn = "ringsync.logging-is-on"
        static let loggingPrefs = "ringsync.logging-prefs"
        /// The last week end ("2026-11-15") whose summary was ready, and the last one the card showed.
        static let weekSettled = "ringsync.week-settled"
        static let weekSeen = "ringsync.week-seen"
        /// The Monday notification's switch (Bool).
        static let weekReminder = "ringsync.week-reminder"
        /// The early-warning notice's switch (Bool) and the wake day of the last notice sent ("2026-12-13").
        static let driftNotice = "ringsync.drift-notice"
        static let driftNotified = "ringsync.drift-notified"
    }

    var policy: AutoSyncPolicy { AutoSyncPolicy.forWake(wakeMinute, calendar: .current) }

    private init() {
        backups = PhoneBackupModel()
        let defaults = UserDefaults.standard
        var loaded = defaults.data(forKey: Key.log).flatMap { try? JSONDecoder().decode(PhoneSyncLog.self, from: $0) }
            ?? PhoneSyncLog()
        // A hold recorded by an earlier build may be the chosen ring paired to this phone, which is now the
        // normal way to sync: drop it once, so it doesn't keep automatic syncs back for 6 hours.
        if defaults.integer(forKey: Key.holdMeaning) < PhoneSyncLog.holdMeaningVersion {
            loaded = loaded.forgettingHold()
            if let data = try? JSONEncoder().encode(loaded) { defaults.set(data, forKey: Key.log) }
            defaults.set(PhoneSyncLog.holdMeaningVersion, forKey: Key.holdMeaning)
        }
        log = loaded
        remindersOn = defaults.bool(forKey: Key.reminders)
        weekReminderOn = defaults.bool(forKey: Key.weekReminder)
        driftNoticeOn = defaults.bool(forKey: Key.driftNotice)
        wakeMinute = AutoSyncPolicy.forWake(defaults.object(forKey: Key.wakeMinute) as? Int).wakeMinute
        startedWithRing = defaults.bool(forKey: Key.startedWithRing)
        loggingSummary = defaults.string(forKey: Key.loggingSummary)
        loggingIsOn = defaults.object(forKey: Key.loggingIsOn) as? Bool
        if let data = defaults.data(forKey: Key.loggingPrefs),
           let saved = try? JSONDecoder().decode(RingLoggingPreferences.self, from: data) {
            loggingPrefs = saved
        } else {
            loggingPrefs = .standard
        }
        // The properties below have starting values, so they are set once everything else is.
        lastSync = defaults.data(forKey: Key.lastSync).flatMap { try? JSONDecoder().decode(LastSync.self, from: $0) }
        stepsReadAt = loaded.stepsReadAt
        ringName = defaults.string(forKey: Key.ringName)
        // What the last read of the database said, or, before this build stored it, a sync that ran.
        phoneHasData = defaults.object(forKey: Key.phoneHasData) as? Bool ?? (lastSync != nil)
#if DEBUG && targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        if let path = env["RING_DIARY_DEMO_FILE"] {
            isDemo = true
            phoneHasData = false   // sample mode decides for itself
            loadDemo(path: path, screen: env["RING_DIARY_DEMO_SCREEN"])
        }
#endif
    }

    // MARK: starting

    /// Called at launch (also a background launch for Bluetooth or a refresh): opens the database and,
    /// when a ring is chosen, the Bluetooth link, so iOS can hand back a pending connect. The notification
    /// delegate is set first, before every guard, also in sample mode: `RingDiaryApp.init` calls this, so it
    /// is set during launch, as a tap that launches the app needs.
    func start() {
        UNUserNotificationCenter.current().delegate = router
        guard !isDemo else { return }
        openStoreIfNeeded()
        guard !started else { return }
        started = true
        if pinStore.load() != nil { _ = makeLink() }
        startTask = Task {
            await refreshPhoneSummary()
            refreshPairing()
            planAutomaticSync()
        }
    }

    /// Asks the link whether iOS has the chosen ring paired to this phone, for the Ring section. While the
    /// link can't tell (Bluetooth still starting, or this app's own connection to the ring open or just
    /// ended), the line stays as it was; the link asks again once Bluetooth is on (`onBluetoothReady`),
    /// and `finish` asks again once the link can tell after a sync.
    func refreshPairing() {
        guard !isDemo else { return }
        guard pinStore.load() != nil, let link else {
            pairedToThisPhone = false
            return
        }
        if let paired = link.pinnedRingIsPairedToThisPhone { pairedToThisPhone = paired }
    }

    /// Ring tab > Setup check (#129): the check's lines, from what the app already holds and the
    /// database's integrity check. Reads no readings, sends nothing to the ring, starts no sync.
    func setupCheck(now: Date) async -> [SetupCheck.Line] {
        if !isDemo { openStoreIfNeeded() }
        var databaseOK: Bool?
        if !isSyncing, let store { databaseOK = await store.integrityOK() }
        let facts = SetupCheck.Facts(ringChosen: hasRing, problem: syncProblem, log: log, databaseOK: databaseOK,
                                     databaseOpened: store != nil, backupFolderChosen: backups.hasFolder,
                                     lastBackupAt: backups.lastBackupAt)
        return SetupCheck.lines(facts, now: now)
    }

    /// Opens the phone's ring database, also again later when an earlier try failed.
    func openStoreIfNeeded() {
        guard store == nil else { return }
        do {
            store = try PhoneRingStore.open()
            if syncProblem == .cannotOpenData { syncProblem = nil }
        } catch {
            syncProblem = .cannotOpenData
        }
    }

    func makeLink() -> CoreBluetoothLink {
        if let link { return link }
        let made = CoreBluetoothLink(pinStore: pinStore)
        made.onRingConnected = {
            Task { @MainActor in RingSyncModel.shared.ringCameIntoRange() }
        }
        made.onBluetoothReady = {
            Task { @MainActor in RingSyncModel.shared.refreshPairing() }
        }
        link = made
        return made
    }

    /// The app came to the front: refresh, and sync if the rules say so (`SmartWakeSync.openSync`, on top
    /// of `AutoSyncPolicy.openSync`): the whole sync when one is due, last night is missing after the wake
    /// time, last night is due to be read again (the morning's read may have come before the night was
    /// over), or once a morning from 04:00 to the wake time while no night is stored for today; otherwise,
    /// when today's steps are more than 30 minutes old (at any hour, so opening the app shows today as it
    /// is now), a sync that reads the steps and nothing else, or by day, when the last whole sync is 3
    /// hours old or more, a whole sync in its place.
    func appBecameActive() {
        guard !isDemo else {
            // Sample mode syncs nothing; the Apple Health export reads the synthetic store, if there is one.
            HealthExportModel.shared.trigger(.appActive)
            return
        }
        start()
        // A widget left on the placeholder after a restart reads its entry again now that the phone is unlocked.
        WidgetPublisher.reloadOnceAfterLaunch()
        // A Privacy mode entry that was not confirmed in place is tried again (P2).
        if WidgetPublisher.hiddenWritePending { publishWidget() }
        Task {
            await refreshPhoneSummary()
            refreshPairing()
            syncAsOnOpening()
            // Apple Health: while the sync just started runs, the store is busy and this starts nothing; the
            // sync's end is a trigger of its own.
            HealthExportModel.shared.trigger(.appActive)
        }
    }

    /// Opening the app's decision (`SmartWakeSync.openSync`): a whole sync, a steps read, or only the
    /// automatic sync planned again. Never while a sync runs, the chooser searches or a page holds the link.
    /// Also run when a page lets the ring go while the app is in front (`endExclusiveUse`).
    func syncAsOnOpening() {
        let open: OpenSync = pinStore.load() != nil && syncTask == nil && !isFinding && !exclusiveLinkUse
            ? SmartWakeSync.openSync(policy: policy, log: log, now: Date(), night: night) : .noSync
        switch open {
        case .sync: runSync(userActive: true, onOpening: true)
        case .stepsOnly: runSync(stepsOnly: true)
        case .noSync: planAutomaticSync()
        }
    }

    /// The background refresh (BGAppRefreshTask): arm the pending connect if a sync is due, and ask for
    /// the next refresh. After a launch for the refresh it first waits for the start (the summary read)
    /// and, up to 5 s, for Bluetooth to be known, then lets the link's queue run what was asked, so the
    /// pending connect reaches the system before iOS suspends the app again. It does not wait for the
    /// notification plans: one of them can be waiting for the person to answer the permission prompt, and
    /// they finish the next time the app runs.
    func backgroundRefresh() async {
        start()
        await startTask?.value
        if let link {
            await link.waitForBackgroundReady(timeout: .seconds(5))
        }
        guard !Task.isCancelled else { return }
        refreshPairing()
        planAutomaticSync()
        if let link {
            await link.flushQueue()
        }
    }


    // MARK: - Ring nearby stored state

    /// The running session's run, or nil while none runs.
    @Published var nearbyRun: NearbyCheckRun? = nil
    /// What the page shows during a session: the word, the bar and the events (`NearbyMeter`), fed here with
    /// each reading in order, never by the page. A new one at each session.
    @Published var nearbyMeter = NearbyMeter()
    /// When the running session started (the tap), for the page's "2:41 left" only. The run keeps its own
    /// time; this one decides nothing.
    @Published var nearbyStartedAt: Date? = nil
    /// How the last session since the page opened ended, for the page's result line and Look again. A tap
    /// that started no session leaves it as it was: the page says why from the state it shows.
    @Published var lastNearbyEnd: NearbyEnd? = nil
    /// The task that runs `nearbyRun`, kept so that a stop ends the run's waits at once.
    var nearbyTask: Task<NearbyCheckResult, Never>?
    /// The background time asked for while a session runs, only so the let-go can finish. Kept apart from a
    /// sync's `backgroundTaskID`.
    var nearbyBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid

#if RING_GESTURE_TEST
    /// The gesture test that is running (GestureTestPage.swift), or nil.
    @Published var gestureTest: GestureTestRun? = nil
    /// The task that runs `gestureTest`, kept so that a stop ends the run's waits at once.
    var gestureTask: Task<GestureTestResult, Never>?
    /// The background time asked for while the gesture test runs. Kept apart from a sync's
    /// `backgroundTaskID`, so neither ever ends the other's.
    var gestureBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
#endif

    // MARK: the Today screen

    func refreshPhoneSummary() async {
        guard let store, !isDemo || demoDatabase else { return }
        guard let snap = try? await store.snapshot(now: Date(), lastSync: lastSync?.at, battery: lastSync?.battery) else {
            return
        }
        phoneSummary = snap.summary
        // Only a note Apple's model worded replaces the snapshot's note: with the switch off, or before
        // the model answered, the note stays as the store made it (plain, or worded with the owner's key).
        if let appleToday = snap.appleNoteToday, phoneSummary?.note != nil {
            let shown = AppleNoteModel.shared.shownNote(appleToday)
            if shown.author == TodaySummary.Note.phoneAppleAuthor { phoneSummary?.note = shown }
        }
        phoneHasToday = snap.hasToday
        phoneHasData = snap.hasData || snap.summary != nil
        if !isDemo { defaults.set(phoneHasData, forKey: Key.phoneHasData) }
        night = snap.night
        AppleNoteModel.shared.evaluate(today: snap.appleNoteToday, bundle: snap.todayNote, sampleMode: isDemo)
        postDriftNoticeIfDue(snap)
        lastPhoneSnapshot = snap
        phoneDataVersion += 1
        publishWidget()
    }

    /// Puts the note `AppleNoteModel` says into Today's summary again, after the model answered or the switch
    /// changed. Reads no store: the last snapshot holds today's facts.
    func applyAppleNote() {
        guard let today = lastPhoneSnapshot?.appleNoteToday, phoneSummary?.note?.day == today.day else { return }
        let shown = AppleNoteModel.shared.shownNote(today)
        if shown.author == TodaySummary.Note.phoneAppleAuthor {
            phoneSummary?.note = shown
        } else if phoneSummary?.note?.author == TodaySummary.Note.phoneAppleAuthor {
            phoneSummary?.note = lastPhoneSnapshot?.summary?.note ?? shown
        }
    }

    // MARK: the home screen widget

    /// Writes the widget's entry (`WidgetPublisher`, only when something in it changed) from what the app
    /// already holds: the last summary read that worked, whether a ring is chosen, the wake time, the last
    /// syncs and when the app stops opening. Before any read worked since launch, the entry this install wrote
    /// keeps its days and night end (`WidgetSnapshot.make`). Never in sample mode.
    /// Called when Privacy mode is switched (Ring tab > Display), so the widget follows it at once (P2).
    func privacyModeChanged() { publishWidget() }

    /// Privacy mode is on but the widget's entry could neither be replaced nor removed
    /// (`WidgetWrite.widgetMayShowOldScores`): the Ring tab shows a warning under the switch until a later
    /// publish confirms the hidden entry or the removal (P2).
    @Published private(set) var widgetMayShowOldScores = false

    func publishWidget() {
        guard !isDemo else { return }
        let snap = lastPhoneSnapshot
        let hidden = UserDefaults.standard.bool(forKey: DisplayPreferences.privacyModeKey)
        let outcome = WidgetPublisher.publish(WidgetSnapshot.make(
            summary: snap?.summary, todayReadinessNights: snap?.todayReadinessNights, nightEnd: snap?.night.end,
            read: snap != nil, ringChosen: pinStore.load() != nil, wakeMinute: wakeMinute, lastSync: lastSync?.at,
            lastFullSync: log.lastFullSync, appExpires: Self.appExpiryDate, previous: WidgetPublisher.current(),
            now: Date(), calendar: .current,
            readingsHidden: hidden))
        widgetMayShowOldScores = hidden && WidgetWrite.widgetMayShowOldScores(outcome)
    }

    /// The phone's database, for the dashboard's reads (they run on the store's own actor).
    var dashboardStore: PhoneRingStore? { store }

    /// Whether last night is on the phone at `now` by the app's own rule (`AutoSyncPolicy.lastNightSynced`, as
    /// the widget and the morning reminder use it): the Daily tags card compares the night that ended today
    /// only then. A full pull in the night (after a day without one) or during a lie-in counts a night that
    /// is cut short; the card compares it as it is until a later sync reads it again. The card passes the
    /// moment its own clock reads, so its day and its nights never come from two different days.
    func lastNightIn(at now: Date) -> Bool {
        policy.lastNightSynced(log, now: now, nightEnd: night.end)
    }

    /// `stepsReadAt` as a wall-clock minute ("2026-11-16T07:42"), the same clock as the dashboard's
    /// "today": what `DashboardWording.activityInProgress` judges.
    var stepsAsOf: String? { stepsReadAt.map { WallClock.isoMinute($0) } }

    /// Which source Today shows: the phone's own data whenever it has any, otherwise the Mac's summary.
    func source(macSummary: TodaySummary?) -> TodaySource {
        TodaySource.choose(phoneHasData: phoneHasData, hasMacSummary: macSummary != nil, preferred: preferredSource)
    }

    /// Both are there, so the person can switch between them.
    func canCompare(macSummary: TodaySummary?) -> Bool {
        macSummary != nil && phoneHasData
    }

    /// Why the last sync did not finish: a card under the header of Today and of Trends, and a line in the
    /// Ring tab's settings. So a pull down that could not reach the ring says why on each of the three tabs.
    var syncProblemText: String? { RingWording.text(for: syncProblem) }

    /// A sync runs, or a Sync now waits for a page to let the ring go.
    var isSyncing: Bool { syncFraction != nil || syncNowAsked }

    /// Saves updated sensor logging preferences (HR interval, SpO2, stress) and marks the ring as needing
    /// confirmation on the next sync or when the user taps "Apply settings to ring".
    func setLoggingPreferences(_ next: RingLoggingPreferences) {
        guard next != loggingPrefs else { return }
        loggingPrefs = next
        if let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: Key.loggingPrefs)
        }
        loggingIsOn = false
        defaults.set(false, forKey: Key.loggingIsOn)
    }

    // MARK: the weekly summary

    /// Whether the summary of the week that ends on `weekEnd` may show (`WeekReview.isSettled`): a
    /// complete full pull after that day, a sync on the day after it that read the day before's steps in
    /// whole, or a week end on or after it already stored as ready. Once it is ready, its week end is
    /// stored (unless a later one already is), so a later sync that reads less cannot take it back.
    /// Sample mode counts as ready and stores nothing.
    func weekSettled(_ weekEnd: String) -> Bool {
        guard !isDemo else { return true }
        let stored = defaults.string(forKey: Key.weekSettled)
        let settled = WeekReview.isSettled(weekEnd: weekEnd, lastFullSync: log.lastFullSync,
                                           yesterdaysStepsReadAt: log.yesterdaysStepsReadAt,
                                           settledWeekEnd: stored, calendar: policy.calendar)
        if settled, stored.map({ $0 < weekEnd }) ?? true {
            defaults.set(weekEnd, forKey: Key.weekSettled)
        }
        return settled
    }

    /// The card showed the summary of the week that ends on `weekEnd`: stores that week end, removes that
    /// week's Monday notification from Notification Center if it was already delivered, and plans the
    /// Monday notifications again without it. Sample mode stores nothing.
    func markWeekSeen(_ weekEnd: String) {
        guard !isDemo, defaults.string(forKey: Key.weekSeen) != weekEnd else { return }
        defaults.set(weekEnd, forKey: Key.weekSeen)
        if let delivered = WeekReminder.id(weekEnd: weekEnd) {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [delivered])
        }
        planWeekReminders()
    }


    // MARK: sample mode

#if DEBUG && targetEnvironment(simulator)
    /// Made-up values for the screenshots job: a sample ring, a sync at 07:42, an import's counts.
    /// With RING_DIARY_DEMO_DB the phone reads that synthetic database (tools/make_screenshot_data.py)
    /// like its own, so every dashboard card has data; RING_DIARY_DEMO_SCREEN=mac then shows the Mac's
    /// summary instead. Without it, RING_DIARY_DEMO_SCREEN=ring shows the sample summary as the phone's own.
    /// RING_DIARY_DEMO_SCREEN=widget-file also writes the widget's example entry.
    private func loadDemo(path: String, screen: String?) {
        let calendar = Calendar.current
        // A real widget on the Simulator's Home Screen: the made-up example entry, written once into the
        // keychain. The real widget can read it only in a build signed with a team (an unsigned build's widget
        // has no keychain group); the widget pages draw every face in any build. The only write of the widget's
        // entry outside `publishWidget`.
        if screen == "widget-file" {
            WidgetPublisher.publish(WidgetSnapshot.example(now: Date(), calendar: calendar))
        }
        let at = calendar.date(bySettingHour: 7, minute: 42, second: 0, of: Date()) ?? Date()
        ringName = "Sample ring"
        pairedToThisPhone = true
        // 100%: the sample database's battery log at 07:42 (tools/make_screenshot_data.py,
        // LATEST_BATTERY), so the footer and Settings agree with the battery card. A 3-digit level with
        // a fast drain: the screenshots show it on one line and with no "Charge soon".
        lastSync = LastSync(at: at, battery: 100, rows: 1_234)
        // Today's steps as of the sample sync: the Activity card says "As of 07:42" and shades 07:42 to
        // the sample "now" (08:15; 10:15 for the activity-today screenshot) as not synced yet.
        stepsReadAt = at
        remindersOn = true
        importSummary = ImportSummary(title: "Added 18,240 readings from your Mac's backup.",
                                      lines: ["Readings: 17,904 new, 0 already here",
                                              "Nights: 28 new, 0 already here",
                                              "Raw ring data: 296 new, 0 already here"])
        if let db = ProcessInfo.processInfo.environment["RING_DIARY_DEMO_DB"], !db.isEmpty,
           let sample = try? PhoneRingStore.openSample(atPath: db) {
            store = sample
            demoDatabase = true
            if screen == "mac" { preferredSource = .mac }
            Task { await refreshPhoneSummary() }
            return
        }
        if screen == "ring", let data = FileManager.default.contents(atPath: path),
           var sample = try? TodaySummary.decode(data) {
            let stamp = WallClock.isoMinute(at)
            sample.generatedAt = stamp
            sample.lastSync = stamp
            sample.battery = .init(percent: 100, label: "100%")
            if let note = sample.note {
                sample.note = .init(day: note.day, text: note.text, author: TodaySummary.Note.phoneAuthor, newerData: false)
            }
            phoneSummary = sample
            phoneHasToday = true
            phoneHasData = true
        }
    }
#endif
}
