import Foundation
import UserNotifications
import PulseDeckCore

/// Never instantiated by an unbundled CLI or unit tests. current() can abort without a bundle.
final class SystemNotificationBackend: NSObject, NotificationBackend, UNUserNotificationCenterDelegate {
    var onResponse: ((SessionIdentity) -> Void)?
    var foregroundAllowed: (() -> Bool)?
    private let center: UNUserNotificationCenter
    static func makeIfBundled() -> NotificationBackend? {
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil,
              Bundle.main.object(forInfoDictionaryKey: "CFBundleExecutable") != nil else { return nil }
        return SystemNotificationBackend()
    }
    private override init() {
        center = UNUserNotificationCenter.current()
        super.init(); center.delegate = self
    }
    func status(_ completion: @escaping (NotificationAuthorization) -> Void) {
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral: completion(.authorized)
            case .denied: completion(.denied)
            case .notDetermined: completion(.notDetermined)
            @unknown default: completion(.unavailable)
            }
        }
    }
    func requestAuthorization(_ completion: @escaping (Bool, Error?) -> Void) {
        center.requestAuthorization(options: [.alert, .sound], completionHandler: completion)
    }
    func add(_ notification: SessionNotification, completion: @escaping (Error?) -> Void) {
        let content = UNMutableNotificationContent()
        content.title = notification.title; content.body = notification.body; content.sound = .default
        content.userInfo = ["sessionID": notification.identity.sessionID]
        if let agent = notification.identity.agentID { content.userInfo["agentID"] = agent }
        center.add(UNNotificationRequest(identifier: notification.identifier, content: content, trigger: nil), withCompletionHandler: completion)
    }
    func cancel(_ identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(foregroundAllowed?() == true ? [.banner, .sound] : [])
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        defer { completionHandler() }
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let session = response.notification.request.content.userInfo["sessionID"] as? String else { return }
        onResponse?(SessionIdentity(sessionID: session, agentID: response.notification.request.content.userInfo["agentID"] as? String))
    }
}
