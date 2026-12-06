import Foundation

// Opening the app and Sync now in the early morning and by day, beyond `AutoSyncPolicy` (docs/IPHONE.md,
// "Opening the app early, and by day"). Kept apart from Bluetooth so it is tested on Linux. The automatic
// syncs keep their own rules.

/// What opening the app and Sync now do in addition to `AutoSyncPolicy`, at two times of day. The
/// automatic syncs keep their own rules: at most every 6 hours, none from midnight to the wake time, and
/// the morning's full pull at the wake time (`AutoSyncPolicy.nextAutoSync`).
///
/// - Early morning, from 04:00 to the wake time: when no night is stored for today, opening the app runs
///   a whole sync that also reads last night (the sleep and SpO2 requests of the full pull), where
///   `AutoSyncPolicy.openSync` reads only the steps, or nothing. Once a morning: after an early read on
///   opening the app, or a Sync now, that reached the ring and tried to read the night (a full pull counts
///   only when it came in whole), the next opens before the wake time do what they did before. The app
///   records that sync as an early read (`PhoneSyncLog.recording`, `openedEarly`), which does not count
///   for the automatic syncs, so the morning's full pull still comes at the wake time, also when the early
///   read failed. Sync now in those hours reads last night too (`shouldReadNight`), and counts for the
///   automatic syncs as it always has.
/// - Day, from the wake time to 22:00: when opening the app would read only the steps and the last whole
///   sync is `daytimeVitalsFreshness` (3 hours) old or more, opening the app runs a whole sync in place of
///   the steps read, so heart rate, HRV and stress come in too (shown data is then at most about three
///   and a half hours old: the steps read itself waits for its 30 minutes). Not within
///   `AutoSyncPolicy.retryAfterFailure` (30 minutes) of a failed try, as for the automatic syncs. Like
///   every whole sync by day, it moves the next automatic sync 6 hours on; for a wake time before 06:00,
///   one between 12 hours after the wake time and 18:00 can so put the next morning's automatic pull up
///   to an hour after the wake time.
public enum SmartWakeSync {
    /// 04:00. From here to the wake time, opening the app or Sync now reads last night; before it, a look
    /// at the phone in the night stays a steps-only read.
    public static let earlyWakeFloorMinute = 4 * 60

    /// By day, opening the app runs a whole sync when the last whole sync is at least this old: 3 hours.
    public static let daytimeVitalsFreshness: TimeInterval = 3 * 3600

    /// Whether `now` is in the early morning: from 04:00 (`earlyWakeFloorMinute`) to the wake time.
    public static func isInEarlyWakeWindow(policy: AutoSyncPolicy, now: Date) -> Bool {
        now >= policy.time(earlyWakeFloorMinute, on: now) && now < policy.wake(on: now)
    }

    /// Whether a sync today already tried to read last night: one that set out to read it and reached the
    /// ring (`PhoneSyncLog.nightTriedAt`), or a complete full pull (`lastFullSync`).
    public static func triedNightToday(policy: AutoSyncPolicy, log: PhoneSyncLog, now: Date) -> Bool {
        let startOfToday = policy.calendar.startOfDay(for: now)
        if let tried = log.nightTriedAt, tried >= startOfToday { return true }
        if let full = log.lastFullSync, full >= startOfToday { return true }
        return false
    }

    /// What opening the app does: `AutoSyncPolicy.openSync`, with a whole sync (`.sync`) in its place
    /// - in the early morning (`isInEarlyWakeWindow`) when no night is stored for today (`.missing`) and no
    ///   sync today tried to read it (`triedNightToday`), so a ring that was not worn in the night costs
    ///   one whole sync, not one at every open;
    /// - by day, from the wake time to 22:00 (`AutoSyncPolicy.nightRereadEndMinute`), when `openSync` reads
    ///   only the steps (`.stepsOnly`) and the last whole sync (`PhoneSyncLog.lastGoodSync`) is
    ///   `daytimeVitalsFreshness` old or more, or was on an earlier day; not while the last try failed
    ///   less than `retryAfterFailure` ago (a whole sync that keeps failing would otherwise run again at
    ///   every open, since a failed sync never moves `lastGoodSync`).
    /// Neither while another ring paired to this phone holds syncs back (`retryAfterHold`) nor within
    /// `openRetry` of the last try, as with `openSync`. `night` is what the phone holds of last night;
    /// left out (`.unknown`), the early-morning sync never runs.
    public static func openSync(policy: AutoSyncPolicy, log: PhoneSyncLog, now: Date,
                                night: NightOnPhone = .unknown) -> OpenSync {
        let base = policy.openSync(log, now: now, night: night)
        if base == .sync { return .sync }
        if let held = log.heldBySystemAt, now < held.addingTimeInterval(policy.retryAfterHold) { return .noSync }
        if let tried = log.lastAttempt, now < tried.addingTimeInterval(policy.openRetry) { return .noSync }
        if isInEarlyWakeWindow(policy: policy, now: now), night == .missing,
           !triedNightToday(policy: policy, log: log, now: now) {
            return .sync
        }
        let failedRecently = log.lastAttemptFailed
            && log.lastAttempt.map { now < $0.addingTimeInterval(policy.retryAfterFailure) } ?? false
        if base == .stepsOnly, !failedRecently, now >= policy.wake(on: now),
           now < policy.time(policy.nightRereadEndMinute, on: now) {
            guard let good = log.lastGoodSync, good >= policy.calendar.startOfDay(for: now) else { return .sync }
            if now.timeIntervalSince(good) >= daytimeVitalsFreshness { return .sync }
        }
        return base
    }

    /// Whether a whole sync starting now also reads last night (the sleep and SpO2 requests): whenever
    /// `AutoSyncPolicy.rereadsNight` says so, and in the early morning (`isInEarlyWakeWindow`) for a sync
    /// the person started (`userActive`: opening the app, Sync now) when the last try to read the night
    /// (today's full pull, or a later try) is at least `nightRereadGap` old and the night is not known to be
    /// over, as in `rereadsNight`: no night is stored for today (`.missing`), or the stored night does not
    /// end where it ended before the last read that brought nights back. `.unknown` (the app could not
    /// look) never reads, nor does a stored night that ended on another day (a change of time zone).
    public static func shouldReadNight(policy: AutoSyncPolicy, log: PhoneSyncLog, now: Date,
                                       night: NightOnPhone, userActive: Bool) -> Bool {
        if policy.rereadsNight(log, now: now, night: night) { return true }
        guard userActive, isInEarlyWakeWindow(policy: policy, now: now) else { return false }
        if let tried = [log.lastFullSync, log.nightTriedAt].compactMap({ $0 }).max(),
           now.timeIntervalSince(tried) < policy.nightRereadGap {
            return false
        }
        switch night {
        case .unknown:
            return false
        case .missing:
            return true
        case .ended(let end):
            guard policy.calendar.isDate(end, inSameDayAs: now) else { return false }
            return log.nightEndBeforeReread != end
        }
    }
}
