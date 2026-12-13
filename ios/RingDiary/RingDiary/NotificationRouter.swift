import RingDiaryCore
import UserNotifications

/// The app's notification delegate, held by `RingSyncModel` and set in its `start()`. It handles a tap on a
/// notification and nothing else: a tap on the Monday notification of the weekly summary (category
/// `WeekReminder.category`) asks for the Trends tab, and a tap on the early-warning notice (`DriftNotice.category`) for Today; a tap on any other notification (the morning reminder,
/// the expiry warnings) opens the app as before and changes nothing. It has no `willPresent`, so a
/// notification that comes while the app is open is not shown, as before.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    /// iOS calls this on a thread of its choosing. The completion handler is called once, when this returns,
    /// for every notification. Only the default action (the notification itself was tapped) counts as a tap;
    /// any other action is left alone.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        defer { completionHandler() }
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        switch response.notification.request.content.categoryIdentifier {
        case WeekReminder.category:
            Task { @MainActor in RingSyncModel.shared.requestedTab = .trends }
        case DriftNotice.category:
            // The early-warning notice: Today, where the nudge's card is.
            Task { @MainActor in RingSyncModel.shared.requestedTab = .today }
        default:
            return
        }
    }
}
