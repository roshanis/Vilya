import Foundation
import RingDiaryCore
import RingKit
import RingSync
import UIKit
import UserNotifications

extension RingSyncModel {
    // MARK: the 08:30 reminder

    /// Turning the reminder on asks for notification permission (only then).
    func setReminders(_ on: Bool) {
        guard !isDemo else {
            remindersOn = on
            return
        }
        guard on else {
            remindersOn = false
            defaults.set(false, forKey: Key.reminders)
            planReminders()
            return
        }
        Task {
            let granted = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])) ?? false
            remindersOn = granted
            defaults.set(granted, forKey: Key.reminders)
            if !granted {
                message = Self.notificationsOff
            }
            planReminders()
        }
    }

    /// What the Ring tab says when the person turned a reminder on and notifications are not allowed.
    private static let notificationsOff =
        "Notifications are off for Raavu. Turn them on in Settings > Notifications > Raavu."

    /// Dated 08:30 reminders for the next 7 days, today's only while last night is not in. Renewed at
    /// every run and after every sync, so they keep coming even if the app is not opened for days.
    func planReminders() {
        let center = UNUserNotificationCenter.current()
        let policy = self.policy
        let dates = remindersOn && pinStore.load() != nil
            ? policy.reminderDates(log, now: Date(), nightEnd: night.end) : []
        let previous = reminderPlan
        reminderPlan = Task {
            await previous?.value
            let ours = await center.pendingNotificationRequests().map(\.identifier)
                .filter { $0.hasPrefix(MorningReminder.idPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: ours)
            for date in dates {
                let content = UNMutableNotificationContent()
                content.title = MorningReminder.title
                content.body = MorningReminder.body
                content.sound = .default
                let when = policy.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                let request = UNNotificationRequest(identifier: policy.reminderID(date), content: content,
                                                    trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
                try? await center.add(request)
            }
        }
    }

    // MARK: the Monday notification

    /// Turning the early-warning notice on asks for notification permission (only then), as the Monday
    /// notification does; with a no, the switch stays off and the Ring tab says where notifications are turned on.
    func setDriftNotice(_ on: Bool) {
        guard !isDemo else {
            driftNoticeOn = on
            return
        }
        guard on else {
            driftNoticeOn = false
            defaults.set(false, forKey: Key.driftNotice)
            return
        }
        Task {
            let granted = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])) ?? false
            driftNoticeOn = granted
            defaults.set(granted, forKey: Key.driftNotice)
            if !granted {
                message = Self.notificationsOff
            }
        }
    }

    /// After a read of the phone's data: one notification when the nudge (`BodyDrift`) is on Today and
    /// `DriftNotice.shouldNotify` says so (switch on, a waking hour, once per run of nights). It requests immediate
    /// delivery and shows no numbers. Never in sample mode. One at a time (`DriftNotice.Sending`), and the day is
    /// saved only after iOS has taken the notice with notifications allowed, so a refused one (or one while
    /// notifications are off in Settings) is tried again at a later read.
    func postDriftNoticeIfDue(_ snap: PhoneRingStore.Snapshot) {
        guard !isDemo, let today = WallMinute(instant: Date(), timeZone: .current) else { return }
        let day = today.ringDay.iso
        guard snap.summary?.day == day else { return }
        if DriftNotice.previousRunEnded(day: day, nights: snap.drift?.nights,
                                        lastNotifiedDay: defaults.string(forKey: Key.driftNotified)) {
            // Remember the observed break even if this run reaches the 14-night cap before a retry.
            defaults.removeObject(forKey: Key.driftNotified)
        }
        guard DriftNotice.shouldNotify(on: driftNoticeOn, day: day, nights: snap.drift?.nights,
                                       lastNotifiedDay: defaults.string(forKey: Key.driftNotified),
                                       minuteOfDay: today.minuteOfDay, wakeMinute: wakeMinute,
                                       snapshotDay: snap.summary?.day) else { return }
        guard driftSending.begin(day: day) else { return }
        let content = UNMutableNotificationContent()
        content.title = DriftNotice.title
        content.body = DriftNotice.body
        content.sound = .default
        content.categoryIdentifier = DriftNotice.category
        let request = UNNotificationRequest(identifier: DriftNotice.id(day: day), content: content, trigger: nil)
        Task {
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            var added = false
            // Permission can return on another day, after quiet hours start, or after a new read.
            if driftNoticeOn, status == .authorized || status == .provisional, !isDemo,
               let now = WallMinute(instant: Date(), timeZone: .current),
               let latest = lastPhoneSnapshot, latest.summary?.day == day,
               DriftNotice.shouldNotify(on: driftNoticeOn, day: now.ringDay.iso, nights: latest.drift?.nights,
                                        lastNotifiedDay: defaults.string(forKey: Key.driftNotified),
                                        minuteOfDay: now.minuteOfDay, wakeMinute: wakeMinute, snapshotDay: day) {
                do {
                    try await center.add(request)
                    added = true
                } catch {
                    added = false
                }
            }
            if let sent = driftSending.finish(added: added) {
                defaults.set(sent, forKey: Key.driftNotified)
            }
        }
    }

    /// Turning the Monday notification on asks for notification permission (only then), as the morning
    /// reminder does. When the answer is no, the switch stays off and the Ring tab says where notifications
    /// are turned on. After an earlier no, iOS does not ask again: the answer is no at once, with the same
    /// result.
    func setWeekReminder(_ on: Bool) {
        guard !isDemo else {
            weekReminderOn = on
            return
        }
        guard on else {
            weekReminderOn = false
            defaults.set(false, forKey: Key.weekReminder)
            planWeekReminders()
            return
        }
        Task {
            let granted = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])) ?? false
            weekReminderOn = granted
            defaults.set(granted, forKey: Key.weekReminder)
            if !granted {
                message = Self.notificationsOff
            }
            planWeekReminders()
        }
    }

    /// Dated Monday notifications for the next 2 Mondays (`WeekReminder.dates`), while the switch is on, a
    /// ring is chosen and the phone holds ring data, leaving out the Monday of the last week the card
    /// showed. Renewed whenever `planAutomaticSync()` runs, when the card shows another week and when the
    /// switch changes. It removes only pending notifications whose identifier starts with "week-", so the
    /// morning reminders and the expiry warnings stay as they are. Each plan starts once the one before
    /// has finished, so the newest plan is the one that stays.
    func planWeekReminders() {
        let center = UNUserNotificationCenter.current()
        let calendar = policy.calendar
        let dates = weekReminderOn && pinStore.load() != nil && phoneHasData
            ? WeekReminder.dates(now: Date(), wakeMinute: wakeMinute,
                                 seenWeekEnd: defaults.string(forKey: Key.weekSeen), calendar: calendar) : []
        let previous = weekPlan
        weekPlan = Task {
            await previous?.value
            let ours = await center.pendingNotificationRequests().map(\.identifier)
                .filter { $0.hasPrefix(WeekReminder.idPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: ours)
            for date in dates {
                let content = UNMutableNotificationContent()
                content.title = WeekReminder.title
                content.body = WeekReminder.body
                content.sound = .default
                content.categoryIdentifier = WeekReminder.category
                let when = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                let request = UNNotificationRequest(identifier: WeekReminder.id(date, calendar: calendar), content: content,
                                                    trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
                try? await center.add(request)
            }
        }
    }

    // MARK: the app-expiry warnings

    /// When this install stops opening (free Apple ID: 7 days after install), or nil.
    static let appExpiryDate: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return AppExpiry.expirationDate(profile: data)
    }()

    /// A notification the evening before the app stops opening, and one that morning. Asks for
    /// notification permission once if it was never asked, and only while the app is on screen (a plan
    /// made in the background leaves the question to the next open; the 08:30 reminder asks only when
    /// switched on); does nothing if the answer was no. Renewed with the reminders, so a reinstall moves
    /// them. Each plan waits for the one before, as the Monday notifications' plans do.
    func planExpiryWarnings() {
        let calendar = policy.calendar
        let warnings = AppExpiry.warnings(expiration: Self.appExpiryDate, now: Date(), calendar: calendar)
        let center = UNUserNotificationCenter.current()
        let canPrompt = UIApplication.shared.applicationState == .active
        let previous = expiryPlan
        expiryPlan = Task {
            await previous?.value
            let ours = await center.pendingNotificationRequests().map(\.identifier)
                .filter { $0.hasPrefix(AppExpiry.warningIDPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: ours)
            guard !warnings.isEmpty else { return }
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined && canPrompt {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
                status = await center.notificationSettings().authorizationStatus
            }
            guard status == .authorized || status == .provisional else { return }
            for w in warnings {
                let content = UNMutableNotificationContent()
                content.title = w.title
                content.body = w.body
                content.sound = .default
                let when = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: w.date)
                let request = UNNotificationRequest(identifier: w.id, content: content,
                                                    trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
                try? await center.add(request)
            }
        }
    }

}
