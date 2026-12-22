import Foundation
import Observation
import ClaudeAccountsCore

/// Everything removing an account would do, worked out without writing anything.
public struct RemovalPlan: Equatable, Sendable {
    public var account: AccountCopy
    /// Why the account cannot be removed now (the default copy, a running copy). Nothing is offered then.
    public var refusal: String?
    /// This account's launcher, which moves to the Trash.
    public var launcher: String?
    /// Why no launcher moves (none found, or the app there belongs to another account).
    public var launcherNote: String?
    /// The change to the managed alias block.
    public var aliasDiff: [DiffLine]
    public var aliasProblem: String?
    public var zshrcPath: String
    public var configPath: String
    /// Where `config.json` is copied before it is rewritten.
    public var configBackupDir: String
    /// The account's own CLI folder, cleared only with the data checkbox. Nil when it is left alone.
    public var cliFolder: String?
    /// Links in the CLI folder, relative to it; they are removed (never followed) before the folder moves.
    public var cliLinks: [String]
    /// The folder's own top-level items, which move to the Trash with it.
    public var cliOwnItems: [String]
    /// Why the CLI folder is left alone, if it is.
    public var cliNote: String?
    /// The desktop data folder, which moves to the Trash only with the checkbox.
    public var dataFolder: String?
    public var dataNote: String?
    var aliasChange: AliasChange
    var baseConfig: Data?
    var remaining: AppConfig
    var enginePath: String

    public var aliasChanges: Bool { aliasChange.changes }
}

/// Removing one account: a confirmation that lists exactly what moves to the Trash, then the removal.
///
/// The launcher, the alias line (after the diff is shown) and the config entry always go. The account's own CLI
/// folder items and its data folder go only when `alsoTrashData` is ticked; links inside the CLI folder are
/// removed as links first and never followed, so shared data is never touched. The default copy and a running
/// copy are refused; the running state is read again right before anything is written (fails closed).
@MainActor
@Observable
public final class RemoveAccountModel {
    public let accountId: String
    public private(set) var plan: RemovalPlan?
    /// "Also move this account's Claude data folder to the Trash". Off by default.
    public var alsoTrashData = false
    /// Rewrite the managed alias block without this account (the diff is shown above the switch).
    public var updateShellFile = true
    public private(set) var isBusy = false
    public private(set) var isFinished = false
    /// What the removal did, in order.
    public private(set) var log: [String] = []
    public private(set) var error: String?

    @ObservationIgnored public var afterChange: (@MainActor () async -> Void)?
    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var restore: Restore?

    /// What it takes to put the account back. Only kept when no folder went to the Trash: the entry in the list, the
    /// line in the shell file and the launcher are all that are rebuilt.
    struct Restore: Sendable {
        var original: AppConfig
        var account: AccountCopy
        var remaining: [AccountCopy]
        var aliasChanged: Bool
        var launcherTrashed: Bool
        var enginePath: String
    }

    /// The removal can be taken back.
    public var canUndo: Bool { isFinished && restore != nil }

    public init(dependencies: AppDependencies, accountId: String) {
        self.dependencies = dependencies
        self.accountId = accountId
    }

    /// True while any write (this one or another flow's) holds the app's write gate.
    public var isWriteGateHeld: Bool { dependencies.writeGate.isHeld }

    public var canRemove: Bool {
        guard let plan, plan.refusal == nil, !isBusy, !isFinished else { return false }
        return true
    }

    public func load() async {
        generation += 1
        let current = generation
        let plan = await Self.makePlan(
            accountId: accountId, context: dependencies.context,
            applications: dependencies.launcherLocator.applicationsFolder,
            zshrc: dependencies.zshrc, enginePath: dependencies.enginePath, configBackupDir: dependencies.configBackupDir
        )
        guard current == generation else { return }
        // A shell file without this app's lines is not given any by removing an account, and lines of your own are
        // never overridden without being asked for.
        updateShellFile = !plan.aliasChange.current.isEmpty && plan.aliasChange.conflicts.isEmpty
        self.plan = plan
    }

    @concurrent
    nonisolated static func makePlan(
        accountId: String, context: RunnerContext, applications: URL, zshrc: URL, enginePath: String, configBackupDir: URL
    ) async -> RemovalPlan {
        let home = context.home
        let read: (data: Data?, config: AppConfig?)
        do {
            read = try readConfig(context.configURL)
        } catch {
            return refused(accountId, "The account list cannot be read: \(error.localizedDescription)", context, zshrc, configBackupDir)
        }
        let accounts = read.config?.accounts ?? []
        guard let account = accounts.first(where: { $0.id == accountId }) else {
            return refused(accountId, "This account is no longer in the account list.", context, zshrc, configBackupDir)
        }
        let remaining = AppConfig(accounts: accounts.filter { $0.id != accountId }, enginePath: read.config?.enginePath)
        // A recorded engine that is gone (the app moved) is not written into the aliases that remain.
        let engine = usableEnginePath(configured: read.config?.enginePath, home: home) ?? enginePath
        let alias = AliasChange.compute(accounts: remaining.accounts, enginePath: engine, zshrc: zshrc, home: home)
        var plan = RemovalPlan(
            account: account, refusal: nil, launcher: nil, launcherNote: nil, aliasDiff: alias.diff,
            aliasProblem: alias.problem, zshrcPath: zshrc.path, configPath: context.configURL.path,
            configBackupDir: configBackupDir.path, cliFolder: nil,
            cliLinks: [], cliOwnItems: [], cliNote: nil, dataFolder: nil, dataNote: nil, aliasChange: alias,
            baseConfig: read.data, remaining: remaining, enginePath: engine
        )
        if account.isDefault {
            plan.refusal = "The default copy cannot be removed: it is the normal Claude app that every other account shares with."
            return plan
        }
        // Fails closed: a process list that cannot be read counts as running.
        if RunningCopies(lister: context.lister).isRunning(account) {
            plan.refusal = "Quit \(account.label) first: Claude cannot be changed while it is open (or while its state cannot be read)."
            return plan
        }
        if let busy = busyCLIFolder(of: account, context: context) {
            plan.refusal = Self.cliRunningText(busy)
            return plan
        }

        switch ownLauncher(of: account, in: applications) {
        case .ours(let url): plan.launcher = url.path
        case .note(let note): plan.launcherNote = note
        }

        let others = accounts.filter { $0.id != accountId }
        switch cliFolderCheck(account, others: others, home: home) {
        case .clear(let folder):
            plan.cliFolder = folder.path
            let contents = folderContents(folder)
            plan.cliLinks = contents.links
            plan.cliOwnItems = contents.own
        case .leave(let note):
            plan.cliNote = note
        }
        switch dataFolderCheck(account, others: others, home: home, supportDir: context.supportDir) {
        case .clear(let folder): plan.dataFolder = folder.path
        case .leave(let note): plan.dataNote = note
        }
        return plan
    }

    private nonisolated static func refused(
        _ id: String, _ reason: String, _ context: RunnerContext, _ zshrc: URL, _ configBackupDir: URL
    ) -> RemovalPlan {
        RemovalPlan(
            account: AccountCopy(id: id, label: id, badge: "", isDefault: false, dataDir: ""), refusal: reason,
            launcher: nil, launcherNote: nil, aliasDiff: [], aliasProblem: nil, zshrcPath: zshrc.path,
            configPath: context.configURL.path, configBackupDir: configBackupDir.path, cliFolder: nil, cliLinks: [],
            cliOwnItems: [], cliNote: nil, dataFolder: nil, dataNote: nil, aliasChange: AliasChange(current: [], proposed: []), baseConfig: nil,
            remaining: AppConfig(accounts: []), enginePath: ""
        )
    }

    /// The account's CLI folder when a Claude Code session uses it (or that cannot be ruled out). Fails closed.
    nonisolated static func busyCLIFolder(of account: AccountCopy, context: RunnerContext) -> String? {
        guard let dir = account.cliConfigDir, !dir.isEmpty else { return nil }
        return RunningCLIs(lister: context.cliLister, home: context.home).isRunning(configDir: dir) ? dir : nil
    }

    nonisolated static func cliRunningText(_ folder: String) -> String {
        "Quit the Claude Code sessions using \(folder) first (its shell command, or their state cannot be read)."
    }

    enum LauncherCheck { case ours(URL), note(String) }

    /// The launcher at the account's bundle name, only when its Info.plist names this account.
    nonisolated static func ownLauncher(of account: AccountCopy, in applications: URL) -> LauncherCheck {
        guard let name = try? LauncherNaming.bundleName(label: account.label) else {
            return .note("No launcher name can be made from the label.")
        }
        let url = applications.appendingPathComponent(name, isDirectory: true)
        guard exists(url) else { return .note("No launcher at \(url.path).") }
        let plist = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let values = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              values["ClaudeAccountId"] as? String == account.id
        else {
            return .note("\(url.path) is not this account's launcher, so it is left alone.")
        }
        return .ours(url)
    }

    enum FolderCheck { case clear(URL), leave(String) }

    /// The CLI folder may be cleared only when it is this account's alone: not the main folder, not the home
    /// folder, not inside or around the main folder, not used by another account.
    nonisolated static func cliFolderCheck(_ account: AccountCopy, others: [AccountCopy], home: URL) -> FolderCheck {
        guard let dir = account.cliConfigDir, !dir.isEmpty else { return .leave("This account has no CLI folder.") }
        let folder = URL(fileURLWithPath: Paths.expandTilde(dir, home: home), isDirectory: true)
        guard exists(folder) else { return .leave("\(folder.path) does not exist.") }
        let path = canonical(folder.path)
        let main = canonical(mainAccount(in: others, home: home)?.cliConfigDir ?? home.appendingPathComponent(".claude").path)
        if contains(path, canonical(home.path)) {
            return .leave("\(folder.path) holds the home folder, so it is left alone.")
        }
        var protected = [main]
        protected += others.compactMap { $0.cliConfigDir }.map { canonical(Paths.expandTilde($0, home: home)) }
        if protected.contains(where: { overlaps(path, $0) }) {
            return .leave("\(folder.path) is shared with another account or the main folder, so it is left alone.")
        }
        return .clear(folder)
    }

    /// The data folder may go only when no other account, the app's own folder or the home folder is in or
    /// around it, and it is not the default Claude folder.
    nonisolated static func dataFolderCheck(_ account: AccountCopy, others: [AccountCopy], home: URL, supportDir: URL) -> FolderCheck {
        let folder = URL(fileURLWithPath: Paths.expandTilde(account.dataDir, home: home), isDirectory: true)
        guard !account.dataDir.isEmpty, exists(folder) else {
            return .leave("\(folder.path) does not exist yet (Claude creates it the first time the copy opens).")
        }
        let path = canonical(folder.path)
        if contains(path, canonical(home.path)) {
            return .leave("\(folder.path) holds the home folder, so it is left alone.")
        }
        var protected = [
            canonical(supportDir.path),
            canonical(home.appendingPathComponent("Library/Application Support/Claude").path),
        ]
        protected += others.map { canonical(Paths.expandTilde($0.dataDir, home: home)) }
        if protected.contains(where: { overlaps(path, $0) }) {
            return .leave("\(folder.path) is used by another account or holds other data, so it is left alone.")
        }
        return .clear(folder)
    }

    /// One path is the other or inside it.
    private nonisolated static func overlaps(_ a: String, _ b: String) -> Bool {
        contains(a, b) || contains(b, a)
    }

    /// `inner` is `outer` or inside it.
    private nonisolated static func contains(_ outer: String, _ inner: String) -> Bool {
        inner == outer || inner.hasPrefix(outer == "/" ? "/" : outer + "/")
    }

    /// Links (relative paths, at any depth, never followed) and the own top-level items of `folder`.
    nonisolated static func folderContents(_ folder: URL) -> (links: [String], own: [String]) {
        let fm = FileManager.default
        if isLink(folder) { return ([""], []) }
        var links: [String] = []
        func walk(_ url: URL, _ relative: String) {
            for name in ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted() {
                let child = url.appendingPathComponent(name)
                let path = relative.isEmpty ? name : relative + "/" + name
                if isLink(child) {
                    links.append(path)
                } else if isDirectory(child) {
                    walk(child, path)
                }
            }
        }
        walk(folder, "")
        let own = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { !isLink(folder.appendingPathComponent($0)) }
            .sorted()
        return (links, own)
    }

    // MARK: Removing

    /// Removes the account as planned. The running state and the account list are read again first.
    public func removeAccount() async {
        guard canRemove, let plan else { return }
        let refused = await dependencies.writeGate.perform("Removing \(plan.account.label)") {
            await runRemoval(plan)
        }
        if let refused { error = refused }
    }

    private func runRemoval(_ plan: RemovalPlan) async {
        isBusy = true
        error = nil
        log = []
        let outcome = await Self.apply(
            plan, alsoTrashData: alsoTrashData, updateShellFile: updateShellFile, context: dependencies.context,
            applications: dependencies.launcherLocator.applicationsFolder, zshrc: dependencies.zshrc,
            backupDir: dependencies.zshrcBackupDir, now: dependencies.now()
        )
        isBusy = false
        log = outcome.log
        error = outcome.error
        isFinished = outcome.removed
        if outcome.removed, !alsoTrashData, let base = plan.baseConfig, let original = try? JSONDecoder().decode(AppConfig.self, from: base) {
            restore = Restore(
                original: original, account: plan.account, remaining: plan.remaining.accounts, aliasChanged: outcome.aliasUpdated,
                launcherTrashed: outcome.launcherTrashed, enginePath: plan.enginePath
            )
        }
        if outcome.wroteSomething { await afterChange?() }
        if !outcome.removed, outcome.replan { await load() }
    }

    /// Puts the removed account back: its launcher is built again, its entry returns to the list in its old place and
    /// its line to the shell file. The list is first checked to be as the removal left it. Returns what to tell the user.
    public func undoRemoval() async -> String {
        guard let restore else { return "Nothing to undo." }
        let context = dependencies.context
        let builder = dependencies.launcherBuilder
        let applications = dependencies.launcherLocator.applicationsFolder
        let (zshrc, shellBackups, configBackups, now) = (dependencies.zshrc, dependencies.zshrcBackupDir, dependencies.configBackupDir, dependencies.now())
        var result = (message: "", done: false)
        let refused = await dependencies.writeGate.perform("Putting \(restore.account.label) back") {
            result = await Self.putBack(
                restore, context: context, builder: builder, applications: applications, zshrc: zshrc,
                shellBackups: shellBackups, configBackups: configBackups, now: now
            )
        }
        if let refused { return refused }
        if result.done {
            self.restore = nil
            await afterChange?()
        }
        return result.message
    }

    @concurrent
    nonisolated static func putBack(
        _ restore: Restore, context: RunnerContext, builder: LauncherBuilding, applications: URL, zshrc: URL,
        shellBackups: URL, configBackups: URL, now: Date
    ) async -> (message: String, done: Bool) {
        let label = restore.account.label
        guard let current = try? loadConfig(at: context.configURL), current.accounts == restore.remaining else {
            return ("The account list changed since \(label) was removed, so it was not put back. Add it again from the account list.", false)
        }
        if current.accounts.contains(where: { $0.id == restore.account.id || $0.label.lowercased() == label.lowercased() }) {
            return ("An account called \(label) exists again, so it was not put back.", false)
        }
        // The launcher first: a failed build changes nothing.
        var built: URL?
        if restore.launcherTrashed {
            do {
                built = try builder.build(restore.account, applications)
            } catch {
                return ("The launcher could not be rebuilt: \(error.localizedDescription) Nothing was changed.", false)
            }
        }
        do {
            _ = try backUpConfig(context.configURL, into: configBackups, now: now)
            try saveConfig(restore.original, to: context.configURL)
        } catch {
            if let built { try? context.remover(built) }
            return ("The account list could not be saved, so \(label) was not put back: \(error.localizedDescription)", false)
        }
        var message = "Put \(label) back."
        if restore.aliasChanged {
            do {
                _ = try applyAliasBlock(
                    accounts: restore.original.accounts, enginePath: restore.enginePath, zshrc: zshrc, backupDir: shellBackups, home: context.home
                )
            } catch {
                message += " Its command could not be added to the shell file: \(error.localizedDescription)"
            }
        }
        if built != nil { message += " The launcher was rebuilt." }
        return (message, true)
    }

    struct ApplyOutcome: Sendable {
        var removed = false
        var wroteSomething = false
        var replan = false
        var aliasUpdated = false
        var launcherTrashed = false
        var log: [String] = []
        var error: String?
    }

    @concurrent
    nonisolated static func apply(
        _ plan: RemovalPlan, alsoTrashData: Bool, updateShellFile: Bool, context: RunnerContext,
        applications: URL, zshrc: URL, backupDir: URL, now: Date
    ) async -> ApplyOutcome {
        var outcome = ApplyOutcome()
        let account = plan.account
        let home = context.home
        // Checked again right before writing; fails closed.
        if RunningCopies(lister: context.lister).isRunning(account) {
            outcome.error = "Quit \(account.label) first: Claude cannot be changed while it is open. Nothing was changed."
            outcome.replan = true
            return outcome
        }
        if let busy = busyCLIFolder(of: account, context: context) {
            outcome.error = cliRunningText(busy) + " Nothing was changed."
            outcome.replan = true
            return outcome
        }
        do {
            guard try readConfig(context.configURL).data == plan.baseConfig else {
                outcome.error = "The account list changed since this was shown. Nothing was changed; review it again."
                outcome.replan = true
                return outcome
            }
        } catch {
            outcome.error = error.localizedDescription
            return outcome
        }

        // 0. The account list is copied aside before anything changes; without that copy nothing is written.
        do {
            if let copy = try backUpConfig(context.configURL, into: URL(fileURLWithPath: plan.configBackupDir), now: now) {
                outcome.log.append("Backed up \(context.configURL.lastPathComponent) to \(copy.path)")
            }
        } catch {
            outcome.error = error.localizedDescription
            return outcome
        }

        // 1. The shell file, first: a damaged block stops everything before anything changed.
        if updateShellFile, plan.aliasChange.changes {
            let fresh = AliasChange.compute(accounts: plan.remaining.accounts, enginePath: plan.enginePath, zshrc: zshrc, home: home)
            guard fresh == plan.aliasChange, fresh.problem == nil else {
                outcome.error = fresh.problem ?? "The shell file changed since this was shown. Nothing was changed; review it again."
                outcome.replan = true
                return outcome
            }
            do {
                try applyAliasBlock(
                    accounts: plan.remaining.accounts, enginePath: plan.enginePath, zshrc: zshrc, backupDir: backupDir, home: home
                )
                outcome.wroteSomething = true
                outcome.aliasUpdated = true
                outcome.log.append("Removed the alias from \(zshrc.path) (backed up first)")
            } catch {
                outcome.error = "The shell file could not be changed, so nothing was removed: \(error.localizedDescription)"
                return outcome
            }
        }

        // 2. The config entry.
        do {
            try saveConfig(plan.remaining, to: context.configURL)
            outcome.wroteSomething = true
            outcome.removed = true
            outcome.log.append("Removed \(account.label) from \(context.configURL.path)")
        } catch {
            outcome.error = "The account list could not be saved: \(error.localizedDescription)"
            return outcome
        }

        // From here on a failure is reported and the rest still runs: the account is already gone from the list.
        var problems: [String] = []
        if let path = plan.launcher {
            if case .ours(let url) = ownLauncher(of: account, in: applications), url.path == path {
                do {
                    try context.remover(url)
                    outcome.launcherTrashed = true
                    outcome.log.append("Moved \(url.lastPathComponent) to the Trash")
                } catch {
                    problems.append("Could not move \(path) to the Trash: \(error.localizedDescription)")
                }
            } else {
                problems.append("\(path) changed since it was shown, so it was left alone.")
            }
        }

        if alsoTrashData {
            let others = plan.remaining.accounts
            if let path = plan.cliFolder {
                if case .clear(let folder) = cliFolderCheck(account, others: others, home: home), folder.path == path {
                    do {
                        let unlinked = try removeLinks(in: folder)
                        outcome.log.append("Removed \(counted(unlinked, "link")) in \(folder.lastPathComponent) (the shared items they pointed to are untouched)")
                        if exists(folder) {
                            try context.remover(folder)
                            outcome.log.append("Moved \(folder.path) to the Trash")
                        }
                    } catch {
                        problems.append("Could not clear \(path): \(error.localizedDescription)")
                    }
                } else {
                    problems.append("\(path) changed since it was shown, so it was left alone.")
                }
            }
            if let path = plan.dataFolder {
                if case .clear(let folder) = dataFolderCheck(account, others: others, home: home, supportDir: context.supportDir),
                   folder.path == path {
                    do {
                        try context.remover(folder)
                        outcome.log.append("Moved \(folder.path) to the Trash")
                    } catch {
                        problems.append("Could not move \(path) to the Trash: \(error.localizedDescription)")
                    }
                } else {
                    problems.append("\(path) changed since it was shown, so it was left alone.")
                }
            }
        }
        if !problems.isEmpty { outcome.error = problems.joined(separator: "\n") }
        return outcome
    }

    /// Removes every symbolic link inside `folder` (the folder itself when it is one), deepest first, without
    /// following any of them. Only the links go; what they point to is never read or changed.
    nonisolated static func removeLinks(in folder: URL) throws -> Int {
        let fm = FileManager.default
        if isLink(folder) {
            try unlinkOnly(folder)
            return 1
        }
        var count = 0
        func walk(_ url: URL) throws {
            for name in try fm.contentsOfDirectory(atPath: url.path) {
                let child = url.appendingPathComponent(name)
                if isLink(child) {
                    try unlinkOnly(child)
                    count += 1
                } else if isDirectory(child) {
                    try walk(child)
                }
            }
        }
        try walk(folder)
        return count
    }
}

/// Removes the link at `url` itself with `unlink(2)`, which never follows it and can never remove a folder, even
/// if the link was swapped for one since it was checked.
func unlinkOnly(_ url: URL) throws {
    guard unlink(url.path) == 0 else {
        throw CocoaError(.fileWriteUnknown, userInfo: [
            NSFilePathErrorKey: url.path,
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(errno)),
        ])
    }
}

/// A symbolic link (dangling or not). Never follows it.
func isLink(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeSymbolicLink
}

/// A real folder, not a link to one.
func isDirectory(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeDirectory
}
