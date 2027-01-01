import Foundation
import Observation
import SwiftUI
import ClaudeAccountsCore

/// What the sidebar has selected.
public enum Selection: Hashable, Sendable {
    case home
    case overview
    case account(String)
    case sessions
    case projects
    case project(String)
    case skills, agents, plugins, mcp, instructions, unused
    case usage, limits
    case backups, activity, health
    case settings

    /// A string form for remembering the selection between launches.
    public var storageValue: String {
        switch self {
        case .home: return "home"
        case .overview: return "overview"
        case .account(let id): return "account:\(id)"
        case .sessions: return "sessions"
        case .projects: return "projects"
        case .project(let id): return "project:\(id)"
        case .skills: return "skills"
        case .agents: return "agents"
        case .plugins: return "plugins"
        case .mcp: return "mcp"
        case .instructions: return "instructions"
        case .unused: return "unused"
        case .usage: return "usage"
        case .limits: return "limits"
        case .backups: return "backups"
        case .activity: return "activity"
        case .health: return "health"
        case .settings: return "settings"
        }
    }

    public init?(storageValue: String) {
        let simple: [String: Selection] = [
            "home": .home, "overview": .overview, "sessions": .sessions, "projects": .projects, "skills": .skills,
            "agents": .agents, "plugins": .plugins, "mcp": .mcp, "instructions": .instructions, "unused": .unused, "usage": .usage,
            "limits": .limits, "backups": .backups, "activity": .activity, "health": .health, "settings": .settings,
        ]
        if let value = simple[storageValue] {
            self = value
        } else if storageValue.hasPrefix("account:"), storageValue.count > "account:".count {
            self = .account(String(storageValue.dropFirst("account:".count)))
        } else if storageValue.hasPrefix("project:"), storageValue.count > "project:".count {
            self = .project(String(storageValue.dropFirst("project:".count)))
        } else {
            return nil
        }
    }
}

/// The tabs of an account page.
public enum AccountTab: String, CaseIterable, Sendable {
    case overview, sessions, library, setup
}

/// A conversation another account has that a sync would bring into this one.
public struct WaitingConversation: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    /// The last folder name of the conversation's working folder, or empty.
    public var project: String
    public var date: Date?
    /// The conversation exists here already and has newer activity elsewhere (it is refreshed, not added).
    public var isContinued: Bool
    /// The label of the account it comes from.
    public var sourceLabel: String

    public init(id: String, title: String, project: String, date: Date?, isContinued: Bool, sourceLabel: String) {
        self.id = id
        self.title = title
        self.project = project
        self.date = date
        self.isContinued = isContinued
        self.sourceLabel = sourceLabel
    }
}

/// What the window knows about one account right now.
public struct AccountStatus: Equatable, Sendable {
    /// The account's Claude desktop copy is running (or the process list could not be read, which counts
    /// as running so nothing is ever written into a copy that might be open).
    public var desktopRunning: Bool
    /// The compatibility guard found no problems.
    public var guardOK: Bool
    /// Another copy has sessions, or newer conversations, that a sync would bring into this one.
    public var staleWarning: Bool
    /// The newest backup that recorded a change inside this account's folders: the last sync, undo or
    /// restore that wrote into it. Shown as "Last change". Nil when none did.
    public var lastSync: Date?
    /// The process list could not be read, so `desktopRunning` is true only because nothing can rule it out.
    public var runningUnverified: Bool
    /// What a sync would bring into this account from the others: conversations it lacks (added) and ones it has
    /// with newer activity elsewhere (continued), newest first.
    public var waiting: [WaitingConversation]

    public init(
        desktopRunning: Bool, guardOK: Bool, staleWarning: Bool, lastSync: Date?, runningUnverified: Bool = false,
        waiting: [WaitingConversation] = []
    ) {
        self.desktopRunning = desktopRunning
        self.guardOK = guardOK
        self.staleWarning = staleWarning
        self.lastSync = lastSync
        self.runningUnverified = runningUnverified
        self.waiting = waiting
    }

    public var waitingNew: Int { waiting.filter { !$0.isContinued }.count }
    public var waitingContinued: Int { waiting.filter(\.isContinued).count }
}

/// Whether the account list could be read.
public enum LoadState: Equatable, Sendable {
    /// Nothing read yet.
    case loading
    /// At least one account.
    case ready
    /// No config and no legacy list, or a config with no accounts.
    case empty
    /// The config or the legacy list exists but could not be read. Nothing was overwritten.
    case failed(String)
}

/// The window's state. Engine calls run off the main actor; their results are applied here.
@MainActor
@Observable
public final class AppModel {
    /// The tab of the open account page.
    public var accountTab: AccountTab = .overview
    /// A dialog of the new pages, shown over the window (see `present`).
    var custom: CustomSheet?
    /// The folders noted before a reorganization, while one is open.
    var reorganizing: Preparation?
    /// The search palette (Command-K) is open.
    public var showPalette = false
    /// Conversations, library, usage and the rest the new pages show beyond the accounts.
    let workspace = Workspace()
    public private(set) var accounts: [AccountCopy] = []
    public private(set) var status: [String: AccountStatus] = [:]
    /// The latest guard report per account id, for the detail pane.
    public private(set) var reports: [String: GuardReport] = [:]
    /// What each extra account shares with the main one.
    public private(set) var sharing: [String: AccountSharing] = [:]
    public private(set) var loadState: LoadState = .loading
    /// There is no `config.json`: the accounts shown come from the old `copies.json`, read only, and every write
    /// is refused until the owner imports the setup (`previewLegacyImport`, then `confirmLegacyImport`).
    public private(set) var legacyImportPending = false
    /// What the import would do, shown before it runs. Nil when no preview is open.
    public private(set) var legacyImportPreview: [String]?
    /// The preview found a reason the import cannot run now (exit 2 or an error); Import stays off.
    public private(set) var legacyImportBlocked = false
    /// The last import stopped with an error: the dialog stays open and says why.
    public private(set) var legacyImportFailed = false
    /// The outcome of the last import, in words.
    public private(set) var legacyImportMessage: String?
    /// A launcher rebuild waiting for confirmation. Nil when none is shown.
    public private(set) var launcherRebuild: LauncherRebuildPreview?
    /// The outcome of the last launcher rebuild, in words.
    public private(set) var launcherRebuildMessage: String?
    public private(set) var lastRefreshed: Date?
    /// A full refresh (guard, stale and backup checks) is in flight.
    public private(set) var isRefreshing = false
    /// Number of status updates applied, full or running-only.
    public private(set) var refreshCount = 0
    /// Number of full passes started (guard, stale and backup checks).
    public private(set) var fullPassCount = 0
    public var selection: Selection? {
        didSet {
            // The library pages read the folders again each time they are opened, so what changed outside shows up.
            if selection == .skills || selection == .agents || selection == .instructions { Task { await libraryFiles.reload() } }
            // The conversation pages read the session files again when opened, at most every few seconds.
            if selection == .plugins || selection == .mcp {
                Task {
                    await sessionFiles.reload(maxAge: 30)
                    await pluginFiles.reload()
                }
            }
            if selection == .unused {
                Task {
                    await libraryFiles.reload()
                    await pluginFiles.reload()
                    await toolUse.reload()
                }
            }
            if selection == .limits { Task { await usageFiles.ask(maxAge: 120) } }
            if selection == .usage || selection == .home || selection == .limits {
                Task {
                    await usageFiles.reload(maxAge: 60)
                    // Both name conversations.
                    if selection == .usage || selection == .limits { await sessionFiles.reload(maxAge: 30) }
                }
            }
            if selection == .activity || selection == .backups || selection == .home {
                Task {
                    if selection == .home { await backups.load() }
                    if selection == .backups { await pluginFiles.reload() }
                    await safetyFiles.reload(maxAge: 5)
                    if selection == .home { await runHealthChecks(refreshFirst: false) }
                }
            }
            if selection == .health { Task { await runHealthChecks(refreshFirst: true) } }
            if selection == .home || selection == .sessions || selection == .projects || isProjectPage(selection) {
                Task { await sessionFiles.reload(maxAge: 5) }
            }
        }
    }
    /// The account last looked at; the overview reads its plan ahead.
    public var chosenAccountId: String?
    /// Bumped when a file the Settings page shows was written, so it reads it again.
    var settingsRevision = 0
    /// The sync panel of the selected account.
    public let syncPanel: SyncPanelModel
    /// The share switches of the selected account.
    public let share: ShareModel
    /// The Backups view.
    public let backups: BackupsModel
    /// The tools of the Settings page.
    public let tools: ToolsModel
    /// Skills, agents and commands read from and written to the accounts' real folders.
    let libraryFiles: LibraryFilesModel
    /// Conversations and projects read from the accounts' real session files.
    let sessionFiles: SessionFilesModel
    /// Plugins, marketplaces and MCP servers read from the accounts' real folders.
    let pluginFiles: PluginFilesModel
    /// Usage counted from the accounts' transcripts.
    let usageFiles: UsageFilesModel
    let toolUse: ToolUseModel
    /// The sessions running now, for the session panel and the menu bar count.
    let live: LiveSessionsModel
    /// The session panel, its shortcut and its watch. Set up by the app, not by tests.
    @ObservationIgnored var sessionPanel: SessionPanelController?
    /// Activity, read from the backup folders every change leaves behind.
    let safetyFiles: SafetyFilesModel
    /// The account whose Bring in now dialog is open.
    public var bringInAccountId: String?

    /// Opens the bring in dialog for an account. The plan follows `focusedAccount`, which names this account while the
    /// dialog is open, so the dialog can never apply another account's plan.
    func presentRealBringIn(into id: String) {
        guard account(id: id) != nil else { return }
        bringInAccountId = id
        Task { await syncPanel.show(destination: id, accounts: accounts) }
    }
    /// The Name and badge dialog, while it is open.
    public var rename: RenameAccountModel?
    /// A short message shown at the top of the window for a moment.
    public private(set) var toast: String?
    /// A button on the toast, such as Undo.
    private(set) var toastAction: ToastAction?
    /// The add-account sheet, while it is open.
    public var addAccount: AddAccountModel?
    /// The welcome, while it covers the window.
    public private(set) var onboarding: OnboardingModel?
    /// The remove-account confirmation, while it is open.
    public var removal: RemoveAccountModel?

    /// Names every environment override in effect (folders, and in debug builds the fake process list, trash and
    /// legacy list), so a window working against anything but the real setup always says so. Nil when none is set.
    public var overrideBanner: String? {
        let names = dependencies.context.testingOverrides
        guard !names.isEmpty else { return nil }
        return "Override active: \(names.joined(separator: ", ")). This window may not be working with your real accounts or running checks."
    }

    @ObservationIgnored let dependencies: AppDependencies

    /// The clock of the app, so pages and tests agree on "now".
    func now() -> Date { dependencies.now() }
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    /// The slow watch of the menu bar item (`AppModelMenuBar`).
    @ObservationIgnored var menuBarTask: Task<Void, Never>?
    @ObservationIgnored var limitAlertTracker = LimitAlertTracker()
    @ObservationIgnored var sessionAlertTracker = SessionAlertTracker()
    /// Bumped by every full refresh; a result is applied only while it is still the latest.
    @ObservationIgnored private var generation = 0
    /// Another full pass was asked for while one was in flight.
    @ObservationIgnored private var pendingFull = false
    /// Who waits for the pass in flight, and for the ones queued behind it, to end.
    @ObservationIgnored private var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    /// The checks were asked for again while they were running.
    @ObservationIgnored private var healthAgain = false

    public init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        syncPanel = SyncPanelModel(dependencies: dependencies)
        share = ShareModel(dependencies: dependencies)
        backups = BackupsModel(dependencies: dependencies)
        tools = ToolsModel(dependencies: dependencies)
        libraryFiles = LibraryFilesModel(dependencies: dependencies, store: workspace.library)
        sessionFiles = SessionFilesModel(dependencies: dependencies, store: workspace.sessions)
        pluginFiles = PluginFilesModel(dependencies: dependencies, store: workspace.library, sessions: workspace.sessions)
        usageFiles = UsageFilesModel(dependencies: dependencies, store: workspace.watch)
        toolUse = ToolUseModel(dependencies: dependencies)
        safetyFiles = SafetyFilesModel(dependencies: dependencies, store: workspace.safety)
        live = LiveSessionsModel(dependencies: dependencies)
        live.accounts = { [weak self] in self?.accounts ?? [] }
        live.titles = { [weak self] in
            Dictionary(
                (self?.workspace.sessions.sessions ?? []).filter { !$0.cliId.isEmpty }.map { ($0.cliId, $0.title) },
                uniquingKeysWith: { first, _ in first }
            )
        }
        // A conversation that only just started: read the list again, at most every few seconds.
        live.heard = { [weak self] sessions in self?.noteSessions(sessions) }
        live.unknown = { [weak self] in Task { await self?.sessionFiles.reload(maxAge: 10) } }
        libraryFiles.accounts = { [weak self] in self?.accounts ?? [] }
        libraryFiles.say = { [weak self] text in self?.notify(text) }
        libraryFiles.sayWithUndo = { [weak self] text, undo in self?.notify(text, actionLabel: "Undo", run: undo) }
        sessionFiles.accounts = { [weak self] in self?.accounts ?? [] }
        sessionFiles.say = { [weak self] text in self?.notify(text) }
        sessionFiles.sayWithUndo = { [weak self] text, undo in self?.notify(text, actionLabel: "Undo", run: undo) }
        sessionFiles.refreshStatus = { [weak self] in await self?.refresh() }
        sessionFiles.connect()
        pluginFiles.accounts = { [weak self] in self?.accounts ?? [] }
        pluginFiles.say = { [weak self] text in self?.notify(text) }
        pluginFiles.sayWithUndo = { [weak self] text, undo in self?.notify(text, actionLabel: "Undo", run: undo) }
        usageFiles.accounts = { [weak self] in self?.accounts ?? [] }
        toolUse.accounts = { [weak self] in self?.accounts ?? [] }
        safetyFiles.accounts = { [weak self] in self?.accounts ?? [] }
        safetyFiles.snapshots = { [weak self] in self?.backups.snapshots ?? [] }
        safetyFiles.name = { [weak self] id in self?.accountLabel(id) ?? id }
        safetyFiles.say = { [weak self] text in self?.notify(text) }
        safetyFiles.afterChange = { [weak self] in
            guard let self else { return }
            await libraryFiles.reload()
            await sessionFiles.reload()
            await pluginFiles.reload()
            await refresh()
        }
        workspace.settings.changed = { [weak self] in self?.applySettings() }
        workspace.settings.load(from: dependencies.context.supportDir.appendingPathComponent("window-settings.json"))
        syncPanel.afterChange = { [weak self] in await self?.refreshAfterChange() }
        share.afterChange = { [weak self] in await self?.refreshAfterChange() }
        backups.afterChange = { [weak self] in await self?.refreshAfterChange() }
        backups.automaticChanged = { AutomaticBackupPreference.set($0) }
        backups.automaticFailed = { [weak self] reason in await self?.automaticBackupFailed(reason) }
    }

    /// Says an automatic backup failed: a message in the window, and a notification when notifications are allowed.
    func automaticBackupFailed(_ reason: String) async {
        notify("The automatic backup failed. \(reason)")
        await dependencies.notifier.post(LimitAlert(
            id: "backup-failed", title: "\(Brand.productName) could not back up",
            body: reason
        ))
    }

    // MARK: Importing the old setup

    /// Shows what importing the old `copies.json` would do (the `import-legacy` dry run). Writes nothing.
    public func previewLegacyImport() async {
        guard legacyImportPending, writeGate.owner == nil else { return }
        let outcome = await Self.runLegacyImport(dryRun: true, context: dependencies.context)
        legacyImportPreview = outcome.lines
        legacyImportBlocked = outcome.status != 0
        legacyImportFailed = false
        legacyImportMessage = nil
    }

    public func cancelLegacyImport() {
        legacyImportPreview = nil
        legacyImportBlocked = false
        legacyImportFailed = false
    }

    /// Why setting up from where the app is now would leave the launchers pointing at a place that can disappear, or
    /// nil. Without the command line link they call the tool inside this app, so the app has to stay where it is.
    public var setupLocationProblem: String? {
        let context = dependencies.context
        guard let bundle = context.ownExecutable.flatMap(enclosingAppBundle(of:)),
              engineReferenceURL(appBundle: nil, home: context.home) == nil else { return nil }
        let folder = bundle.deletingLastPathComponent().standardizedFileURL.path
        let applications = ["/Applications", context.home.appendingPathComponent("Applications").standardizedFileURL.path]
        if applications.contains(folder) { return nil }
        return "move \(Brand.productName) into your Applications folder, then open it from there."
    }

    /// Shows the running app in Finder, to drag it into Applications.
    public func revealApp() {
        if let bundle = dependencies.context.ownExecutable.flatMap(enclosingAppBundle(of:)) { dependencies.reveal(bundle) }
    }

    /// Runs the import shown in the preview, under the write gate (the one write allowed while read only).
    /// Does nothing without an open preview that found no problem.
    public func confirmLegacyImport() async {
        guard legacyImportPreview != nil, !legacyImportBlocked, setupLocationProblem == nil else { return }
        legacyImportPreview = nil
        let context = dependencies.context
        var ran: (status: Int32, lines: [String])?
        let refused = await writeGate.perform("Importing your existing setup", allowReadOnly: true) {
            ran = await Self.runLegacyImport(dryRun: false, context: context)
        }
        if let ran, ran.status != 0 {
            legacyImportFailed = true
            legacyImportBlocked = true
            legacyImportPreview = ran.lines
        } else {
            legacyImportMessage = refused ?? "\(Brand.productName) is set up."
        }
        await refreshAfterChange()
    }

    @concurrent
    private nonisolated static func runLegacyImport(dryRun: Bool, context: RunnerContext) async -> (status: Int32, lines: [String]) {
        let lines = LineCollector()
        let status = runImportLegacy(
            copies: nil, dryRun: dryRun, context: context,
            output: RunnerOutput(out: { lines.append($0) }, err: { lines.append($0) })
        )
        return (status, lines.all)
    }

    // MARK: Rebuilding a launcher

    /// Shows what rebuilding the account's launcher does (same rules as `claude-accounts rebuild-launcher`). Reads only.
    public func previewLauncherRebuild(accountId: String) async {
        guard let account = account(id: accountId) else { return }
        launcherRebuildMessage = nil
        launcherRebuild = await Self.planLauncherRebuild(
            account, folder: dependencies.launcherLocator.applicationsFolder, lister: dependencies.context.lister
        )
    }

    public func cancelLauncherRebuild() {
        launcherRebuild = nil
    }

    /// Rebuilds the launcher shown in the preview, under the write gate. The running state is read again first.
    public func confirmLauncherRebuild() async {
        guard let preview = launcherRebuild, preview.refusal == nil, let account = account(id: preview.accountId) else { return }
        launcherRebuild = nil
        let builder = dependencies.launcherBuilder
        let lister = dependencies.context.lister
        let folder = dependencies.launcherLocator.applicationsFolder
        var message: String?
        let refused = await writeGate.perform("Rebuilding the launcher of \(account.label)") {
            message = await Self.rebuildLauncher(account, folder: folder, builder: builder, lister: lister, existed: preview.existed)
        }
        launcherRebuildMessage = refused ?? message
        await refresh()
    }

    @concurrent
    private nonisolated static func planLauncherRebuild(_ account: AccountCopy, folder: URL, lister: any ProcessLister) async -> LauncherRebuildPreview {
        let name = (try? LauncherNaming.bundleName(label: account.label)) ?? "Claude – \(account.label).app"
        let bundle = folder.appendingPathComponent(name, isDirectory: true)
        var preview = LauncherRebuildPreview(
            accountId: account.id, label: account.label, bundlePath: bundle.path,
            existed: FileManager.default.fileExists(atPath: bundle.path), refusal: nil
        )
        if account.isDefault {
            preview.refusal = "The default copy is opened like any app and has no launcher."
        } else if (try? LauncherNaming.bundleName(label: account.label)) == nil {
            preview.refusal = "No launcher name can be made from the label \(account.label)."
        } else if RunningCopies(lister: lister).isRunning(account) {
            // Fails closed: a process list that cannot be read counts as running.
            preview.refusal = "Quit \(account.label) first: its launcher cannot be replaced while it is open (or while its state cannot be read)."
        }
        return preview
    }

    @concurrent
    private nonisolated static func rebuildLauncher(
        _ account: AccountCopy, folder: URL, builder: LauncherBuilding, lister: any ProcessLister, existed: Bool
    ) async -> String {
        if RunningCopies(lister: lister).isRunning(account) {
            return "Quit \(account.label) first: its launcher cannot be replaced while it is open. Nothing was changed."
        }
        do {
            let built = try builder.build(account, folder)
            return "Rebuilt \(built.path)." + (existed ? " The old launcher is in the Trash." : "")
        } catch {
            return "The launcher could not be rebuilt: \(error.localizedDescription) Nothing else was changed."
        }
    }

    // MARK: Sidebar sections

    /// Sets how the account gets the main account's sidebar sections (Always, Ask, Never), under the write gate.
    public func setSidebarSections(accountId: String, to mode: SidebarSectionsMode) async {
        guard let account = account(id: accountId) else { return }
        let context = dependencies.context
        var message: String?
        let refused = await writeGate.perform("Changing the sidebar sections of \(account.label)") {
            message = await Self.writeSidebarSections(id: accountId, mode: mode, context: context)
        }
        if let text = refused ?? message { notify(text) }
        await refresh()
    }

    @concurrent
    private nonisolated static func writeSidebarSections(id: String, mode: SidebarSectionsMode, context: RunnerContext) async -> String? {
        do {
            try ClaudeAccountsCore.setSidebarSections(id: id, to: mode, context: context)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// What the account lacks of the main account's sidebar, read afresh. nil for the main account.
    public func sidebarSetup(of accountId: String) async -> SidebarSetup? {
        guard let account = account(id: accountId), !account.isDefault, let main = mainAccount else { return nil }
        return await Self.readSidebarSetup(from: main, to: account)
    }

    @concurrent
    private nonisolated static func readSidebarSetup(from: AccountCopy, to: AccountCopy) async -> SidebarSetup? {
        ClaudeAccountsCore.sidebarSetup(from: from, to: to)
    }

    /// Puts the prompt that has Claude make the sections on the clipboard.
    public func copySidebarSetup(of accountId: String) async {
        guard let account = account(id: accountId), let setup = await sidebarSetup(of: accountId) else {
            notify("There is no sidebar to copy yet.")
            return
        }
        copyToPasteboard(setup.prompt, said: "Copied. Paste it into a new Claude Code session in \(account.label).")
    }

    // MARK: Name and badge

    public func presentRename(of id: String) {
        guard rename == nil, let account = account(id: id) else { return }
        let sheet = RenameAccountModel(account: account, others: accounts.filter { $0.id != id }, dependencies: dependencies)
        sheet.afterChange = { [weak self] in await self?.refreshAfterChange() }
        rename = sheet
    }

    public func dismissRename() {
        if let sheet = rename, let message = sheet.savedMessage {
            if sheet.canUndo {
                notify(message, actionLabel: "Undo") { [weak self] in
                    Task { @MainActor in
                        let text = await sheet.undoSave()
                        self?.notify(text)
                    }
                }
            } else {
                notify(message)
            }
        }
        rename = nil
    }

    // MARK: The welcome

    /// Opens the welcome (once). Not while a dialog is open or an old account list waits to be imported.
    public func startOnboarding() {
        guard onboarding == nil, activeSheet == nil, !legacyImportPending else { return }
        let flow = OnboardingModel(app: self, dependencies: dependencies)
        onboarding = flow
        Task { await flow.load() }
    }

    /// Opens the welcome when this Mac has no account yet and it was never finished or skipped.
    public func startOnboardingIfNeeded() {
        if loadState == .empty, !OnboardingPreference.isDone { startOnboarding() }
    }

    public func endOnboarding() {
        guard let flow = onboarding, !flow.isCreating, !flow.bring.isRunning else { return }
        flow.close()
        onboarding = nil
        selection = .home
    }

    // MARK: Adding and removing accounts

    /// Opens the add-account sheet (once).
    public func presentAddAccount() {
        guard addAccount == nil else { return }
        let sheet = AddAccountModel(dependencies: dependencies)
        sheet.afterChange = { [weak self] in await self?.refreshAfterChange() }
        addAccount = sheet
        Task { await sheet.load() }
    }

    /// Closes the add-account sheet and selects the account it created, if any.
    public func dismissAddAccount() {
        guard let sheet = addAccount, !sheet.isBusy else { return }
        addAccount = nil
        if let id = sheet.createdAccountId {
            selection = .account(id)
            if sheet.canUndo {
                notify("Added \(accountLabel(id)).", actionLabel: "Undo") { [weak self] in
                    Task { @MainActor in
                        let text = await sheet.undoCreate()
                        if let self {
                            if self.selection == .account(id), self.account(id: id) == nil { self.selection = .home }
                            self.notify(text)
                        }
                    }
                }
            }
        }
    }

    /// Opens the removal confirmation for one account.
    public func presentRemoval(of id: String) {
        guard removal == nil else { return }
        let sheet = RemoveAccountModel(dependencies: dependencies, accountId: id)
        sheet.afterChange = { [weak self] in await self?.refreshAfterChange() }
        removal = sheet
        Task { await sheet.load() }
    }

    public func dismissRemoval() {
        guard let sheet = removal, !sheet.isBusy else { return }
        removal = nil
        if sheet.canUndo, let label = sheet.plan?.account.label {
            notify("Removed \(label).", actionLabel: "Undo") { [weak self] in
                Task { @MainActor in
                    let text = await sheet.undoRemoval()
                    self?.notify(text)
                }
            }
        }
    }

    // MARK: Dialogs

    /// The dialog that is open, if any. Only one shows at a time, in this order.
    public enum ActiveSheet: Equatable, Sendable {
        case add, remove, importSetup, rebuild, share, bringIn, undo, backup, restore, restoreText, rename, tools, custom
    }

    public var activeSheet: ActiveSheet? {
        if addAccount != nil { return .add }
        if removal != nil { return .remove }
        if legacyImportPreview != nil { return .importSetup }
        if launcherRebuild != nil { return .rebuild }
        if share.pending != nil || share.isSwitching { return .share }
        if bringInAccountId != nil { return .bringIn }
        if syncPanel.pendingUndo != nil { return .undo }
        if backups.pendingBackup != nil { return .backup }
        if backups.restorePreview != nil { return .restore }
        if backups.textRestorePreview != nil { return .restoreText }
        if rename != nil { return .rename }
        if tools.report != nil { return .tools }
        if custom != nil { return .custom }
        return nil
    }

    /// The account the sync plan and share switches are read for: the open account page, else the account chosen on the overview.
    public var focusedAccount: AccountCopy? {
        // While the bring in dialog is open, the plan is the one for the account it names, whatever page is behind it.
        if let bringInAccountId { return account(id: bringInAccountId) }
        switch selection {
        case .account(let id): return account(id: id)
        case .overview, nil: return legacyImportPending ? nil : chosenAccount
        default: return nil
        }
    }

    /// A link waiting for its desktop app to start.
    @ObservationIgnored var desktopLinkTask: Task<Void, Never>?

    public var updates: AppUpdates { dependencies.updates }

    /// Reads what the window needs before the refresh loop has run: the backup list and settings.
    public func start() async {
        await backups.load()
    }

    // MARK: Toast

    /// Shows `text` at the top of the window for a few seconds.
    public func notify(_ text: String) {
        show(text, action: nil)
    }

    /// Shows `text` with a button, for longer. Pressing it runs `run` and closes the toast.
    func notify(_ text: String, actionLabel: String, run: @escaping @MainActor () -> Void) {
        show(text, action: ToastAction(label: actionLabel, run: run))
    }

    /// Shows `text` with an Undo button that runs `undo` and then says so.
    func notify(_ text: String, undo: @escaping @MainActor () -> Void) {
        show(text, action: ToastAction(label: "Undo") { [weak self] in
            undo()
            self?.notify("Undone")
        })
    }

    private func show(_ text: String, action: ToastAction?) {
        toast = text
        toastAction = action
        toastTask?.cancel()
        let seconds = action == nil ? 3.4 : 8.0
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.toast = nil
            self?.toastAction = nil
        }
    }

    public func dismissToast() {
        toastTask?.cancel()
        toast = nil
        toastAction = nil
    }

    func runToastAction() {
        guard let action = toastAction else { return }
        toastTask?.cancel()
        toast = nil
        toastAction = nil
        action.run()
    }

    // MARK: Opening an account

    /// What the Open key of an account does.
    public struct OpenKey: Equatable, Sendable {
        /// "Open Work" or "Show Work".
        public var title: String
        /// Why it is off; nil when it works.
        public var disabledReason: String?
        public var isEnabled: Bool { disabledReason == nil }
    }

    public func openKey(for account: AccountCopy) -> OpenKey {
        let running = status[account.id]?.desktopRunning == true && status[account.id]?.runningUnverified == false
        let title = running ? "Show \(account.label)" : "Open \(account.label)"
        if legacyImportPending {
            return OpenKey(title: title, disabledReason: "Set up the app first. Until then, open it the way you did before.")
        }
        switch dependencies.launcherLocator.status(for: account) {
        case .available:
            return OpenKey(title: title, disabledReason: nil)
        case .notApplicable:
            return OpenKey(title: title, disabledReason: mainOpenReason(account))
        case .missing:
            return OpenKey(title: title, disabledReason: "Its app is not in Applications. Rebuild it on this account's page.")
        case .needsRepair:
            return OpenKey(title: title, disabledReason: "Its app in Applications is incomplete. Rebuild it on this account's page.")
        }
    }

    /// Why the main account cannot be opened from here, or nil. The main account is the normal Claude app, which has the
    /// same identity as every other copy, so opening it while any copy is open could bring the wrong one forward.
    private func mainOpenReason(_ account: AccountCopy) -> String? {
        guard !status.isEmpty else { return "Checking what is open…" }
        if status[account.id]?.desktopRunning == true || status[account.id]?.runningUnverified == true {
            return "\(account.label) is already open. Use its window or the Dock."
        }
        if status.values.contains(where: { $0.desktopRunning || $0.runningUnverified }) {
            return "Another copy of Claude is open. Quit it first, or the wrong one could come forward."
        }
        // In read only mode it still opens: nothing is brought in first, and that is said.
        if !writeGate.pausedByUser, let busy = writeGate.busyReason { return busy }
        return nil
    }

    /// Opens (or brings forward) an account through its launcher: it syncs first when the copy is closed, then opens Claude,
    /// and brings an open copy to the front without touching it. The main account has no launcher: it is synced here and
    /// the normal Claude app is opened, but only while no copy of Claude is open.
    public func open(accountId id: String) {
        guard let account = account(id: id), openKey(for: account).isEnabled else { return }
        switch dependencies.launcherLocator.status(for: account) {
        case .available(let url): dependencies.openApplication(url)
        case .notApplicable: Task { await openMain(account) }
        case .missing, .needsRepair: break
        }
    }

    /// Brings what is waiting into the main account, then opens Claude. Opens anyway when the sync cannot run, the way a
    /// launcher does, and says so. The running check is made again first and fails closed.
    func openMain(_ account: AccountCopy) async {
        let copies = accounts
        let lister = dependencies.context.lister
        guard await !Self.anyCopyRunning(copies, lister: lister) else {
            notify("Another copy of Claude is open, or what is open could not be read. Nothing was opened.")
            await refresh()
            return
        }
        var note: String?
        if summary(for: account).waitingCount > 0, !summary(for: account).needsAttention {
            await syncPanel.show(destination: account.id, accounts: copies)
            if syncPanel.destinationId != account.id {
                note = "Not brought in: the bring in dialog is showing another account. Opening anyway."
            } else if await syncPanel.syncNow() {
                if let result = syncPanel.result, result.failed > 0 || !result.problems.isEmpty {
                    note = ([result.summary + "."] + result.problems).joined(separator: " ")
                }
            } else {
                note = "Not brought in. \(syncPanel.notice ?? "Nothing was written."). Opening anyway."
                    .replacingOccurrences(of: "..", with: ".")
            }
        }
        dependencies.openApplication(dependencies.claudeApp)
        if let note { notify(note) }
    }

    @concurrent
    private nonisolated static func anyCopyRunning(_ accounts: [AccountCopy], lister: any ProcessLister) async -> Bool {
        let running = RunningCopies(lister: lister)
        return accounts.contains { running.isRunning($0) }
    }

    /// Where the account's launcher stands.
    public func launcherStatus(for account: AccountCopy) -> LauncherStatus {
        dependencies.launcherLocator.status(for: account)
    }

    /// A stored path with `~` expanded against the window's home, for showing and revealing.
    public func resolvedPath(_ path: String) -> String {
        Paths.expandTilde(path, home: dependencies.context.home)
    }

    /// Shows a path in Finder.
    public func reveal(path: String) {
        dependencies.reveal(URL(fileURLWithPath: path))
    }

    // MARK: Navigation

    /// Shows an account's page and chooses the account.
    public func show(account id: String) {
        guard account(id: id) != nil else { return }
        chosenAccountId = id
        selection = .account(id)
    }

    /// The account the overview describes: the chosen one, else the first account that is not the main one, else the first.
    public var chosenAccount: AccountCopy? {
        if let id = chosenAccountId, let chosen = account(id: id) { return chosen }
        return accounts.first(where: { !$0.isDefault }) ?? accounts.first
    }

    /// The account whose page is open, if one is.
    public var openedAccount: AccountCopy? {
        if case .account(let id) = selection { return account(id: id) }
        return nil
    }

    /// Development aid for screenshots, from `CLAUDE_ACCOUNTS_DEBUG_OPEN` (debug builds only). It only opens views and
    /// read-only previews, never writes. Several steps can be joined with `;`. Steps: `overview`, `backups`,
    /// `settings`, `account:<id>`, `choose:<id>`,
    /// `add-account`, `add-account-preview:<Label>`, `remove:<id>`, `rebuild:<id>`, `import`.
    public func applyDebugOpen(_ value: String) async {
        for step in value.split(separator: ";").map({ String($0).trimmingCharacters(in: .whitespaces) }) where !step.isEmpty {
            await applyDebugStep(step)
        }
    }

    private func applyDebugStep(_ value: String) async {
        switch value {
        case "overview": selection = .overview
        case "backups": selection = .backups
        case "settings": selection = .settings
        case "add-account": presentAddAccount()
        case "import": await previewLegacyImport()
        default:
            if value.hasPrefix("add-account-preview:") {
                presentAddAccount()
                guard let sheet = addAccount else { return }
                await sheet.load()
                sheet.label = String(value.dropFirst("add-account-preview:".count))
                await sheet.showPreview()
            } else if value.hasPrefix("remove:") {
                let id = String(value.dropFirst("remove:".count))
                show(account: id)
                presentRemoval(of: id)
            } else if value.hasPrefix("rebuild:") {
                let id = String(value.dropFirst("rebuild:".count))
                show(account: id)
                await previewLauncherRebuild(accountId: id)
            } else if value.hasPrefix("add-account-form:") {
                presentAddAccount()
                guard let sheet = addAccount else { return }
                await sheet.load()
                sheet.label = String(value.dropFirst("add-account-form:".count))
            } else if value.hasPrefix("add-account-alias:") || value.hasPrefix("add-account-done:") {
                let alias = value.hasPrefix("add-account-alias:")
                presentAddAccount()
                guard let sheet = addAccount else { return }
                await sheet.load()
                sheet.label = String(value.dropFirst(value.firstIndex(of: ":").map { value.distance(from: value.startIndex, to: $0) + 1 } ?? 0))
                await sheet.showPreview()
                await sheet.create()
                if !alias { sheet.skipAlias() }
            } else if value.hasPrefix("share:") {
                // share:<id>:<transcripts|claudemd|agents|skill-name>:<shared|own>
                let parts = value.split(separator: ":").map(String.init)
                guard parts.count == 4 else { return }
                show(account: parts[1])
                await share.show(account: parts[1], accounts: accounts)
                let item: ShareItem
                switch parts[2] {
                case "transcripts": item = .projects
                case "claudemd": item = .claudeMD
                case "agents": item = .agents
                default: item = .skill(parts[2])
                }
                await share.requestSwitch(item, shared: parts[3] == "shared")
            } else if value.hasPrefix("bring:") {
                let id = String(value.dropFirst("bring:".count))
                show(account: id)
                await syncPanel.show(destination: id, accounts: accounts)
                bringInAccountId = id
            } else if value.hasPrefix("rename:") {
                let id = String(value.dropFirst("rename:".count))
                show(account: id)
                presentRename(of: id)
            } else if value == "backup" {
                selection = .backups
                await backups.prepareBackup()
            } else if value == "restore" {
                selection = .backups
                if let row = backups.snapshots.first { await backups.previewRestore(row) }
            } else if value == "undo" {
                if let id = focusedAccount?.id { await syncPanel.show(destination: id, accounts: accounts) }
                syncPanel.requestUndo()
            } else if value.hasPrefix("choose:") {
                chosenAccountId = String(value.dropFirst("choose:".count))
            } else if value.hasPrefix("account:") {
                let parts = value.split(separator: ":").map(String.init)
                if parts.count >= 2 {
                    show(account: parts[1])
                }
            }
        }
    }

    /// The name of the environment variable read by `applyDebugOpen`.
    public static let debugOpenKey = "CLAUDE_ACCOUNTS_DEBUG_OPEN"

    /// Where each account's launcher app is looked for.
    public var launcherLocator: LauncherLocator { dependencies.launcherLocator }
    /// The one write gate every flow in the window takes before writing.
    public var writeGate: WriteGate { dependencies.writeGate }

    /// Where the account list is read from.
    public var configPath: String { dependencies.context.configURL.path }

    public func account(id: String) -> AccountCopy? {
        accounts.first { $0.id == id }
    }

    // MARK: Refresh

    /// Re-reads the account list (importing the legacy list on a first run) and recomputes every status.
    ///
    /// Only one full pass runs at a time. A call while one is in flight queues at most one more pass (run
    /// right after, so it sees the latest data) and returns at once; the call that started the pass returns
    /// after the queued one too.
    public func refresh() async {
        if isRefreshing {
            pendingFull = true
            return
        }
        isRefreshing = true
        repeat {
            pendingFull = false
            generation += 1
            let current = generation
            fullPassCount += 1
            let result = await Self.computeFull(dependencies.context)
            // A pass asked for while this one ran may be about a change this one did not see.
            if current == generation, !pendingFull { apply(result) }
        } while pendingFull
        isRefreshing = false
        let waiting = refreshWaiters
        refreshWaiters = []
        waiting.forEach { $0.resume() }
    }

    /// After a write: every status and every list is read again, and this returns once that is on screen.
    func refreshAfterChange() async {
        await refresh()
        if isRefreshing { await withCheckedContinuation { refreshWaiters.append($0) } }
        await libraryFiles.reload()
        await sessionFiles.reload()
        await pluginFiles.reload()
        await usageFiles.reload()
        await safetyFiles.reload()
        await loadAccountFacts()
    }

    /// Updates only which copies are running. When that changed, runs a full refresh, because a copy that
    /// just closed may have new conversations for the others. Skipped while a full pass is in flight; a
    /// result is dropped when a full pass started after it.
    func refreshRunning() async {
        guard !isRefreshing else { return }
        let current = generation
        let snapshot = accounts
        let running = await Self.computeRunning(snapshot, lister: dependencies.context.lister)
        guard current == generation, snapshot == accounts else { return }
        let changed = snapshot.contains { copy in
            status[copy.id]?.desktopRunning != running.running[copy.id]
                || status[copy.id]?.runningUnverified != !running.verified
        }
        if changed {
            await refresh()
        } else {
            lastRefreshed = dependencies.now()
            refreshCount += 1
        }
    }

    @concurrent
    private nonisolated static func computeFull(_ context: RunnerContext) async -> StatusProbe.FullResult {
        StatusProbe.full(context)
    }

    @concurrent
    private nonisolated static func computeRunning(_ accounts: [AccountCopy], lister: any ProcessLister) async -> StatusProbe.RunningResult {
        StatusProbe.runningState(of: accounts, lister: lister)
    }

    private func apply(_ result: StatusProbe.FullResult) {
        let accountsChanged = accounts != result.load.accounts
        if accountsChanged { accounts = result.load.accounts }
        if status != result.status { status = result.status }
        if reports != result.reports { reports = result.reports }
        if sharing != result.sharing { sharing = result.sharing }
        if loadState != result.load.state { loadState = result.load.state }
        if legacyImportPending != result.load.legacyOnly { legacyImportPending = result.load.legacyOnly }
        let reason = result.load.legacyOnly
            ? "Set up the app first, on All accounts. Until then you can look, and nothing is changed."
            : nil
        if writeGate.readOnlyReason != reason { writeGate.readOnlyReason = reason }
        lastRefreshed = dependencies.now()
        refreshCount += 1
        fixSelection()
        applySettings()
        Task { await libraryFiles.reload() }
        Task { await sessionFiles.reload(maxAge: 20) }
        Task { await pluginFiles.reload() }
        // One after the other: a first read of a long history should not slow the numbers on screen.
        Task {
            await usageFiles.reload(maxAge: 120)
            await toolUse.reload(maxAge: 600)
        }
        Task { await loadAccountFacts() }
        // The checks and the activity list name accounts, so they are worked out again once these are known.
        if accountsChanged {
            Task {
                await safetyFiles.reload()
                await runHealthChecks(refreshFirst: false)
            }
        }
    }

    // MARK: Health

    /// Runs the checks against this Mac: the folders of each account, the apps in Applications, the Terminal commands,
    /// the command line tool and the backups. Reads only; nothing here changes a file.
    func runHealthChecks(refreshFirst: Bool) async {
        let safety = workspace.safety
        guard !safety.isChecking else {
            healthAgain = true
            return
        }
        safety.isChecking = true
        if refreshFirst { await refresh() }
        repeat {
            healthAgain = false
            await backups.load()
            let result = HealthReal.build(healthInput())
            let size = ByteCountFormatter.string(fromByteCount: backups.snapshots.reduce(0) { $0 + $1.totalBytes }, countStyle: .file)
            let line = "Backups: \(backups.snapshots.count) kept, \(size), last \(backups.lastBackedUpText.lowercased())"
            safety.load(checks: result.checks, versions: result.versions, backupLine: line, at: dependencies.now())
        } while healthAgain
        safety.isChecking = false
    }

    private func healthInput() -> HealthInput {
        let launchers = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, dependencies.launcherLocator.status(for: $0)) })
        let engine = Paths.expandTilde(dependencies.enginePath, home: dependencies.context.home)
        let version = reports.values.compactMap(\.claudeVersion).first ?? Self.plistVersion(dependencies.context.claudeAppPlist)
        return HealthInput(
            accounts: accounts, reports: reports, launchers: launchers, claudeAppPath: dependencies.claudeApp.path, claudeVersion: version,
            zshrc: FileManager.default.fileExists(atPath: dependencies.zshrc.path) ? try? String(contentsOf: dependencies.zshrc, encoding: .utf8) : "", zshrcPath: dependencies.zshrc.path,
            enginePath: engine, engineFound: FileManager.default.isExecutableFile(atPath: engine),
            lastBackup: backups.lastBackup, backupFolderChosen: backups.destination != nil, backupCount: backups.snapshots.count,
            setupPending: legacyImportPending,
            unreadable: accounts.filter { status[$0.id]?.runningUnverified == true }.map(\.label),
            appVersion: Brand.version, appPath: Bundle.main.bundlePath, now: dependencies.now()
        )
    }

    nonisolated static func plistVersion(_ url: URL) -> String? {
        guard
            let data = try? Data(contentsOf: url),
            let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
            let dict = object as? [String: Any], let version = dict["CFBundleShortVersionString"] as? String, !version.isEmpty
        else { return nil }
        return version
    }

    private func isProjectPage(_ value: Selection?) -> Bool {
        if case .project = value { return true }
        return false
    }

    /// Keeps the selection pointing at something that exists: an account that is gone gives way to the overview.
    private func fixSelection() {
        switch selection {
        case .account(let id) where !accounts.contains(where: { $0.id == id }):
            selection = .overview
        case nil:
            selection = .home
        default:
            break
        }
        if let id = chosenAccountId, !accounts.contains(where: { $0.id == id }) { chosenAccountId = nil }
    }

    // MARK: Refresh loop

    /// Starts the refresh loop while the window is active and stops it otherwise.
    public func setActive(_ active: Bool) {
        if active {
            guard loopTask == nil else { return }
            let sleep = dependencies.sleep
            let interval = dependencies.refreshInterval
            let fullEvery = dependencies.fullRefreshEvery
            loopTask = Task { [weak self] in
                var pass = 0
                while !Task.isCancelled {
                    guard let self else { return }
                    if pass % fullEvery == 0 {
                        await self.refresh()
                    } else {
                        await self.refreshRunning()
                    }
                    pass += 1
                    // Cancelled during the pass: start nothing new.
                    if Task.isCancelled { return }
                    do {
                        try await sleep(interval)
                    } catch {
                        return
                    }
                }
            }
        } else {
            loopTask?.cancel()
            loopTask = nil
        }
    }

    /// The loop is running (the window is active).
    public var isRefreshLoopRunning: Bool { loopTask != nil }
}

/// Collects printed lines from an engine command that runs off the main actor.
final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

/// What rebuilding one account's launcher would do.
public struct LauncherRebuildPreview: Equatable, Sendable {
    public var accountId: String
    public var label: String
    /// `~/Applications/Claude – <Label>.app`.
    public var bundlePath: String
    /// A bundle is there now; it goes to the Trash when the new one is in place.
    public var existed: Bool
    /// Why it cannot run now; nil when it can.
    public var refusal: String?
}

/// A dialog built by a page: any view, shown over the veil like the engine's dialogs.
struct CustomSheet: Identifiable {
    let id = UUID()
    let view: AnyView
}

extension AppModel {
    /// Shows a dialog over the window. Build it with `SheetFrame` and close it with `dismissCustom()`.
    func present<Content: View>(@ViewBuilder _ content: () -> Content) {
        custom = CustomSheet(view: AnyView(content()))
    }

    func dismissCustom() { custom = nil }
}

/// A button on a toast.
struct ToastAction {
    var label: String
    var run: @MainActor () -> Void
}
