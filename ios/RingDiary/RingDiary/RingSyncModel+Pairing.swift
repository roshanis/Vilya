import Foundation
import RingDiaryCore
import RingKit
import RingSync
import UIKit

extension RingSyncModel {
    // MARK: first start and wake time

    /// "Set up with my ring" on the first screen: show the tabs and start Choose my ring. No Mac folder is
    /// asked for, so a phone set up for someone else never sees the Mac's backups.
    func startWithRing() {
        startedWithRing = true
        if !isDemo { defaults.set(true, forKey: Key.startedWithRing) }
        findRing()
    }

    /// The person picked a wake time on the Ring tab: the night hold, the morning sync and the reminder
    /// move with it at once.
    func setWakeMinute(_ minute: Int) {
        let chosen = AutoSyncPolicy.forWake(minute).wakeMinute
        guard chosen != wakeMinute else { return }
        wakeMinute = chosen
        guard !isDemo else { return }
        defaults.set(chosen, forKey: Key.wakeMinute)
        planAutomaticSync()
        publishWidget()
    }

    // MARK: choosing the ring

    /// Choose my ring: never while a sync runs (its scan would take over the sync's search for the ring).
    /// The first time, iOS asks whether the app may use Bluetooth; the search waits for the answer.
    func findRing() {
        guard !isDemo, !isFinding, syncTask == nil, !exclusiveLinkUse else { return }
#if RING_GESTURE_TEST
        guard linkLock.mayFindRing else { return }
#endif
        let link = makeLink()
        armTimer?.cancel()
        link.cancelPendingConnect()
        isFinding = true
        candidates = []
        searched = false
        message = nil
        Task {
            do {
                let found = try await link.scanForCandidates(duration: .seconds(8))
                candidates = found
                searched = true
                // Two or more listed rings that could be the chosen one: name them, never guess.
                if let pin = link.pinnedRing, case .several(let rings) = pin.match(in: found) {
                    message = RingWording.severalRingsMatch(rings.map(\.name))
                }
            } catch RingLinkError.bluetoothNotAllowed {
                message = RingWording.bluetoothNotAllowed
            } catch {
                message = CoreBluetoothLink.bluetoothNotAllowed ? RingWording.bluetoothNotAllowed : RingWording.bluetoothOff
            }
            isFinding = false
            refreshPairing()
            planAutomaticSync()
        }
    }

    /// Pins the ring the person tapped: its advertised address, or for a ring paired to this phone this
    /// phone's identifier for it, goes into this app's UserDefaults. A paired ring that can't be shown to
    /// be the ring chosen before is pinned only with `confirmed`; without it Settings asks first.
    func choose(_ candidate: RingCandidate, confirmed: Bool = false) {
        guard let link, !isFinding, syncTask == nil, !exclusiveLinkUse else { return }
#if RING_GESTURE_TEST
        guard linkLock.mayFindRing else { return }
#endif
        if !confirmed, RingPin.needsConfirmation(candidate, current: pinStore.load()) {
            confirming = candidate
            return
        }
        confirming = nil
        link.cancelPendingConnect()
        let previousPin = pinStore.load()
        guard case .pin(let nextPin) = link.choose(candidate, confirmed: confirmed) else { return }
        let switchedRing = previousPin.map { !$0.isSameRing(as: nextPin) } ?? (lastSync != nil || loggingIsOn != nil)
        pairedToThisPhone = false
        ringName = RingWording.candidateName(candidate.name)
        defaults.set(ringName, forKey: Key.ringName)
        candidates = []
        searched = false
        if switchedRing {
            resetDeviceSyncState()
        } else {
            log = PhoneSyncLog(lastGoodSync: log.lastGoodSync, lastFullSync: log.lastFullSync, stepsReadAt: log.stepsReadAt,
                               yesterdaysStepsReadAt: log.yesterdaysStepsReadAt, nightRereads: log.nightRereads,
                               nightTriedAt: log.nightTriedAt, nightEndBeforeReread: log.nightEndBeforeReread)
            saveLog()
        }
        message = nil
        if syncProblem == .anotherRingPaired { syncProblem = nil }
        refreshPairing()
        planAutomaticSync()
        publishWidget()
    }

    /// Resets device-specific sync, battery and logging state when switching to a different physical ring
    /// or forgetting the current ring. Historical wellness data in `ring.db` is untouched.
    private func resetDeviceSyncState() {
        log = PhoneSyncLog()
        saveLog()
        lastSync = nil
        stepsReadAt = nil
        loggingSummary = nil
        loggingIsOn = nil
        syncProblem = nil
        defaults.removeObject(forKey: Key.lastSync)
        defaults.removeObject(forKey: Key.loggingSummary)
        defaults.removeObject(forKey: Key.loggingIsOn)
    }

    /// The person said no to the question before choosing a ring: the chosen ring stays.
    func cancelChoosing() {
        confirming = nil
    }

    /// Choose my ring's mark for a ring paired to this phone that can't be shown to be the ring chosen before.
    func isNotTheChosenRing(_ candidate: RingCandidate) -> Bool {
        RingPin.needsConfirmation(candidate, current: pinStore.load())
    }

    func forgetRing() {
        guard !isDemo, syncTask == nil, !exclusiveLinkUse else { return }
#if RING_GESTURE_TEST
        guard linkLock.mayFindRing else { return }
#endif
        link?.cancelPendingConnect()
        pinStore.save(nil)
        ringName = nil
        pairedToThisPhone = false
        defaults.removeObject(forKey: Key.ringName)
        resetDeviceSyncState()
        planAutomaticSync()
        publishWidget()
    }

    var hasRing: Bool { isDemo ? ringName != nil : pinStore.load() != nil }

}
