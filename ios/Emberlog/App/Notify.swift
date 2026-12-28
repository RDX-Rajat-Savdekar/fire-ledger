import BackgroundTasks
import EmberlogCore
import UserNotifications

/// Messages made by the phone itself. No push server is involved, so they come only when the app gets to check.
final class Notify: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notify()
    nonisolated static let refresh = "local.emberlog.refresh"  // also in Info.plist

    func start() { UNUserNotificationCenter.current().delegate = self }

    /// Asked when the first place is saved, because only then does the question make sense. Tests turn it off.
    func ask() async {
        if UserDefaults.standard.bool(forKey: "noAlerts") { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func allowed() async -> Bool { await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized }

    func send(_ news: [News]) async {
        for n in news {
            let c = UNMutableNotificationContent()
            (c.title, c.body, c.sound) = (n.title, n.body + " Not official: follow local officials.", .default)
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: n.key, content: c, trigger: nil))
        }
    }

    /// iOS decides if and when this happens; fifteen minutes is only the earliest.
    func planRefresh() {
        let r = BGAppRefreshTaskRequest(identifier: Self.refresh)
        r.earliestBeginDate = .now + 15 * 60
        try? BGTaskScheduler.shared.submit(r)
    }

    /// Without this, iOS hides messages while the app is open.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }
}
