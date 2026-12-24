import Foundation
import Observation
import ClaudeAccountsCore

/// "Add from GitHub": a link is pasted, the repository is downloaded and read, and what is ticked is added to the
/// ticked accounts. Nothing in it is run, and nothing is added before that.
@MainActor
@Observable
final class GitHubAddModel {
    enum Step: Equatable { case link, looking, found, adding, done }
    enum Showing: Hashable { case plugins, skills }

    /// One command that was run, and how it went.
    struct Result: Identifiable, Equatable {
        let id: Int
        var account: String
        var command: String
        var ok: Bool
        var message: String
    }

    var address = ""
    private(set) var step: Step = .link
    private(set) var problem: String?
    private(set) var contents: RepoContents?
    /// The link as it turned out to be readable.
    private(set) var link: GitHubLink?
    var showing: Showing = .plugins
    var accounts: Set<String>
    private(set) var picked: Set<String> = []
    private(set) var results: [Result] = []
    /// What is running now.
    private(set) var running: String?
    /// Where Claude Code is. With none, no plugin can be installed.
    private(set) var claude: String?

    @ObservationIgnored private let app: AppModel
    /// Where the download was unpacked, removed once the sheet is done with it.
    @ObservationIgnored private var scratch: URL?

    deinit {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    init(app: AppModel) {
        self.app = app
        accounts = Set([(app.accounts.first(where: \.isDefault) ?? app.accounts.first)?.id].compactMap { $0 })
    }

    var plugins: [RepoItem] { contents?.plugins ?? [] }
    var skills: [RepoItem] { contents?.skills ?? [] }
    var items: [RepoItem] { showing == .plugins ? plugins : skills }
    var chosen: [RepoItem] { items.filter { picked.contains($0.id) } }
    var canAdd: Bool { step == .found && !chosen.isEmpty && !accounts.isEmpty && !(installs && claude == nil) }
    /// Plugins of a marketplace are installed by Claude Code; everything else is copied.
    var installs: Bool { chosen.first?.kind == .marketplacePlugin }

    func toggle(_ item: RepoItem) {
        guard step == .found, item.problem == nil else { return }
        if picked.remove(item.id) == nil { picked.insert(item.id) }
    }

    /// Removes the download. It goes on its own too, when the sheet is closed.
    func discard() {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
        scratch = nil
    }

    // MARK: Looking

    func look() async {
        guard step == .link else { return }
        guard let typed = GitHubLink(address) else {
            problem = "Paste a link to a repository on github.com, or owner/repository."
            return
        }
        problem = nil
        picked = []
        step = .looking
        discard()
        do {
            let (link, contents) = try await read(typed)
            try Task.checkCancellation()
            guard !contents.plugins.isEmpty || !contents.skills.isEmpty else {
                problem = "Nothing Claude Code can use was found there: no skill, no plugin and no marketplace."
                step = .link
                return
            }
            self.link = link
            self.contents = contents
            claude = app.dependencies.github.findClaude(app.dependencies.context.home)
            showing = contents.plugins.isEmpty ? .skills : .plugins
            // One thing of a kind starts ticked; with several you say which.
            picked = Self.onlyOnes(contents)
            step = .found
        } catch {
            problem = Task.isCancelled ? nil : error.localizedDescription
            step = .link
        }
    }

    private static func onlyOnes(_ contents: RepoContents) -> Set<String> {
        var only: Set<String> = []
        for list in [contents.plugins, contents.skills] where list.count == 1 && list[0].problem == nil {
            only.insert(list[0].id)
        }
        return only
    }

    /// The first way of reading the link that leads somewhere, since a branch name may hold slashes.
    private func read(_ typed: GitHubLink) async throws -> (GitHubLink, RepoContents) {
        var last: any Error = DownloadError.notFound
        for candidate in typed.candidates {
            do {
                let archive = try await app.dependencies.github.download(candidate.archiveURL)
                discard()
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claudock-github-\(UUID().uuidString)", isDirectory: true)
                scratch = folder
                return (candidate, try await Self.open(archive, into: folder, link: candidate))
            } catch DownloadError.notFound {
                last = DownloadError.notFound
            } catch RepositoryError.noFolder(let path) {
                last = RepositoryError.noFolder(path)
            }
        }
        throw last
    }

    @concurrent
    private nonisolated static func open(_ archive: URL, into folder: URL, link: GitHubLink) async throws -> RepoContents {
        defer { try? FileManager.default.removeItem(at: archive) }
        return try inspectRepository(at: unpackArchive(archive, into: folder), link: link)
    }

    // MARK: Adding

    /// The `claude` commands for one account, without the program's name.
    func steps(state: MarketplaceState) -> [[String]] {
        guard let link, let market = contents?.marketplace else { return [] }
        let first = state == .same ? ["plugin", "marketplace", "update", market] : ["plugin", "marketplace", "add", link.marketplaceSource]
        return [first] + chosen.map { ["plugin", "install", "\($0.name)@\(market)"] }
    }

    /// Adds what is ticked to the ticked accounts. False when nothing was added.
    @discardableResult
    func add() async -> Bool {
        guard canAdd, let link else { return false }
        if let reason = app.writeGate.busyReason {
            problem = reason
            return false
        }
        problem = nil
        let targets = app.accounts.filter { accounts.contains($0.id) }
        if installs { return await install(on: targets, from: link) }
        step = .adding
        let added = await app.libraryFiles.addFromRepository(chosen, from: link.page, to: targets.map(\.id))
        step = added ? .done : .found
        return added
    }

    private func install(on targets: [AccountCopy], from link: GitHubLink) async -> Bool {
        guard let market = contents?.marketplace, let claude else { return false }
        results = []
        let wanted = chosen
        step = .adding
        let refused = await app.writeGate.perform("Adding from GitHub") {
            for account in targets { await self.install(wanted, on: account, market: market, link: link, program: claude) }
        }
        running = nil
        if let refused {
            problem = refused
            step = .found
            return false
        }
        await app.pluginFiles.reload()
        await app.libraryFiles.reload()
        step = .done
        return results.contains { $0.ok && $0.command.hasPrefix("claude plugin install") }
    }

    private func install(_ wanted: [RepoItem], on account: AccountCopy, market: String, link: GitHubLink, program: String) async {
        let home = app.dependencies.context.home
        let label = app.accountLabel(account.id)
        func refuse(_ why: String) {
            record(label, "", ClaudeAnswer(ok: false, message: why))
        }
        guard let environment = claudeEnvironment(program: program, account: account, home: home) else {
            return refuse("\(label) has no Claude Code folder, so nothing was installed there.")
        }
        func run(_ arguments: [String]) async -> Bool {
            let command = "claude " + arguments.joined(separator: " ")
            running = "\(command) on \(label)"
            let answer = await app.dependencies.github.runClaude(program, arguments + ["--json"], environment)
            record(label, command, answer)
            return answer.ok
        }
        let state = marketplaceState(market, from: link, account: account, home: home)
        switch state {
        case .taken(let source):
            return refuse("\(label) already has a marketplace called \(market), from \(source). Nothing was changed there.")
        case .otherBranch(let branch):
            return refuse(
                "\(label) already has this marketplace, following \(branch ?? "its default branch"), so it was not switched. "
                    + "Paste the link for that branch, or remove the marketplace first."
            )
        case .absent, .same:
            break
        }
        var commands = steps(state: state)
        // Nothing can come from a marketplace that could not be added.
        guard await run(commands.removeFirst()) else { return }
        // What Claude Code is about to install from, held against what was shown.
        let copy = readAccountPlugins(for: account, home: home).marketplaces.first { $0.name == market }?.location
        let changed = await Self.changed(wanted, in: market, at: copy, link: link)
        guard changed.isEmpty else {
            refuse(
                "What Claude Code downloaded for \(changed.joined(separator: ", ")) is not what you were shown, "
                    + "so nothing was installed on \(label)."
            )
            // Only one added just now: removing a marketplace also uninstalls what came from it.
            if state == .absent { _ = await run(["plugin", "marketplace", "remove", market]) }
            return
        }
        for arguments in commands { _ = await run(arguments) }
    }

    @concurrent
    private nonisolated static func changed(_ shown: [RepoItem], in market: String, at copy: String?, link: GitHubLink) async -> [String] {
        guard let copy else { return shown.map(\.name) }
        return changedSinceShown(shown, in: market, copy: URL(fileURLWithPath: copy), link: link)
    }

    private func record(_ account: String, _ command: String, _ answer: ClaudeAnswer) {
        results.append(Result(id: results.count, account: account, command: command, ok: answer.ok, message: answer.message))
    }
}
