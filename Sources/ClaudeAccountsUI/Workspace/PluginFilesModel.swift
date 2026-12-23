import Foundation
import Observation
import ClaudeAccountsCore

/// Reads plugins, marketplaces and MCP servers from the accounts' real Claude Code folders into the library store, and
/// switches a plugin or a skill on or off for an account. It also sets how long Claude Code keeps conversations, which
/// is written in the same file.
///
/// Reading changes nothing and runs off the main actor; secrets are never loaded (only the names of a server's
/// environment variables). The changes made here are to those three things in an account's `settings.json`: each goes
/// through the app's write gate, is refused while a Claude Code session is using that folder (or it cannot be told), is
/// backed up so the toast can offer Undo, and is read back afterwards. Installing, updating, removing and everything
/// about servers and marketplaces runs the account's own `claude` command in Terminal, where the owner sees it.
@MainActor
@Observable
final class PluginFilesModel {
    private(set) var loaded = false
    /// The skills each account has switched off, by folder name.
    private(set) var skillsOff: [String: Set<String>] = [:]
    /// How long each account's Claude Code keeps conversations. Accounts without a Claude Code folder are not listed.
    private(set) var retention: [String: Retention] = [:]

    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private let store: LibraryStore
    @ObservationIgnored private let sessions: SessionStore
    @ObservationIgnored var accounts: @MainActor () -> [AccountCopy] = { [] }
    @ObservationIgnored var say: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored var sayWithUndo: @MainActor (String, @escaping @MainActor () -> Void) -> Void = { text, _ in _ = text }
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadAgain = false

    init(dependencies: AppDependencies, store: LibraryStore, sessions: SessionStore) {
        self.dependencies = dependencies
        self.store = store
        self.sessions = sessions
    }

    // MARK: Reading

    /// Reads the folders again. Calls that arrive during a read wait for it and ask for one more pass.
    func reload() async {
        if let running = reloadTask {
            reloadAgain = true
            await running.value
            return
        }
        let task = Task { [weak self] in
            repeat {
                guard let self else { return }
                self.reloadAgain = false
                await self.readOnce()
            } while self?.reloadAgain == true
            // Cleared here, with no pause after the last look at the flag: a call made in between would be dropped.
            self?.reloadTask = nil
        }
        reloadTask = task
        await task.value
    }

    private func readOnce() async {
        let accounts = accounts()
        guard !accounts.isEmpty else { return }
        let home = dependencies.context.home
        let projects = sessions.projects.compactMap { project in project.full.map { (project.id, $0) } }
        let input = await Self.scan(accounts: accounts, home: home, projects: projects)
        let off = await Self.readOff(accounts: accounts, home: home)
        if skillsOff != off { skillsOff = off }
        let kept = await Self.readKept(accounts: accounts, home: home)
        if retention != kept { retention = kept }
        let built = RealPlugins.build(input, now: dependencies.now())
        if store.plugins != built.plugins { store.plugins = built.plugins }
        if store.markets != built.markets { store.markets = built.markets }
        if store.servers != built.servers { store.servers = built.servers }
        if let id = store.selectedServer, !built.servers.contains(where: { $0.id == id }) { store.selectedServer = nil }
        loaded = true
    }

    @concurrent
    private nonisolated static func scan(accounts: [AccountCopy], home: URL, projects: [(String, String)]) async -> RealPlugins.Input {
        var plugins: [String: AccountPlugins] = [:]
        var contents: [String: PluginContents] = [:]
        var listings: [String: [ListedPluginInfo]] = [:]
        for account in accounts {
            let read = readAccountPlugins(for: account, home: home)
            plugins[account.id] = read
            for plugin in read.installed where !plugin.installPath.isEmpty && contents[plugin.installPath] == nil {
                contents[plugin.installPath] = readPluginContents(at: plugin.installPath)
            }
            for market in read.marketplaces where listings[market.name] == nil {
                let list = readMarketplaceListing(market)
                listings[market.name] = list
                for item in list.prefix(300) {
                    if let folder = item.folder, contents[folder] == nil { contents[folder] = readPluginContents(at: folder) }
                }
            }
        }
        var servers: [(project: String, server: McpServerInfo)] = []
        for (name, path) in projects { for server in readProjectMcpServers(at: path) { servers.append((name, server)) } }
        return RealPlugins.Input(accounts: accounts, plugins: plugins, contents: contents, listings: listings, projectServers: servers)
    }

    @concurrent
    private nonisolated static func readOff(accounts: [AccountCopy], home: URL) async -> [String: Set<String>] {
        Dictionary(accounts.map { ($0.id, readSkillsOff(for: $0, home: home)) }, uniquingKeysWith: { first, _ in first })
    }

    @concurrent
    private nonisolated static func readKept(accounts: [AccountCopy], home: URL) async -> [String: Retention] {
        Dictionary(accounts.compactMap { account in readRetention(for: account, home: home).map { (account.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: The switches

    private struct Outcome: Sendable {
        var message: String
        var stamp: String?
        var changed: Bool
    }

    private enum Target: Sendable {
        case plugin(id: String, on: Bool)
        case skill(on: Bool)
        case retention(days: Int)
    }

    /// How a set of changes is described while it runs, once it is done, and in the list of backups.
    private struct Wording: Sendable {
        var doing: String
        var done: String
        var label = "plugins"
    }

    /// Switches an installed plugin on or off for one account.
    func setEnabled(_ plugin: LibraryPlugin, account accountId: String, on: Bool) async {
        await switching([Change(target: .plugin(id: plugin.id, on: on), name: plugin.name, account: accountId)], on: on)
    }

    /// Switches one of an account's own skills off, or back on.
    func setSkill(_ name: String, account accountId: String, on: Bool) async {
        await switching([Change(target: .skill(on: on), name: name, account: accountId)], on: on)
    }

    /// Switches the plugins and skills among `items` off in every account that runs them, as one change with one Undo.
    /// MCP servers have no switch and are left alone.
    func turnOff(_ items: [UnusedItem]) async {
        let changes = items.flatMap { item -> [Change] in
            guard item.kind != .server else { return [] }
            let target: Target = item.kind == .plugin ? .plugin(id: item.ref, on: false) : .skill(on: false)
            return item.on.sorted().map { Change(target: target, name: item.name, account: $0) }
        }
        await switching(changes, on: false)
    }

    /// Sets how long every account's Claude Code keeps conversations, as one change with one Undo. Accounts that
    /// already keep them that long, or whose settings cannot be read, are left alone.
    func setRetention(days: Int) async {
        let home = dependencies.context.home
        let changes = accounts().compactMap { account -> Change? in
            guard let now = readRetention(for: account, home: home), now != .unreadable, now.effectiveDays != days else { return nil }
            return Change(target: .retention(days: days), name: "retention", account: account.id)
        }
        let kept = days >= RealRetention.keepAll ? "all conversations" : "conversations for \(RealRetention.title(days))"
        await perform(changes, Wording(doing: "Changing how long conversations are kept", done: "Claude Code now keeps \(kept)", label: "retention"))
    }

    private struct Change: Sendable {
        var target: Target
        var name: String
        var account: String
    }

    private func switching(_ changes: [Change], on: Bool) async {
        let accounts = accounts()
        let changes = changes.filter { change in accounts.contains { $0.id == change.account } }
        guard let first = changes.first, let account = accounts.first(where: { $0.id == first.account }) else { return }
        let items = Set(changes.map(\.name)).count
        let what = changes.count == 1 ? "\(first.name) on \(account.label)" : Words.plural(items, "item")
        await perform(changes, Wording(doing: "Switching \(what)", done: "\(on ? "Turned on" : "Turned off") \(what)"))
    }

    private func perform(_ changes: [Change], _ words: Wording) async {
        guard !changes.isEmpty else { return }
        let accounts = accounts()
        let context = dependencies.context
        var outcome: Outcome?
        let refused = await dependencies.writeGate.perform(words.doing) {
            outcome = await Self.execute(changes, words: words, accounts: accounts, context: context)
        }
        if let refused {
            say(refused)
            await reload()
            return
        }
        await reload()
        guard let outcome else { return }
        if outcome.changed, let stamp = outcome.stamp {
            sayWithUndo(outcome.message) { [weak self] in
                guard let self else { return }
                Task { await self.undoChange(stamp) }
            }
        } else {
            say(outcome.message)
        }
    }

    @concurrent
    private nonisolated static func execute(_ changes: [Change], words: Wording, accounts: [AccountCopy], context: RunnerContext) async -> Outcome {
        // Every folder is checked before the first write: all of it happens, or none.
        let clis = RunningCLIs(lister: context.cliLister, home: context.home)
        for account in accounts where changes.contains(where: { $0.account == account.id }) {
            let folder = account.cliConfigDir.map { Paths.expandTilde($0, home: context.home) }
                ?? (account.isDefault ? context.home.appendingPathComponent(".claude").path : nil)
            guard let folder else { return Outcome(message: "\(account.label) has no Claude Code folder. Nothing was changed.", stamp: nil, changed: false) }
            if clis.isRunning(configDir: folder) {
                return Outcome(
                    message: "Quit the Claude Code sessions using \(RealLibrary.abbreviated(folder, home: context.home)) first (or their state cannot be read). Nothing was changed.",
                    stamp: nil, changed: false
                )
            }
        }
        let session: BackupSession
        do { session = try BackupSession(root: context.backupsRoot, label: words.label) } catch {
            return Outcome(message: error.localizedDescription + " Nothing was changed.", stamp: nil, changed: false)
        }
        var done = 0
        do {
            for change in changes {
                guard let account = accounts.first(where: { $0.id == change.account }) else { continue }
                switch change.target {
                case .plugin(let id, let on): try setPluginEnabled(id, enabled: on, in: account, backup: session, home: context.home)
                case .skill(let on): try setSkillEnabled(change.name, enabled: on, in: account, backup: session, home: context.home)
                case .retention(let days):
                    try ClaudeAccountsCore.setRetention(
                        days: days == Retention.standardDays ? nil : days, in: account, backup: session, home: context.home
                    )
                }
                done += 1
            }
            try session.finish()
            return Outcome(message: "\(words.done). Backed up first.", stamp: session.stamp, changed: true)
        } catch {
            try? session.finish()
            let partly = done > 0 ? " Some were already changed: Undo puts them back." : ""
            return Outcome(message: error.localizedDescription + partly, stamp: session.stamp, changed: done > 0)
        }
    }

    private func undoChange(_ stamp: String) async {
        let context = dependencies.context
        let copies = accounts()
        var text = ""
        let refused = await dependencies.writeGate.perform("Undoing a change") {
            text = await Self.undoRun(stamp: stamp, context: context, copies: copies)
        }
        say(refused ?? text)
        await reload()
    }

    @concurrent
    private nonisolated static func undoRun(stamp: String, context: RunnerContext, copies: [AccountCopy]) async -> String {
        do {
            let report = try undo(
                stamp: stamp, root: context.backupsRoot, running: RunningCopies(lister: context.lister), copies: copies, remover: context.remover
            )
            return report.failed > 0 ? "Undone, except \(report.failed) item\(report.failed == 1 ? "" : "s"): " + report.notes.joined(separator: " ") : "Undone"
        } catch {
            return error.localizedDescription
        }
    }
}
