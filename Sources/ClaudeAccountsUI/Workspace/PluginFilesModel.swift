import Foundation
import Observation
import ClaudeAccountsCore

/// Reads plugins, marketplaces and MCP servers from the accounts' real Claude Code folders into the library store, and
/// switches a plugin or a skill on or off for an account.
///
/// Reading changes nothing and runs off the main actor; secrets are never loaded (only the names of a server's
/// environment variables). The changes made here are those two switches in an account's `settings.json`: each goes
/// through the app's write gate, is refused while a Claude Code session is using that folder (or it cannot be told), is
/// backed up so the toast can offer Undo, and is read back afterwards. Installing, updating, removing and everything
/// about servers and marketplaces runs the account's own `claude` command in Terminal, where the owner sees it.
@MainActor
@Observable
final class PluginFilesModel {
    private(set) var loaded = false
    /// The skills each account has switched off, by folder name.
    private(set) var skillsOff: [String: Set<String>] = [:]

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
        }
        reloadTask = task
        await task.value
        reloadTask = nil
    }

    private func readOnce() async {
        let accounts = accounts()
        guard !accounts.isEmpty else { return }
        let home = dependencies.context.home
        let projects = sessions.projects.compactMap { project in project.full.map { (project.id, $0) } }
        let input = await Self.scan(accounts: accounts, home: home, projects: projects)
        let off = await Self.readOff(accounts: accounts, home: home)
        if skillsOff != off { skillsOff = off }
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

    // MARK: The switches

    private struct Outcome: Sendable {
        var message: String
        var stamp: String?
        var changed: Bool
    }

    private enum Target: Sendable {
        case plugin(id: String)
        case skill
    }

    /// Switches an installed plugin on or off for one account.
    func setEnabled(_ plugin: LibraryPlugin, account accountId: String, on: Bool) async {
        await change(.plugin(id: plugin.id), named: plugin.name, account: accountId, on: on)
    }

    /// Switches one of an account's own skills off, or back on.
    func setSkill(_ name: String, account accountId: String, on: Bool) async {
        await change(.skill, named: name, account: accountId, on: on)
    }

    private func change(_ target: Target, named name: String, account accountId: String, on: Bool) async {
        guard let account = accounts().first(where: { $0.id == accountId }) else { return }
        let label = account.label
        let folder = account.cliConfigDir.map { Paths.expandTilde($0, home: dependencies.context.home) }
            ?? (account.isDefault ? dependencies.context.home.appendingPathComponent(".claude").path : nil)
        let context = dependencies.context
        var outcome: Outcome?
        let refused = await dependencies.writeGate.perform("Switching \(name) on \(label)") {
            outcome = await Self.execute(target, on: on, account: account, folder: folder, name: name, context: context)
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
    private nonisolated static func execute(_ target: Target, on: Bool, account: AccountCopy, folder: String?, name: String, context: RunnerContext) async -> Outcome {
        guard let folder else { return Outcome(message: "\(account.label) has no Claude Code folder. Nothing was changed.", stamp: nil, changed: false) }
        let clis = RunningCLIs(lister: context.cliLister, home: context.home)
        if clis.isRunning(configDir: folder) {
            return Outcome(
                message: "Quit the Claude Code sessions using \(RealLibrary.abbreviated(folder, home: context.home)) first (or their state cannot be read). Nothing was changed.",
                stamp: nil, changed: false
            )
        }
        let session: BackupSession
        do { session = try BackupSession(root: context.backupsRoot, label: "plugins") } catch {
            return Outcome(message: error.localizedDescription + " Nothing was changed.", stamp: nil, changed: false)
        }
        do {
            switch target {
            case .plugin(let id): try setPluginEnabled(id, enabled: on, in: account, backup: session, home: context.home)
            case .skill: try setSkillEnabled(name, enabled: on, in: account, backup: session, home: context.home)
            }
            try session.finish()
            return Outcome(message: "\(on ? "Turned on" : "Turned off") \(name) on \(account.label). Backed up first.", stamp: session.stamp, changed: true)
        } catch {
            try? session.finish()
            return Outcome(message: error.localizedDescription, stamp: nil, changed: false)
        }
    }

    private func undoChange(_ stamp: String) async {
        let context = dependencies.context
        let copies = accounts()
        var text = ""
        let refused = await dependencies.writeGate.perform("Undoing a plugin change") {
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
