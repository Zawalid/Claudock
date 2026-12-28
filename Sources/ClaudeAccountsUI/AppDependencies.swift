import AppKit
import Foundation
import ClaudeAccountsCore

/// Everything the window model needs from the machine. Tests pass temp folders, a fake process lister
/// and a manual sleep; the app passes `live()`.
public struct AppDependencies: Sendable {
    /// Support folder, home, legacy `copies.json`, process lister, eligibility and Claude's Info.plist.
    /// The same context the command-line tool uses, so both read accounts the same way.
    public var context: RunnerContext
    /// Waits between refreshes of the running state. Throws when its task is cancelled.
    public var sleep: @Sendable (Duration) async throws -> Void
    /// The current time, for "updated" stamps.
    public var now: @Sendable () -> Date
    /// Time between two passes of the refresh loop.
    public var refreshInterval: Duration
    /// Every this many passes the loop also re-runs the guard, stale and backup checks; the other passes only
    /// look at which copies are running (a change there triggers a full pass at once).
    public var fullRefreshEvery: Int
    /// Finds each account's launcher app.
    public var launcherLocator: LauncherLocator
    /// Builds a launcher app for a new account.
    public var launcherBuilder: LauncherBuilding
    /// The `claude-accounts` tool the shell aliases and new launchers call, when the config names none (or names
    /// one that is gone): the stable `~/.local/bin/claude-accounts` link when it works, so moving the app does not
    /// break them, else the tool inside the app bundle (or next to the app in a build folder).
    public var enginePath: String
    /// The shell file holding the managed alias block, `<home>/.zshrc`.
    public var zshrc: URL
    /// Where the shell file is backed up before each change, `<support>/zshrc-backups`.
    public var zshrcBackupDir: URL
    /// Where `config.json` is copied before the add and remove flows rewrite it, `<support>/config-backups`.
    public var configBackupDir: URL
    /// The app's one write gate, shared by every model built from these dependencies.
    public var writeGate: WriteGate
    /// The app's own settings (backup destinations), `<support>/app-settings.json`.
    public var settingsURL: URL
    /// Asks the user for a folder (an open panel in the app). Nil when they cancel.
    public var chooseFolder: @MainActor @Sendable (_ prompt: String, _ startingAt: URL?) async -> URL?
    /// Opens an app (a launcher). Tests pass a recorder; the app opens it with Launch Services.
    public var openApplication: @MainActor @Sendable (URL) -> Void
    /// Asks an app to quit, the way Command Q does. False when it cannot be asked. Only the real app passes one.
    public var quitApplication: @MainActor @Sendable (Int32) -> Bool
    /// The normal Claude app, which the main account opens (it has no launcher).
    public var claudeApp: URL
    /// Shows a file or folder in Finder.
    public var reveal: @MainActor @Sendable (URL) -> Void
    /// Shows the limit notifications. Tests pass a recorder.
    public var notifier: LimitNotifier
    /// Hands conversations to the desktop app. Tests pass a recorder; only the real app passes `.system`.
    public var desktop: DesktopLinker
    /// The update checks. Only the real app passes one.
    public var updates: AppUpdates
    /// Asks about running Claude Code processes, for the session panel.
    public var processes: any ProcessInspector = SystemProcessInspector()
    /// Downloads from GitHub and runs `claude` for "Add from GitHub". Only the real app passes `.system`.
    public var github: GitHubTools = .none
    /// The desktop app's message box, for replying from the session panel. Only the real app passes `.system`.
    public var claudeWindow: ClaudeWindow = .none
    /// Asks each account's Claude Code how full its limits are. Only the real app passes `.system`.
    public var usage: UsageAsker = .none

    public init(
        context: RunnerContext,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> Date = { Date() },
        refreshInterval: Duration = .seconds(5),
        fullRefreshEvery: Int = 12,
        launcherLocator: LauncherLocator? = nil,
        launcherBuilder: LauncherBuilding? = nil,
        enginePath: String? = nil,
        chooseFolder: (@MainActor @Sendable (String, URL?) async -> URL?)? = nil,
        openApplication: (@MainActor @Sendable (URL) -> Void)? = nil,
        reveal: (@MainActor @Sendable (URL) -> Void)? = nil,
        notifier: LimitNotifier = .silent,
        desktop: DesktopLinker = .none,
        updates: AppUpdates = .none,
        quitApplication: @escaping @MainActor @Sendable (Int32) -> Bool = { _ in false }
    ) {
        self.quitApplication = quitApplication
        self.updates = updates
        self.notifier = notifier
        self.desktop = desktop
        self.context = context
        self.sleep = sleep
        self.now = now
        self.refreshInterval = refreshInterval
        self.fullRefreshEvery = max(1, fullRefreshEvery)
        self.launcherLocator = launcherLocator ?? .live(home: context.home)
        let reference = engineReferenceURL(appBundle: HelperTools.appBundle, home: context.home) ?? HelperTools.engine
        self.launcherBuilder = launcherBuilder ?? .live(remover: context.remover, engine: reference)
        self.enginePath = enginePath ?? reference?.path ?? "claude-accounts"
        self.zshrc = context.home.appendingPathComponent(".zshrc")
        self.zshrcBackupDir = context.supportDir.appendingPathComponent("zshrc-backups", isDirectory: true)
        self.configBackupDir = context.supportDir.appendingPathComponent("config-backups", isDirectory: true)
        self.writeGate = WriteGate(lockDirectory: context.supportDir)
        self.settingsURL = context.supportDir.appendingPathComponent("app-settings.json")
        self.chooseFolder = chooseFolder ?? { prompt, start in await FolderChooser.choose(prompt: prompt, startingAt: start) }
        self.openApplication = openApplication ?? { url in NSWorkspace.shared.open(url) }
        self.claudeApp = URL(fileURLWithPath: "/Applications/Claude.app", isDirectory: true)
        self.reveal = reveal ?? { url in NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    /// The real machine. Reads the same variables as the command-line tool (`CLAUDE_ACCOUNTS_HOME`,
    /// `CLAUDE_ACCOUNTS_HOME_OVERRIDE`, `CLAUDE_ACCOUNTS_LEGACY_COPIES`, ...). When no legacy file is named,
    /// the old scripts' `copies.json` in its usual place is offered for the first-run import.
    public static func live(
        environment: [String: String] = ProcessInfo.processInfo.environment, updates: AppUpdates = .none
    ) -> AppDependencies {
        var context = RunnerContext.fromEnvironment(environment)
        if context.legacyCopies == nil {
            context.legacyCopies = defaultLegacyCopies(home: context.home)
        }
        var dependencies = AppDependencies(
            context: context, notifier: .system, desktop: .system, updates: updates,
            quitApplication: { NSRunningApplication(processIdentifier: $0)?.terminate() ?? false }
        )
        dependencies.github = .system
        dependencies.claudeWindow = .system
        dependencies.usage = .system
        return dependencies
    }

    /// `~/Personal/Projects/ClaudeAccounts/copies.json`, where the old scripts keep their list.
    public static func defaultLegacyCopies(home: URL) -> URL {
        home.appendingPathComponent("Personal/Projects/ClaudeAccounts/copies.json")
    }
}
