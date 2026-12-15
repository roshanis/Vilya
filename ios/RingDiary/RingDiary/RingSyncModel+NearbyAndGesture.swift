import Foundation
import RingDiaryCore
import RingKit
import RingSync
import UIKit

extension RingSyncModel {
    // MARK: Ring nearby: the "connected now" line and the link held by a page

    /// Ring nearby's "connected now" line (`NearbyRange.decide`): whether Raavu may use Bluetooth,
    /// whether it is on, and whether iOS holds the chosen ring now. It only asks iOS's own state and makes
    /// no connection. It never makes the link: before there is one (no ring chosen yet, or sample mode) it
    /// says "not known" (or "not allowed"), because making the link just to ask could bring up iOS's
    /// Bluetooth question, which the app asks only when the person chooses a ring.
    func nearbyRange() -> NearbyRange {
        NearbyRange.decide(notAllowed: CoreBluetoothLink.bluetoothNotAllowed, poweredOn: link?.bluetoothIsPoweredOn,
                           paired: link?.pinnedRingIsPairedToThisPhone)
    }

    /// A page's run has let the ring go: the link is free again. The only place that sets
    /// `exclusiveLinkUse` back to false, called only at the end of `startNearby`, after the run's
    /// `disconnect()` has returned (the background-time handler leaves the switch alone). It does nothing
    /// when the switch is false already, so what follows can never run twice. Then the first that applies:
    /// a Sync now asked for meanwhile; with the app in front, what opening the app would do; otherwise the
    /// automatic sync planned again (the session cancelled the arm timer and the pending connect).
    private func endExclusiveUse() {
        guard exclusiveLinkUse else { return }
        exclusiveLinkUse = false
        if syncNowAsked {
            syncNowAsked = false
            if !runSync(userActive: true) { planAutomaticSync() }
        } else if UIApplication.shared.applicationState == .active {
            syncAsOnOpening()
        } else {
            planAutomaticSync()
        }
    }

    // MARK: - Ring nearby, the meter
    //
    // Everything from here to "End of Ring nearby, the meter" runs a Ring nearby session (RingNearbyPage.swift):
    // the held-link connect and the signal reads of RingSync's `NearbyCheckRun`, shown through
    // RingDiaryCore's `NearbyMeter`. Its one helper type, `NearbyReadingNumbers`, sits in a block with the
    // same marks at the end of this file (a type of its own, outside the main actor).

    /// Today's day and how many sessions started on it ("day", "count"), for the daily limit.
    private static let nearbySessionsKey = "nearby.sessions"

    /// Whether a test page's run holds the ring (the gesture test, in test builds only).
    private var aTestIsRunning: Bool {
#if RING_GESTURE_TEST
        return gestureTest != nil
#else
        return false
#endif
    }

    /// The line under a disabled Start looking, or nil when a session may start (`NearbyWording.refusal`),
    /// for the "connected now" state the page last saw.
    func nearbyRefusal(range: NearbyRange) -> String? {
        NearbyWording.refusal(sampleMode: isDemo, syncRunning: syncTask != nil, choosingRing: isFinding,
                              testRunning: aTestIsRunning, sessionsLeft: nearbySessionsLeft(), range: range)
    }

    /// Runs one Ring nearby session, from the tap on Start looking or Look again: connects only through the
    /// link iOS holds with the chosen ring, reads its signal strength about once a second for up to 3 minutes
    /// and lets the ring go (RingSync's `NearbyCheckRun`). No command is sent to the ring. Nil, and nothing
    /// started, while a sync, the chooser, a test or another page holds the link, in sample mode, with no
    /// ring chosen, when iOS does not hold the ring now, when the app is not in front, or after 10 sessions
    /// today; a tap that starts nothing changes nothing here (the page asks the "connected now" line again
    /// and says why). The screen stays awake only while the session runs.
    func startNearby() async -> NearbyEnd? {
        guard NearbyPolicy.mayStart(syncRunning: syncTask != nil, choosingRing: isFinding, linkHeld: exclusiveLinkUse,
                                    testRunning: aTestIsRunning),
              !isDemo, pinStore.load() != nil, nearbyRange() == .inRange, nearbySessionsLeft() > 0,
              UIApplication.shared.applicationState == .active else { return nil }
        // The page holds the link from here until its run has let the ring go.
        exclusiveLinkUse = true
        countNearbySession()
        armTimer?.cancel()
        armTimer = nil
        let link = makeLink()
        link.cancelPendingConnect()
        nearbyBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "Ring nearby") {
            MainActor.assumeIsolated { RingSyncModel.shared.nearbyBackgroundTimeRanOut() }
        }
        UIApplication.shared.isIdleTimerDisabled = true
        nearbyMeter = NearbyMeter()
        lastNearbyEnd = nil
        nearbyStartedAt = Date()
        // The readings reach the main actor in order through one stream, each with the next number; one
        // loop here feeds the meter.
        let (readings, feed) = AsyncStream.makeStream(of: NearbyReading.self)
        let numbers = NearbyReadingNumbers()
        let run = NearbyCheckRun(link: link) { dBm, at in
            feed.yield(NearbyReading(sequence: numbers.next(), dBm: dBm, at: at))
        }
        nearbyRun = run
        let shown = Task {
            for await reading in readings { self.nearbyMeter.take(reading) }
        }
        let task = Task { await run.run() }
        nearbyTask = task
        let result = await task.value
        // The run has ended and let the ring go: the last reading is shown before the end line.
        feed.finish()
        await shown.value
        nearbyTask = nil
        nearbyRun = nil
        nearbyStartedAt = nil
        UIApplication.shared.isIdleTimerDisabled = false
        endNearbyBackgroundTask()
        let end = Self.nearbyEnd(for: result.end)
        lastNearbyEnd = end
        // The run's disconnect() has returned: the link is given back here, and only here.
        endExclusiveUse()
        return end
    }

    /// Stops the running session, if any: sets the run's stop flag and cancels the task that runs it, so the
    /// link's waits end at once. The session's own end then lets the ring go and frees the link.
    func cancelNearby() {
        nearbyRun?.cancel()
        nearbyTask?.cancel()
    }

    /// The page shows no earlier result when it opens again.
    func forgetLastNearbyEnd() {
        guard nearbyRun == nil else { return }
        lastNearbyEnd = nil
    }

    /// The background time ran out during a session: stop it and drop the connection before the app is
    /// suspended (as `backgroundTimeRanOut` does for a sync), let the screen sleep and end the background
    /// task. It leaves `exclusiveLinkUse` alone on purpose: the run has not let the ring go yet (its
    /// `disconnect()` comes after this, when the app next runs if it is suspended now). Freed here, a sync, a
    /// pending connect, the chooser or a new session could start while the run still holds the peripheral,
    /// and the run's late let-go would cancel what they started. `startNearby`'s own end frees the link once
    /// the run has returned.
    private func nearbyBackgroundTimeRanOut() {
        nearbyRun?.cancel()
        nearbyTask?.cancel()
        link?.cancelConnectionNow()
        UIApplication.shared.isIdleTimerDisabled = false
        endNearbyBackgroundTask()
    }

    private func endNearbyBackgroundTask() {
        guard nearbyBackgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(nearbyBackgroundTaskID)
        nearbyBackgroundTaskID = .invalid
    }

    /// The run's ending in the page's terms. A connect that failed because Bluetooth is off ends with the
    /// error `waitForPoweredOn` gives for a powered-off state, `.bluetoothUnavailable("Bluetooth is off")`;
    /// any other failed connect is "couldn't reach".
    static func nearbyEnd(for end: NearbyCheckEnd) -> NearbyEnd {
        switch end {
        case .timeUp: return .timeUp
        case .notHeld: return .notHeld
        case .notReached(.bluetoothNotAllowed): return .bluetoothNotAllowed
        case .notReached(.bluetoothUnavailable("Bluetooth is off")): return .bluetoothOff
        case .notReached: return .notReached
        case .linkDropped: return .linkDropped
        case .signalUnreadable: return .signalUnreadable
        case .cancelled: return .cancelled
        case .alreadyRunning: return .alreadyRunning
        }
    }

    /// Sessions that may still start today (`NearbyPolicy.sessionsLeft`), from the day and count kept in the
    /// app's settings storage. Today is the phone's local calendar day, "2026-11-19".
    private func nearbySessionsLeft() -> Int {
        NearbyPolicy.sessionsLeft(stored: storedNearbySessions(), today: Self.nearbyToday())
    }

    /// Counts a session for today, at the tap.
    private func countNearbySession() {
        let today = Self.nearbyToday()
        let stored = storedNearbySessions()
        let count = stored?.day == today ? max(0, stored?.count ?? 0) + 1 : 1
        defaults.set(["day": today, "count": count] as [String: Any], forKey: Self.nearbySessionsKey)
    }

    private func storedNearbySessions() -> (day: String, count: Int)? {
        guard let saved = defaults.dictionary(forKey: Self.nearbySessionsKey),
              let day = saved["day"] as? String, let count = saved["count"] as? Int else { return nil }
        return (day, count)
    }

    /// The phone's local calendar day, as the app writes days elsewhere (`WallClock.isoMinute`'s first ten
    /// characters).
    private static func nearbyToday() -> String {
        String(WallClock.isoMinute(Date()).prefix(10))
    }

    // MARK: End of Ring nearby, the meter

#if RING_GESTURE_TEST
    /// Who uses the ring's connection now (RingDiaryCore's `RingLinkLock`): a sync, Choose my ring and the
    /// gesture test never overlap.
    var linkLock: RingLinkLock {
        RingLinkLock(syncRunning: syncTask != nil, findingRing: isFinding, gestureTestRunning: gestureTest != nil,
                     exclusiveLinkUse: exclusiveLinkUse)
    }

    /// Runs the gesture test once, over the same Bluetooth link the syncs use: the battery read, then the
    /// gesture setting read when the battery is above 10 % and off the charger, nothing else (RingSync's
    /// `GestureTestRun`). Nil, and nothing started, while a sync, Choose my ring or another test runs, in
    /// sample mode, or when no ring is chosen. Adds the packets to the test log. The test runs in a task
    /// this model keeps, with the extra background time iOS allows; when that runs out, the test stops and
    /// the ring is let go.
    func runGestureTest() async -> GestureTestResult? {
        guard linkLock.mayStartGestureTest, !isDemo, pinStore.load() != nil else { return nil }
        armTimer?.cancel()
        armTimer = nil
        let link = makeLink()
        link.cancelPendingConnect()
        let run = GestureTestRun(link: link, buildMode: PhoneRingStore.buildMode,
                                 markerMode: { PhoneRingStore.markerMode() },
                                 wallNow: { PhoneRingStore.wallNow() })
        gestureTest = run
        gestureBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "Gesture test") {
            MainActor.assumeIsolated { RingSyncModel.shared.gestureBackgroundTimeRanOut() }
        }
        let task = Task { await run.run() }
        gestureTask = task
        let result = await task.value
        gestureTask = nil
        gestureTest = nil
        endGestureBackgroundTask()
        GestureTestLog.append(result.logLines)
        planAutomaticSync()
        return result
    }

    /// Stops the running gesture test, if any: sets the run's stop flag and cancels the task that runs it,
    /// so the link's cancellable waits end at once. The run then lets the ring go.
    func cancelGestureTest() {
        gestureTest?.cancel()
        gestureTask?.cancel()
    }

    /// The background time ran out while the gesture test ran: stop it and drop the connection before the
    /// app is suspended (as `backgroundTimeRanOut` does for a sync).
    private func gestureBackgroundTimeRanOut() {
        gestureTest?.cancel()
        gestureTask?.cancel()
        link?.cancelConnectionNow()
        endGestureBackgroundTask()
    }

    private func endGestureBackgroundTask() {
        guard gestureBackgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(gestureBackgroundTaskID)
        gestureBackgroundTaskID = .invalid
    }
#endif

}

// MARK: - Ring nearby, the meter

/// Numbers Ring nearby's readings in the order the run hands them over (1, 2, 3, ...). The run calls its
/// `onReading` from its own task, one reading at a time.
final class NearbyReadingNumbers: @unchecked Sendable {
    private let lock = NSLock()
    private var last = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        last += 1
        return last
    }
}

// MARK: End of Ring nearby, the meter
