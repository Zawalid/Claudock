import Foundation
import UserNotifications

/// One notification about an account's limits.
public struct LimitAlert: Equatable, Sendable {
    /// The same id replaces an older notification about the same thing.
    public var id: String
    public var title: String
    public var body: String

    public init(id: String, title: String, body: String) {
        self.id = id
        self.title = title
        self.body = body
    }
}

/// Asks for permission and shows notifications. Tests pass a recorder; the app passes `.system`.
public struct LimitNotifier: Sendable {
    /// Asks macOS once; true when notifications are allowed.
    public var authorize: @Sendable () async -> Bool
    public var post: @Sendable (LimitAlert) async -> Void

    public init(authorize: @escaping @Sendable () async -> Bool, post: @escaping @Sendable (LimitAlert) async -> Void) {
        self.authorize = authorize
        self.post = post
    }

    /// Allowed, and shows nothing.
    public static let silent = LimitNotifier(authorize: { true }, post: { _ in })

    /// macOS notifications. Does nothing when not run as an app bundle (a bare build has no notification centre).
    public static let system = LimitNotifier(
        authorize: {
            guard SystemNotifications.available else { return false }
            SystemNotifications.install()
            return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        },
        post: { alert in
            guard SystemNotifications.available else { return }
            SystemNotifications.install()
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: alert.id, content: content, trigger: nil))
        }
    )
}

/// Shows a notification as a banner even while the window is in front.
private final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

private enum SystemNotifications {
    static let presenter = NotificationPresenter()

    static var available: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static func install() {
        UNUserNotificationCenter.current().delegate = presenter
    }
}
