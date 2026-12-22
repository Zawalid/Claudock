import ClaudeAccountsUI
import Foundation
import Sparkle

/// In-app updates through Sparkle. The feed is the appcast attached to the latest GitHub release, and every update is
/// checked against the public key in Info.plist before anything is installed. Checks are off until turned on in Settings.
///
/// A build without a key (a bare `swift run`, or a copy made before the key exists) never starts the updater, so it
/// never talks to a server it cannot verify.
@MainActor
final class AppUpdater: NSObject, SPUUpdaterDelegate {
    static let shared = AppUpdater()

    private var controller: SPUStandardUpdaterController?

    private override init() {
        super.init()
        guard Self.hasPublicKey else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    }

    var updates: AppUpdates {
        guard let updater = controller?.updater else { return .none }
        return AppUpdates(
            isAvailable: true,
            automaticallyChecks: { updater.automaticallyChecksForUpdates },
            setAutomaticallyChecks: { updater.automaticallyChecksForUpdates = $0 },
            checkNow: { [weak self] in self?.controller?.checkForUpdates(nil) }
        )
    }

    private static var hasPublicKey: Bool {
        guard let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String else { return false }
        return !key.isEmpty && !key.hasPrefix("REPLACE")
    }

    #if DEBUG
    /// Debug builds only: a local appcast, to try an update without publishing one.
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        ProcessInfo.processInfo.environment["CLAUDOCK_FEED_URL"]
    }
    #endif
}
