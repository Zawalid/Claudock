/// The update checks, as the window sees them. The app target fills this in with Sparkle; a build without an update
/// key, a test and a bare `swift run` have none.
public struct AppUpdates: Sendable {
    public var isAvailable: Bool
    public var automaticallyChecks: @MainActor @Sendable () -> Bool
    public var setAutomaticallyChecks: @MainActor @Sendable (Bool) -> Void
    public var checkNow: @MainActor @Sendable () -> Void

    public init(
        isAvailable: Bool,
        automaticallyChecks: @escaping @MainActor @Sendable () -> Bool,
        setAutomaticallyChecks: @escaping @MainActor @Sendable (Bool) -> Void,
        checkNow: @escaping @MainActor @Sendable () -> Void
    ) {
        self.isAvailable = isAvailable
        self.automaticallyChecks = automaticallyChecks
        self.setAutomaticallyChecks = setAutomaticallyChecks
        self.checkNow = checkNow
    }

    public static let none = AppUpdates(isAvailable: false, automaticallyChecks: { false }, setAutomaticallyChecks: { _ in }, checkNow: {})
}
