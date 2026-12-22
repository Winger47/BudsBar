import BudsCore
import UserNotifications

/// Shows Mac notifications for low earbuds.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// Nil when run as a bare program, because notifications need an app bundle.
    private let center: UNUserNotificationCenter?

    override init() {
        center = Bundle.main.bundleIdentifier == nil ? nil : .current()
        super.init()
        center?.delegate = self
    }

    func askPermission() {
        center?.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func show(_ alert: LowBatteryAlerts.Alert) {
        let content = UNMutableNotificationContent()
        content.title = "\(alert.isRightBud ? "Right" : "Left") earbud at \(alert.percent)%"
        content.body = alert.percent <= 10 ? "It will run out soon. Put it in the case." : "Charge it when you can."
        content.sound = .default
        // One identifier per bud, so a newer alert replaces the older one.
        let id = alert.isRightBud ? "low-right" : "low-left"
        center?.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// Without this, macOS hides the notification while BudsBar is the front app.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
