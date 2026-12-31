import AppKit
import UserNotifications

@MainActor
final class ReminderNotifications: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private let category = "wakecup.timer"
    private nonisolated static let extend = "wakecup.extend"
    var onAction: ((UUID?) -> Void)?

    override init() {
        super.init()
        center.delegate = self
        let category = self.category
        center.getDeliveredNotifications { notifications in
            let previous = notifications.map(\.request).filter { $0.content.categoryIdentifier == category }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: previous.map(\.identifier))
        }
    }

    func authorize() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert])) == true
    }

    func notificationPermission() async -> TimerPreferences.NotificationPermission {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: return .authorized
        case .denied: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    static func openSettings() {
        let pane = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        if let identifier = Bundle.main.bundleIdentifier,
           let url = URL(string: "\(pane)?id=\(identifier)"), NSWorkspace.shared.open(url) { return }
        if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
    }

    private func withdraw(_ id: UUID) {
        center.removePendingNotificationRequests(withIdentifiers: [id.uuidString])
        center.removeDeliveredNotifications(withIdentifiers: [id.uuidString])
    }

    func handle(_ event: SessionReminder.Event, completion: @escaping @MainActor (UUID, Bool) -> Bool) {
        switch event {
        case .withdraw(let id):
            withdraw(id)
        case .submit(let id):
            let action = UNNotificationAction(identifier: Self.extend, title: localized("Extend by 1 hour"))
            center.setNotificationCategories([UNNotificationCategory(identifier: category,
                actions: [action], intentIdentifiers: [])])
            let content = UNMutableNotificationContent()
            content.title = localized("Your Wakecup session is ending soon")
            content.body = localized("Your Mac can sleep again when the timer ends.")
            content.categoryIdentifier = category
            center.add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil)) { [weak self] error in
                let accepted = error == nil
                Task { @MainActor in
                    // The timer may have changed or stopped while the request was pending.
                    if !completion(id, accepted), accepted {
                        self?.withdraw(id)
                    }
                }
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification, withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        completion(.banner)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse, withCompletionHandler completion: @escaping () -> Void) {
        let id = response.actionIdentifier == Self.extend ? UUID(uuidString: response.notification.request.identifier) : nil
        Task { @MainActor in
            onAction?(id)
            completion()
        }
    }
}
