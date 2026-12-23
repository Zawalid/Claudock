import Foundation
import Observation
import ClaudeAccountsCore

/// Reads the conversations and project folders of the real accounts into the Sessions store, and runs the few changes
/// the Sessions and Projects pages can make: bring conversations into an account, and start a project's CLAUDE.md.
///
/// Reading changes nothing and runs off the main actor. Every change goes through the app's one write gate, is
/// refused while the account's Claude app is open (or cannot be told), is recorded in a backup so the toast can offer
/// Undo, and is read back from disk afterwards. Pins and each project's default account are the app's own
/// preferences, not Claude data.
@MainActor
@Observable
final class SessionFilesModel {
    private(set) var loaded = false

    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored var accounts: @MainActor () -> [AccountCopy] = { [] }
    @ObservationIgnored var say: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored var sayWithUndo: @MainActor (String, @escaping @MainActor () -> Void) -> Void = { text, _ in _ = text }
    /// Reads the accounts' status again (what each one is waiting for), after a change.
    @ObservationIgnored var refreshStatus: @MainActor () async -> Void = {}
    @ObservationIgnored var defaults: UserDefaults = .standard
    @ObservationIgnored private let cache: TranscriptStatsCache
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadAgain = false
    @ObservationIgnored private var lastRead: Date?
    @ObservationIgnored private var fileNames: [String: String] = [:]
    @ObservationIgnored private var infoCache: [String: (info: ProjectInfo, at: Date)] = [:]

    static let pinsKey = "pinnedSessions"
    static let defaultAccountsKey = "projectDefaultAccounts"

    init(dependencies: AppDependencies, store: SessionStore) {
        self.dependencies = dependencies
        self.store = store
        cache = TranscriptStatsCache(file: dependencies.context.supportDir.appendingPathComponent("cache/conversations.plist"))
    }

    /// Saves what the pages change in the app's preferences.
    func connect() {
        store.pinsChanged = { [weak self] ids in
            guard let self else { return }
            self.defaults.set(ids, forKey: Self.pinsKey)
        }
        store.defaultAccountsChanged = { [weak self] map in
            guard let self else { return }
            self.defaults.set(map, forKey: Self.defaultAccountsKey)
        }
    }

    // MARK: Reading

    /// Reads the session files and project folders again. Skipped when a read finished less than `maxAge` seconds ago.
    /// Calls that arrive during a read wait for it and ask for one more pass.
    func reload(maxAge: TimeInterval = 0) async {
        if let lastRead, maxAge > 0, dependencies.now().timeIntervalSince(lastRead) < maxAge, reloadTask == nil { return }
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

    private struct Scanned: Sendable {
        var sessions: [ScannedSession]
        var infos: [String: ProjectInfo]
    }

    private func readOnce() async {
        let accounts = accounts()
        // Asked before the accounts are read: finding nothing then says nothing about the conversations.
        guard !accounts.isEmpty else { return }
        // The first time, the list is shown as soon as it is known; the numbers that take reading follow.
        if !loaded { await read(accounts, quick: true) }
        await read(accounts, quick: false)
    }

    private func read(_ accounts: [AccountCopy], quick: Bool) async {
        let context = dependencies.context
        let now = dependencies.now()
        let fresh = infoCache.filter { now.timeIntervalSince($0.value.at) < 10 }.mapValues(\.info)
        let found = await Self.scan(
            accounts: accounts, home: context.home, eligibility: context.eligibility, cache: cache, known: fresh, quick: quick
        )
        let pins = Set(defaults.stringArray(forKey: Self.pinsKey) ?? [])
        let defaultAccounts = defaults.dictionary(forKey: Self.defaultAccountsKey) as? [String: String] ?? [:]
        let built = await Self.build(
            found, accounts: accounts, home: context.home, now: now, pinned: pins, defaultAccounts: defaultAccounts
        )
        for (path, info) in found.infos where fresh[path] == nil { infoCache[path] = (info, now) }
        fileNames = built.fileNames
        if store.mainId != built.mainId { store.mainId = built.mainId }
        if store.sessions != built.sessions { store.sessions = built.sessions }
        if store.projects != built.projects { store.projects = built.projects }
        if store.projectServers != built.servers { store.projectServers = built.servers }
        if let id = store.selectedId, store.session(id: id) == nil { store.selectedId = nil }
        // A list still missing its numbers does not count as a read.
        if !quick { lastRead = now }
        loaded = true
    }

    @concurrent
    private nonisolated static func build(
        _ found: Scanned, accounts: [AccountCopy], home: URL, now: Date, pinned: Set<String>, defaultAccounts: [String: String]
    ) async -> RealSessions.Built {
        RealSessions.build(
            scanned: found.sessions, infos: found.infos, accounts: accounts, home: home, now: now,
            pinned: pinned, defaultAccounts: defaultAccounts
        )
    }

    @concurrent
    private nonisolated static func scan(
        accounts: [AccountCopy], home: URL, eligibility: EligibilityContext, cache: TranscriptStatsCache,
        known: [String: ProjectInfo], quick: Bool
    ) async -> Scanned {
        let recorded = scanSessions(accounts: accounts, home: home, eligibility: eligibility, cache: cache, quick: quick)
        // Conversations started in a terminal have no record in the Claude app: they are found from their transcripts.
        let sessions = recorded + scanTerminalSessions(accounts: accounts, home: home, recorded: recorded, cache: cache, quick: quick)
        if !quick { cache.save() }
        let folders = RealSessions.projectFolders(of: sessions)
        let missing = folders.filter { known[$0] == nil }
        let box = InfoBox(count: missing.count)
        DispatchQueue.concurrentPerform(iterations: missing.count) { index in
            box.set(index, scanProject(at: missing[index]))
        }
        var infos = known
        for (index, folder) in missing.enumerated() { infos[folder] = box.get(index) }
        return Scanned(sessions: sessions, infos: infos)
    }

    private final class InfoBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [ProjectInfo?]
        init(count: Int) { items = Array(repeating: nil, count: count) }
        func set(_ index: Int, _ info: ProjectInfo) { lock.withLock { items[index] = info } }
        func get(_ index: Int) -> ProjectInfo {
            lock.withLock { items[index] } ?? ProjectInfo(exists: false)
        }
    }

    func talkSearch() -> TalkSearch { TalkSearch(accounts: accounts, home: dependencies.context.home) }

    /// The messages of a conversation, read from its transcript. Empty when the file is gone.
    func transcript(of session: WorkSession, around line: Int? = nil) async -> [TranscriptMessage] {
        let home = dependencies.context.home
        let accounts = accounts()
        let cli = session.cliId
        let entries = await Self.readTranscriptEntries(cliId: cli, accounts: accounts, home: home, around: line)
        return RealSessions.transcriptMessages(entries)
    }

    @concurrent
    private nonisolated static func readTranscriptEntries(cliId: String, accounts: [AccountCopy], home: URL, around: Int?) async -> [TranscriptEntry] {
        guard !cliId.isEmpty, !cliId.contains("/") else { return [] }
        var folders: [URL] = []
        for account in accounts {
            if let dir = account.cliConfigDir, !dir.isEmpty {
                folders.append(URL(fileURLWithPath: Paths.expandTilde(dir, home: home), isDirectory: true))
            } else if account.isDefault {
                folders.append(home.appendingPathComponent(".claude", isDirectory: true))
            }
        }
        for folder in folders {
            let projects = folder.appendingPathComponent("projects", isDirectory: true)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? [] where !name.hasPrefix(".") {
                let file = projects.appendingPathComponent(name).appendingPathComponent("\(cliId).jsonl")
                if FileManager.default.fileExists(atPath: file.path) { return readTranscript(at: file, around: around) }
            }
        }
        return []
    }

    // MARK: Writing

    private struct Job {
        var owner: String
        /// Accounts whose Claude app must be closed.
        var desktop: [AccountCopy] = []
    }

    private struct Outcome: Sendable {
        var message: String
        var stamp: String?
        var changed: Bool
    }

    @discardableResult
    private func run(_ job: Job, label: String, work: @escaping @Sendable (BackupSession, RunnerContext) throws -> String) async -> Bool {
        let context = dependencies.context
        var outcome: Outcome?
        let refused = await dependencies.writeGate.perform(job.owner) {
            outcome = await Self.execute(job, label: label, context: context, work: work)
        }
        if let refused {
            say(refused)
            return false
        }
        infoCache = [:]
        await refreshStatus()
        await reload()
        guard let outcome else { return false }
        if outcome.changed, let stamp = outcome.stamp {
            sayWithUndo(outcome.message) { [weak self] in
                guard let self else { return }
                Task { await self.undoChange(stamp) }
            }
        } else {
            say(outcome.message)
        }
        return outcome.changed
    }

    @concurrent
    private nonisolated static func execute(
        _ job: Job, label: String, context: RunnerContext, work: @Sendable (BackupSession, RunnerContext) throws -> String
    ) async -> Outcome {
        for copy in job.desktop where RunningCopies(lister: context.lister).isRunning(copy) {
            return Outcome(message: "Quit \(copy.label) first: Claude cannot be changed while it is open. Nothing was changed.", stamp: nil, changed: false)
        }
        let session: BackupSession
        do {
            session = try BackupSession(root: context.backupsRoot, label: label)
        } catch {
            return Outcome(message: error.localizedDescription + " Nothing was changed.", stamp: nil, changed: false)
        }
        do {
            let message = try work(session, context)
            try session.finish()
            return Outcome(message: message, stamp: session.stamp, changed: true)
        } catch {
            try? session.finish()
            return Outcome(message: error.localizedDescription, stamp: nil, changed: false)
        }
    }

    private func undoChange(_ stamp: String) async {
        let context = dependencies.context
        let copies = accounts()
        var text = ""
        let refused = await dependencies.writeGate.perform("Undoing a change to conversations") {
            text = await Self.undoRun(stamp: stamp, context: context, copies: copies)
        }
        say(refused ?? text)
        infoCache = [:]
        await refreshStatus()
        await reload()
    }

    @concurrent
    private nonisolated static func undoRun(stamp: String, context: RunnerContext, copies: [AccountCopy]) async -> String {
        do {
            let report = try undo(
                stamp: stamp, root: context.backupsRoot, running: RunningCopies(lister: context.lister), copies: copies,
                remover: context.remover
            )
            if report.failed > 0 { return "Undone, except \(report.failed) item\(report.failed == 1 ? "" : "s"): " + report.notes.joined(separator: " ") }
            return "Undone"
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Bring in

    /// Brings conversations from Main into `account`: the ones it lacks are added, the ones it holds in an older
    /// version are pointed at Main's newer one. Only what is ticked is touched.
    func bringIn(_ ids: Set<String>, into accountId: String) async {
        let all = accounts()
        guard let main = all.first(where: \.isDefault) ?? all.first, let target = all.first(where: { $0.id == accountId }), target.id != main.id else { return }
        let wanted = Set(ids.compactMap { fileNames[$0] })
        guard !wanted.isEmpty else { say("Nothing to bring in."); return }
        await run(Job(owner: "Bringing conversations into \(target.label)", desktop: [target]), label: "bring-in") { session, context in
            let running = RunningCopies(lister: context.lister)
            var plan = planSessionSync(from: main, to: target, ctx: context.eligibility, running: running)
            plan.adds = plan.adds.filter { wanted.contains($0.fileName) }
            plan.refreshes = plan.refreshes.filter { wanted.contains($0.fileName) }
            guard !plan.adds.isEmpty || !plan.refreshes.isEmpty else {
                throw LibraryMessage("Nothing to bring in: these conversations are already in \(target.label), or cannot be copied.")
            }
            let result = try applySessionSync(plan, from: main, to: target, ctx: context.eligibility, backup: session, running: running)
            if result.written == 0 {
                let why = (result.errors + result.skipped).first ?? "nothing could be written"
                throw LibraryMessage("Nothing was brought in: \(why).")
            }
            var text = "Brought \(Words.plural(result.written, "conversation")) into \(target.label). Backed up first."
            if result.failed > 0 { text += " \(result.failed) could not be copied." }
            return text
        }
    }

    // MARK: Project instructions

    /// Creates `CLAUDE.md` in a project folder, empty or from Main's instructions. Refuses when one is already there.
    func createInstructions(in project: WorkProject, fromMain: Bool) async {
        guard let folder = project.full else { return }
        let all = accounts()
        let main = all.first(where: \.isDefault) ?? all.first
        let name = project.id
        await run(Job(owner: "Creating CLAUDE.md in \(name)"), label: "project-instructions") { session, context in
            var text = "# \(name)\n"
            if fromMain {
                guard let main else { throw LibraryMessage("There is no Main account to start from.") }
                let file = readInstructions(for: main, main: main, home: context.home)
                if !file.text.isEmpty { text = file.text }
            }
            try createProjectInstructions(in: folder, text: text, backup: session)
            return "Created CLAUDE.md in \(name)"
        }
    }

    func reveal(_ path: String) { dependencies.reveal(URL(fileURLWithPath: path)) }
}
