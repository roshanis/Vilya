import Foundation
import RingDiaryCore
import RingKit
import RingSync
import UIKit

#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

extension RingSyncModel {
    // MARK: syncing

    /// "Sync now": always tries, whatever the automatic rules say. While a page holds the link (Ring nearby)
    /// it waits: the sync runs once the page has let the ring go (`endExclusiveUse`).
    func syncNow() {
        guard !isDemo else { return }
        start()
        guard !exclusiveLinkUse else {
            syncNowAsked = true
            return
        }
        runSync(userActive: true)
    }

    /// Starts "Sync now" and waits for the active sync task to complete (for pull-to-refresh). Awaiting an
    /// unstructured Task does not cancel the sync if the pull-to-refresh gesture is dismissed.
    func syncNowAndWait() async {
        syncNow()
        guard let task = syncTask else { return }
        await task.value
    }

    /// The SettingsProfile matching the user's current Ring tab logging preferences.
    var desiredLoggingProfile: SettingsProfile {
        PhoneRingStore.loggingProfile(for: loggingPrefs)
    }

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

    /// "Turn on overnight logging" / "Apply settings to ring" (Ring tab): one sync that writes the ring's
    /// logging settings where they differ from `desiredLoggingProfile` and reads each one back.
    func turnOnLogging() {
        guard !isDemo else { return }
        start()
        guard !exclusiveLinkUse else {
            message = "Close Ring nearby first, then try again."
            return
        }
        if !runSync(userActive: true, profile: desiredLoggingProfile) {
            message = message ?? "Roshi Ring couldn't start. Wait for the sync to finish, then try again."
        }
    }

    /// The ring's logging settings in words: "Heart rate every 30 min · SpO2 on · Stress on · HRV on ·
    /// Temperature on".
    static func loggingWords(_ settings: [RingSetting]) -> String {
        settings.map { setting -> String in
            switch setting {
            case .heartRate(let on, let minutes): return on ? "Heart rate every \(minutes) min" : "Heart rate off"
            case .spo2(let on): return "SpO2 " + (on ? "on" : "off")
            case .stress(let on): return "Stress " + (on ? "on" : "off")
            case .hrv(let on): return "HRV " + (on ? "on" : "off")
            case .temperature(let on): return "Temperature " + (on ? "on" : "off")
            }
        }.joined(separator: " · ")
    }

    /// iOS completed the pending connect: the ring came into range. Either a sync takes the connection
    /// over, or the ring is let go at once and the automatic sync is planned again (the connection may
    /// come in the night hold, after the time it was armed for; the morning sync must not be lost).
    /// With the ring paired to this phone, iOS holds the link already, so this comes the moment the
    /// pending connect is armed; it is armed only while a sync is due, and `whenRingConnects` checks the
    /// rules again, so the phone still syncs at most once every 6 hours and never in the night hold.
    func ringCameIntoRange() {
        guard !exclusiveLinkUse else { return }  // a page holds the connection: never drop it here
        guard syncTask == nil else { return }   // a sync is running and owns the connection
#if RING_GESTURE_TEST
        guard linkLock.mayUsePendingConnect else { return }   // the gesture test owns the connection
#endif
        openStoreIfNeeded()
        let canSync = !isDemo && store != nil && pinStore.load() != nil && !isFinding
        if case .sync = policy.whenRingConnects(log, now: Date(), canSync: canSync), runSync() { return }
        link?.cancelConnectionNow()              // never leave the ring connected
        planAutomaticSync()
    }

    /// Starts a sync. False, and nothing started, when one runs already, Choose my ring is searching, a page
    /// holds the link (Ring nearby), the phone's ring data can't be opened or no ring is chosen. `stepsOnly`
    /// (opening the app between the automatic syncs) reads today's steps, and yesterday's while they are not
    /// read on the current day, and nothing else: no battery, settings, heart rate, HRV or stress. A whole
    /// sync after the morning's full pull also reads last night again, until a read leaves the night as it
    /// was (`rereadsNight`). `userActive` (Sync now, opening the app) lets a whole sync read last night
    /// from 04:00 to the wake time too (`SmartWakeSync.shouldReadNight`). `onOpening` (opening the app)
    /// makes a whole sync that starts in those hours an early read, which does not count for the automatic
    /// syncs (`PhoneSyncLog.recording`, `openedEarly`).
    @discardableResult
    func runSync(stepsOnly: Bool = false, userActive: Bool = false, onOpening: Bool = false,
                         profile: SettingsProfile? = nil) -> Bool {
        guard syncTask == nil, !isFinding, !exclusiveLinkUse else { return false }
#if RING_GESTURE_TEST
        guard linkLock.maySync else { return false }
#endif
        openStoreIfNeeded()
        guard let store else {
            syncProblem = .cannotOpenData
            return false
        }
        guard pinStore.load() != nil else {
            syncProblem = .noRingChosen
            return false
        }
        armTimer?.cancel()
        let link = makeLink()
        let startedAt = Date()
        // An early read on opening the app: decided on the time the sync starts, like everything below.
        let openedEarly = onOpening && !stepsOnly && SmartWakeSync.isInEarlyWakeWindow(policy: policy, now: startedAt)
        // The same rule for Sync now, automatic syncs and syncs on opening the app; a steps-only sync
        // reads yesterday's steps by the same rule (`readsYesterdaysSteps`).
        let scope = policy.scope(log, now: startedAt)
        let engineScope: SyncScope = stepsOnly
            ? .steps(yesterday: policy.readsYesterdaysSteps(log, now: startedAt))
            : Self.syncScope(scope)
        // Overnight logging is on by default (the owner's choice, 2026-11-21): every whole sync passes the
        // logging profile until a sync has read the ring's settings and found them all as the profile wants,
        // and again once a read finds them changed. The engine reads the settings first and writes only the
        // ones that differ, then reads each back (`SyncEngine.applyProfile`). Steps-only syncs never write.
        let writeProfile: SettingsProfile? = stepsOnly ? nil
            : (profile ?? (loggingIsOn == true ? nil : desiredLoggingProfile))
        syncFraction = 0
        syncStageLabel = SyncStageKind.connecting.label
        syncProblem = nil
        message = nil
        syncTask = Task {
            // What the phone holds of last night right now, looked up for every whole sync just before it
            // decides. The model's own copy (`night`) can be old: the look after the last sync may not
            // have come back before iOS suspended the app, and after a relaunch in the background the
            // first look may not be back yet. When the look fails, the night is left alone (`.unknown`).
            let nightBefore: NightOnPhone = stepsOnly
                ? self.night : ((try? await store.night(now: startedAt)) ?? .unknown)
            // The copy follows the look. Opening the app decides with the copy, which its own read of
            // the summary renews first. When that read fails, the copy must not be older than this
            // look, or the app could ask for a whole sync for a night that this sync has just seen
            // needs no more reading: such a sync counts no try, so nothing else would stop the next
            // open from asking again.
            if !stepsOnly { self.night = nightBefore }
            // Last night again, by the same rule for every whole sync: only after today's full pull, until
            // a read leaves the stored night as it was; and from 04:00 to the wake time for a sync the
            // person started (`SmartWakeSync.shouldReadNight`). The night as the phone held it before this
            // sync is kept for `finish`, which must compare with what was there before, not after.
            let rereadNight = !stepsOnly && SmartWakeSync.shouldReadNight(
                policy: self.policy, log: self.log, now: startedAt, night: nightBefore, userActive: userActive
            )
            let result = await store.sync(link: link, scope: engineScope, rereadNight: rereadNight,
                                          profile: stepsOnly ? nil : writeProfile) { progress in
                Task { @MainActor in RingSyncModel.shared.show(progress) }
            }
            self.finish(result, scope: scope, stepsOnly: stepsOnly, openedEarly: openedEarly, startedAt: startedAt,
                        nightBefore: nightBefore, rereadNight: rereadNight, loggingAsked: profile != nil && !stepsOnly)
        }
        // A sync started in the background gets the extra time iOS allows; when it runs out, the sync
        // stops, keeps what it stored, and the ring is let go.
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "Ring sync") {
            MainActor.assumeIsolated { RingSyncModel.shared.backgroundTimeRanOut() }
        }
        return true
    }

    /// The engine's scope for the policy's.
    static func syncScope(_ scope: PullScope) -> SyncScope {
        switch scope {
        case .full: return .full
        case .todayOnly: return .todayOnly
        case .todayAndYesterday: return .todayAndYesterday
        }
    }

    func show(_ progress: SyncProgress) {
        if syncFraction != nil {
            syncFraction = progress.fractionComplete
            syncStageLabel = Self.stageKind(for: progress.stage).label
        }
    }

    /// Maps the sync engine's current step to a calm display label for the progress bar and header.
    static func stageKind(for stage: SyncProgress.Stage) -> SyncStageKind {
        switch stage {
        case .connecting: return .connecting
        case .discovering: return .discovering
        case .disconnecting, .finished: return .updating
        case .request(let cmd):
            switch cmd {
            case .battery: return .battery
            case .activity: return .steps
            case .hrLog: return .heartRate
            case .hrv: return .hrv
            case .stress: return .stress
            case .settingsRead, .settingsWrite: return .settings
            case .setTime: return .clock
            case .v2(.sleep): return .sleep
            case .v2(.spo2): return .spo2
            case .v2(.temperature): return .temperature
            case .liveStart, .liveStop, .gestureRead: return .updating
            }
        }
    }

    /// The background time ran out: stop the sync (it keeps what it stored) and let the ring go before
    /// the app is suspended. `cancelConnectionNow` returns only once the link has asked the system to drop
    /// the connection (or, when Bluetooth is not on, kept the request for when it is), so it happens before
    /// `endBackgroundTask`.
    func backgroundTimeRanOut() {
        store?.running.cancel()
        syncTask?.cancel()
        link?.cancelConnectionNow()
        endBackgroundTask()
    }

    func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    /// `nightBefore` is what the phone held of last night when the sync started, and `rereadNight`
    /// whether the sync set out to read the night again (`runSync`). `openedEarly`: an early read on
    /// opening the app (`PhoneSyncLog.recording`).
    func finish(_ result: SyncResult?, scope: PullScope, stepsOnly: Bool, openedEarly: Bool,
                        startedAt: Date, nightBefore: NightOnPhone, rereadNight: Bool, loggingAsked: Bool = false) {
        // Background time of its own for the summary read below and the widget's entry it writes, begun while
        // the sync's own time is still held (the defer ends that one). It ends once the Task below is done.
        let grace = BackgroundGrace.begin("Ring summary")
        syncTask = nil
        syncFraction = nil
        syncStageLabel = nil
        defer { endBackgroundTask() }
        guard let result else {   // another sync was already running
            grace.end()
            return
        }
        let outcome: PhoneSyncLog.Outcome
        switch result.outcome {
        case .complete: outcome = .complete
        case .partial: outcome = .partial
        case .failed, .cancelled: outcome = .failed
        }
        let problem = Self.problem(for: result)
        let held = problem == .anotherRingPaired
        let full = !stepsOnly && scope == .full
        // A sync that set out to read the night and reached the ring counts as a try, whatever came of it. So
        // does an early read on opening the app, whatever it asked for (it is there for the night), so it
        // runs once a morning even when its own look at the night failed.
        let nightReply = PhoneSyncLog.NightReply(planned: full || rereadNight || openedEarly,
                                                 reachedRing: result.reachedRing, nightsRead: result.nightsRead)
        log = log.recording(outcome, full: full, startedAt: startedAt, heldBySystem: held,
                            stepsRead: result.todaysStepsRead, yesterdaysStepsRead: result.yesterdaysStepsRead,
                            stepsOnly: stepsOnly, openedEarly: openedEarly, night: nightReply,
                            nightEndBefore: nightBefore.end)
        stepsReadAt = log.stepsReadAt
        saveLog()
        // "Last synced" stays the last whole sync: a steps-only sync shows in the Activity card's "As of".
        if outcome != .failed && !stepsOnly {
            let rows = result.rows.values.reduce(0, +)
            let batteryPercent = result.battery?.percent ?? lastSync?.battery
            let batteryAt: Date? = result.battery != nil ? startedAt : (lastSync?.batteryAt ?? lastSync?.at)
            lastSync = LastSync(at: startedAt, battery: batteryPercent,
                                batteryAt: batteryPercent == nil ? nil : batteryAt, rows: rows)
            if let data = try? JSONEncoder().encode(lastSync) { defaults.set(data, forKey: Key.lastSync) }
        }
        syncProblem = problem
        // The logging settings the ring reported (after any writes the sync made).
        if !result.settings.isEmpty {
            let isOn = desiredLoggingProfile.unconfirmed(by: result.settings).isEmpty
            loggingSummary = Self.loggingWords(result.settings)
            loggingIsOn = isOn
            defaults.set(loggingSummary, forKey: Key.loggingSummary)
            defaults.set(isOn, forKey: Key.loggingIsOn)
        }
        if loggingAsked {
            if result.settings.isEmpty {
                message = "Roshi Ring couldn't read the ring's settings. Keep the ring close to the phone and try again."
            } else if loggingIsOn == true {
                message = loggingPrefs.appliedMessage
            } else {
                message = "The ring didn't confirm every setting. Keep the ring close to the phone and try again."
            }
        }
        Task {
            await refreshPhoneSummary()
            // Apple Health: only while the app is on screen and the phone unlocked (HealthExportModel).
            HealthExportModel.shared.trigger(.syncEnded)
            refreshPairing()
            planAutomaticSync()
            grace.end()
        }
        // The link tells whether iOS holds the ring only once `systemHoldDelay` has passed since this app
        // let the ring go (until then the pairing line stays as it was), and a sync that reached the ring
        // no longer waits that long before it returns: ask again once it has. It holds no background
        // time: in the background it runs when the app next runs, and coming to the front asks anyway.
        Task {
            guard let wait = link?.systemHoldDelay else { return }
            try? await Task.sleep(for: wait + .seconds(1))
            refreshPairing()
        }
    }

    /// Why a sync did not finish, in terms the person can act on. Nil when it did. The chosen ring paired
    /// to this phone is normal and never a problem; a hold the link reports means another ring is paired
    /// to this phone (it cannot see the Mac's connection); a ring the Mac holds is "not found".
    static func problem(for result: SyncResult) -> SyncProblem? {
        if result.systemHold { return .anotherRingPaired }
        guard let failure = result.failure else { return nil }
        switch failure {
        case .connect(.heldBySystem):
            return .anotherRingPaired
        case .connect(.ringNotFound), .connect(.connectTimedOut), .connect(.connectFailed):
            return .notFound
        case .connect(.bluetoothNotAllowed):
            return .bluetoothNotAllowed
        case .connect(.bluetoothUnavailable):
            return CoreBluetoothLink.bluetoothNotAllowed ? .bluetoothNotAllowed : .bluetoothOff
        case .connect(.noPinnedRing):
            return .noRingChosen
        case .incomplete:
            return .partial
        case .alreadyRunning:
            return nil
        default:
            return .interrupted
        }
    }

    func saveLog() {
        if let data = try? JSONEncoder().encode(log) { defaults.set(data, forKey: Key.log) }
    }

    // MARK: automatic sync

    /// Keeps the automatic parts in step with the log: the morning reminders, the Monday notifications,
    /// the next background refresh, and the pending connect (armed only while a sync is due, so a ring in
    /// range is never connected again and again).
    func planAutomaticSync() {
        guard !isDemo else { return }
        planReminders()
        planWeekReminders()
        planExpiryWarnings()
        scheduleBackgroundRefresh()
        armIfDue()
    }

    private func armIfDue() {
        armTimer?.cancel()
        armTimer = nil
        // Never arm what could not be used: without the database a connection would only be let go again.
        guard let link, store != nil, pinStore.load() != nil, syncTask == nil, !isFinding, !exclusiveLinkUse else { return }
#if RING_GESTURE_TEST
        guard linkLock.mayUsePendingConnect else { return }
#endif
        let now = Date()
        let next = policy.nextAutoSync(log, now: now)
        if next <= now {
            link.armPendingConnect()
            return
        }
        link.cancelPendingConnect()
        // While the app keeps running, arm it when the time comes. A suspended app relies on the
        // background refresh instead.
        let wait = next.timeIntervalSince(now) + 1
        armTimer = Task {
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self.armIfDue()
        }
    }

    private func scheduleBackgroundRefresh() {
#if canImport(BackgroundTasks)
        guard pinStore.load() != nil else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: RingBackground.refreshTaskID)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: RingBackground.refreshTaskID)
        request.earliestBeginDate = policy.nextAutoSync(log, now: Date())
        try? BGTaskScheduler.shared.submit(request)
#endif
    }

}
