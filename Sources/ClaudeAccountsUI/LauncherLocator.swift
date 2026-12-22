import Foundation
import ClaudeAccountsCore

/// Whether an account has a launcher app the window can open.
public enum LauncherStatus: Equatable, Sendable {
    /// The default copy is opened like any app; it has no launcher.
    case notApplicable
    /// `~/Applications/Claude – <Label>.app` exists and looks complete.
    case available(URL)
    /// No launcher at the expected path.
    case missing(String)
    /// A launcher exists but its settings or executable are incomplete.
    case needsRepair(URL)

    public var isLaunchable: Bool {
        if case .available = self { return true }
        return false
    }

    /// Tooltip for the Launch button.
    public var help: String {
        switch self {
        case .notApplicable:
            return ""
        case .available:
            return "Open this account's Claude copy through its launcher"
        case .missing(let path):
            return "No launcher found at \((path as NSString).abbreviatingWithTildeInPath)"
        case .needsRepair(let url):
            return "The launcher at \((url.path as NSString).abbreviatingWithTildeInPath) is incomplete and needs to be rebuilt"
        }
    }
}

/// Finds an account's launcher app. Reads only.
public struct LauncherLocator: Sendable {
    /// The folder holding the launchers, `~/Applications`.
    public var applicationsFolder: URL
    /// Whether a launcher bundle needs rebuilding.
    public var needsRepair: @Sendable (URL) -> Bool

    public init(applicationsFolder: URL, needsRepair: @escaping @Sendable (URL) -> Bool = { launcherNeedsRepair($0) }) {
        self.applicationsFolder = applicationsFolder
        self.needsRepair = needsRepair
    }

    /// `<home>/Applications`.
    public static func live(home: URL) -> LauncherLocator {
        LauncherLocator(applicationsFolder: home.appendingPathComponent("Applications", isDirectory: true))
    }

    public func status(for account: AccountCopy) -> LauncherStatus {
        if account.isDefault { return .notApplicable }
        guard let name = try? LauncherNaming.bundleName(label: account.label) else {
            return .missing(applicationsFolder.appendingPathComponent("Claude – \(account.label).app").path)
        }
        let bundle = applicationsFolder.appendingPathComponent(name, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: bundle.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .missing(bundle.path)
        }
        return needsRepair(bundle) ? .needsRepair(bundle) : .available(bundle)
    }
}
