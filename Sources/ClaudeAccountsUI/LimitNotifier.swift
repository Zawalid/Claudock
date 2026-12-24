import Foundation
import UserNotifications

/// One notification about an account's limits.
public struct LimitAlert: Equatable, Sendable {
    /// The same id replaces an older notification about the same thing.
    public var id: String
    public var title: String
    public var body: String
    /// The conversation it is about, so clicking it can go there.
    public var carry: LimitCarry?
    /// The account that has just run out, for the model to add where to go on.
    var ranOut: String?

    public init(id: String, title: String, body: String, carry: LimitCarry? = nil) {
        self.id = id
        self.title = title
        self.body = body
        self.carry = carry
    }
}

/// A conversation cut off by a limit, and where it can go on.
public struct LimitCarry: Equatable, Sendable {
    /// The conversation's id.
    public var conversation: String
    /// The account that ran out.
    public var from: String
    /// The account to go on in, when one can take it.
    public var to: String?
    /// The words of the button, "Continue in Beta"; nil for no button.
    public var button: String?

    public init(conversation: String, from: String, to: String? = nil, button: String? = nil) {
        self.conversation = conversation
        self.from = from
        self.to = to
        self.button = button
    }
}

/// A click on a notification that carried a conversation.
public struct LimitResponse: Equatable, Sendable {
    public var carry: LimitCarry
    /// The button was pressed, not the notification itself.
    public var pressedButton: Bool

    public init(carry: LimitCarry, pressedButton: Bool) {
        self.carry = carry
        self.pressedButton = pressedButton
    }
}

/// Asks for permission and shows notifications. Tests pass a recorder; the app passes `.system`.
public struct LimitNotifier: Sendable {
    /// Asks macOS once; true when notifications are allowed.
    public var authorize: @Sendable () async -> Bool
    public var post: @Sendable (LimitAlert) async -> Void
    /// Says who is told of clicks. Call it at launch: the click that starts the app is delivered right after.
    public var listen: @Sendable (@escaping @Sendable (LimitResponse) -> Void) -> Void

    public init(
        authorize: @escaping @Sendable () async -> Bool, post: @escaping @Sendable (LimitAlert) async -> Void,
        listen: @escaping @Sendable (@escaping @Sendable (LimitResponse) -> Void) -> Void = { _ in }
    ) {
        self.authorize = authorize
        self.post = post
        self.listen = listen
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
            if let carry = alert.carry {
                content.userInfo = SystemNotifications.info(carry)
                if let button = carry.button, let to = carry.to {
                    // A button's words are fixed per category, so there is one category for each account to go on in.
                    let category = "continue.\(to)"
                    var categories = await center.notificationCategories().filter { $0.identifier != category }
                    // In front, so that Claude or Terminal can be brought forward from here.
                    let action = UNNotificationAction(identifier: SystemNotifications.continueAction, title: button, options: [.foreground])
                    categories.insert(UNNotificationCategory(identifier: category, actions: [action], intentIdentifiers: []))
                    center.setNotificationCategories(categories)
                    content.categoryIdentifier = category
                }
            }
            try? await center.add(UNNotificationRequest(identifier: alert.id, content: content, trigger: nil))
        },
        listen: { handler in
            guard SystemNotifications.available else { return }
            SystemNotifications.presenter.tell(handler)
            SystemNotifications.install()
        }
    )
}

/// Shows a notification as a banner even while the window is in front.
private final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (LimitResponse) -> Void)?

    func tell(_ handler: @escaping @Sendable (LimitResponse) -> Void) {
        lock.withLock { self.handler = handler }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void
    ) {
        let pressed = response.actionIdentifier == SystemNotifications.continueAction
        if pressed || response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let carry = SystemNotifications.carry(response.notification.request.content.userInfo) {
            lock.withLock { handler }?(LimitResponse(carry: carry, pressedButton: pressed))
        }
        done()
    }
}

private enum SystemNotifications {
    static let presenter = NotificationPresenter()
    static let continueAction = "continue"

    static func info(_ carry: LimitCarry) -> [String: String] {
        var info = ["conversation": carry.conversation, "from": carry.from]
        info["to"] = carry.to
        info["button"] = carry.button
        return info
    }

    static func carry(_ info: [AnyHashable: Any]) -> LimitCarry? {
        guard let conversation = info["conversation"] as? String, let from = info["from"] as? String else { return nil }
        return LimitCarry(conversation: conversation, from: from, to: info["to"] as? String, button: info["button"] as? String)
    }

    static var available: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static func install() {
        UNUserNotificationCenter.current().delegate = presenter
    }
}
