import Foundation
import Observation
import ClaudeAccountsCore

/// Reads skills, agents and commands from the accounts' real Claude Code folders into the library store, and applies
/// the changes the pages make to those folders.
///
/// Every change
///   - goes through the app's one write gate (one writer at a time),
///   - for a change that replaces or removes something, first checks that Claude and its command-line sessions are not
///     using the folders involved (a listing that cannot be read counts as running),
///   - is recorded in a backup session when it adds or replaces files, so the toast can offer Undo, and
///   - sends what it removes to the Trash.
/// Engine work runs off the main actor. The folders are read again after every change.
@MainActor
@Observable
final class LibraryFilesModel {
    /// The files of edited agents and commands whose save is waiting or running.
    private var saving: Set<String> = []
    /// The files whose last save failed or was refused. The edit is kept until it is written.
    private(set) var unsaved: Set<String> = []
    var isSaving: Bool { !saving.isEmpty }
    /// The folders were read at least once.
    private(set) var loaded = false

    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private let store: LibraryStore
    @ObservationIgnored var accounts: @MainActor () -> [AccountCopy] = { [] }
    @ObservationIgnored var say: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored var sayWithUndo: @MainActor (String, @escaping @MainActor () -> Void) -> Void = { text, _ in _ = text }
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadAgain = false
    @ObservationIgnored private var instructionPaths: [String: String] = [:]
    @ObservationIgnored private var libraries: [String: AccountLibrary] = [:]
    @ObservationIgnored private var saveTasks: [String: Task<Void, Never>] = [:]
    /// Edits not yet written, by file path.
    @ObservationIgnored private var pending: [String: LibraryItem] = [:]
    /// One backup session per file being edited, reused while the edits keep coming.
    @ObservationIgnored private var editSessions: [String: EditSession] = [:]

    init(dependencies: AppDependencies, store: LibraryStore) {
        self.dependencies = dependencies
        self.store = store
    }

    private var home: URL { dependencies.context.home }

    fileprivate func copy(_ id: String) -> AccountCopy? { accounts().first { $0.id == id } }
    fileprivate var main: AccountCopy? { accounts().first(where: \.isDefault) ?? accounts().first }

    /// "~/.claude/skills/x" for a path under the home folder.
    func shown(_ path: String) -> String { RealLibrary.abbreviated(path, home: home) }

    // MARK: Reading

    /// Reads every account's folders and replaces the store's skills, agents and commands. Skipped while an edit is
    /// being saved, so typing is never overwritten. Calls that arrive while a read is running wait for it, and ask for
    /// one more pass, so the result always reflects the folders as they were after the latest call.
    func reload() async {
        guard !isSaving else { return }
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
        guard !isSaving else { return }
        let accounts = accounts()
        guard !accounts.isEmpty else { return }
        let home = home
        let result = await Self.scan(accounts: accounts, home: home)
        guard !isSaving else { return }
        let scanned = result.libraries
        libraries = scanned
        applyInstructions(result.instructions)
        var items = RealLibrary.items(from: scanned, accounts: accounts, home: home)
        items.agents = items.agents.map(keepingUnwritten)
        items.commands = items.commands.map(keepingUnwritten)
        if store.skills != items.skills { store.skills = items.skills }
        if store.agents != items.agents { store.agents = items.agents }
        if store.commands != items.commands { store.commands = items.commands }
        if let id = store.selectedSkill, !items.skills.contains(where: { $0.id == id }) { store.selectedSkill = nil }
        if let key = store.selectedAgent, !(items.agents + items.commands).contains(where: { $0.key == key }) { store.selectedAgent = nil }
        loaded = true
    }

    private struct Scanned: Sendable {
        var libraries: [String: AccountLibrary]
        var instructions: [String: AccountInstructions]
    }

    @concurrent
    private nonisolated static func scan(accounts: [AccountCopy], home: URL) async -> Scanned {
        var instructions: [String: AccountInstructions] = [:]
        if let main = accounts.first(where: \.isDefault) ?? accounts.first {
            for account in accounts { instructions[account.id] = readInstructions(for: account, main: main, home: home) }
        }
        return Scanned(libraries: RealLibrary.scan(accounts: accounts, home: home), instructions: instructions)
    }

    /// Puts each account's CLAUDE.md into the store: its own text, or Main's text when it reads Main's file.
    private func applyInstructions(_ found: [String: AccountInstructions]) {
        var text: [String: String] = [:]
        var mode: [String: InstructionMode] = [:]
        var age: [String: Int] = [:]
        let now = Date()
        for (id, file) in found {
            text[id] = file.text
            mode[id] = file.state == .shared ? .shared : .own
            // No age for an account that has no CLAUDE.md.
            if let modified = file.modified { age[id] = max(0, Int(now.timeIntervalSince(modified) / 60)) }
        }
        if store.claudeMd != text { store.claudeMd = text }
        if store.instructionMode != mode { store.instructionMode = mode }
        if store.instructionAge != age { store.instructionAge = age }
        instructionPaths = found.compactMapValues(\.path)
    }

    // MARK: Writing

    /// What a change needs before it may run, and whether it is recorded for Undo.
    private struct Job {
        var owner: String
        /// Accounts whose Claude app must be closed.
        var desktop: [AccountCopy] = []
        /// CLI folders no Claude Code session may be using.
        var folders: [String] = []
        var backup = false
    }

    private struct Outcome: Sendable {
        var message: String
        var stamp: String?
        var changed: Bool
        /// It stopped part way: what was written can still be undone, but the change did not happen as asked.
        var partial = false
    }

    @discardableResult
    private func run(_ job: Job, work: @escaping @Sendable (BackupSession?, RunnerContext) throws -> String) async -> Bool {
        let context = dependencies.context
        var outcome: Outcome?
        let refused = await dependencies.writeGate.perform(job.owner) {
            outcome = await Self.execute(job, context: context, work: work)
        }
        if let refused {
            say(refused)
            return false
        }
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
        return outcome.changed && !outcome.partial
    }

    @concurrent
    private nonisolated static func execute(
        _ job: Job, context: RunnerContext, work: @Sendable (BackupSession?, RunnerContext) throws -> String
    ) async -> Outcome {
        for copy in job.desktop where RunningCopies(lister: context.lister).isRunning(copy) {
            return Outcome(message: "Quit \(copy.label) first: Claude cannot be changed while it is open. Nothing was changed.", stamp: nil, changed: false)
        }
        let clis = RunningCLIs(lister: context.cliLister, home: context.home)
        for folder in Set(job.folders) where clis.isRunning(configDir: folder) {
            return Outcome(
                message: "Quit the Claude Code sessions using \(RealLibrary.abbreviated(folder, home: context.home)) first (or their state cannot be read). Nothing was changed.",
                stamp: nil, changed: false
            )
        }
        var session: BackupSession?
        if job.backup {
            do {
                session = try BackupSession(root: context.backupsRoot, label: "library")
            } catch {
                return Outcome(message: error.localizedDescription + " Nothing was changed.", stamp: nil, changed: false)
            }
        }
        do {
            let message = try work(session, context)
            try session?.finish()
            return Outcome(message: message, stamp: session?.stamp, changed: true)
        } catch {
            try? session?.finish()
            guard let session, wrote(session) else { return Outcome(message: error.localizedDescription, stamp: nil, changed: false) }
            return Outcome(
                message: error.localizedDescription + " Part of it was written already, and Undo takes it back.",
                stamp: session.stamp, changed: true, partial: true
            )
        }
    }

    /// Whether the backup of a run lists anything it added or replaced.
    private nonisolated static func wrote(_ session: BackupSession) -> Bool {
        guard let data = try? Data(contentsOf: session.directory.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(BackupManifest.self, from: data)
        else { return false }
        return !manifest.added.isEmpty || !manifest.refreshed.isEmpty
    }

    private func undoChange(_ stamp: String) async {
        let context = dependencies.context
        let copies = accounts()
        var text = ""
        let refused = await dependencies.writeGate.perform("Undoing a library change") {
            text = await Self.undoRun(stamp: stamp, context: context, copies: copies)
        }
        say(refused ?? text)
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

    // MARK: Adding

    /// Gives `account` its own copy of each item, taken from Main when it has one, else from an account that does.
    func addCopies(_ items: [LibraryItem], to account: String) async {
        guard let target = copy(account), let main else { return }
        let sources: [(LibraryItem, AccountCopy)] = items.compactMap { item in
            guard let holder = ([main.id] + accounts().map(\.id)).first(where: { item.has[$0] == .own }), let source = copy(holder) else { return nil }
            return (item, source)
        }
        guard !sources.isEmpty else { say("Nothing to copy: no account has its own copy of it."); return }
        let work = sources.map { ($0.0.kind, $0.0.id, $0.1, $0.0.paths[$0.1.id]) }
        let label = sources.count == 1 ? sources[0].0.name : "\(sources.count) items"
        await run(Job(owner: "Adding \(label) to \(target.label)", backup: true)) { session, context in
            guard let session else { return "Nothing was changed." }
            let failed = try Self.each(work, name: { $0.1 }) { entry in
                let (kind, name, source, path) = entry
                switch kind {
                case .skill:
                    try copySkill(named: name, from: source, to: target, backup: session, home: context.home)
                case .agent, .command:
                    guard let path else { throw LibraryError.missing(name) }
                    let text = String(decoding: try Data(contentsOf: URL(fileURLWithPath: path)), as: UTF8.self)
                    try createMarkdownEntry(
                        folder: kind == .agent ? "agents" : "commands", name: name, text: text, in: target, backup: session, home: context.home
                    )
                }
            }
            return "Added \(label) to \(target.label)" + failed
        }
    }

    /// Makes new files from the dialogs: a skill, an agent or a command, on each chosen account.
    func create(kind: ItemKind, name: String, description: String, model: String, tools: String, on accountIDs: [String]) async {
        let targets = accountIDs.compactMap(copy)
        guard !targets.isEmpty else { return }
        let mainID = main?.id
        let linked = Set(targets.filter { target in
            guard kind != .skill, target.id != mainID, let library = self.library(target.id) else { return false }
            return (kind == .agent ? library.agentsFolder : library.commandsFolder) == .sharedWithMain
        }.map(\.id))
        let writeTargets = targets.filter { !linked.contains($0.id) || !(mainID.map(accountIDs.contains) ?? false) }
        let names = targets.map(\.label).joined(separator: ", ")
        await run(Job(owner: "Creating \(name)", backup: true)) { session, context in
            guard let session else { return "Nothing was changed." }
            let failed = try Self.each(writeTargets, name: \.label) { target in
                switch kind {
                case .skill:
                    try createSkill(name: name, text: newSkillText(name: name, description: description), in: target, backup: session, home: context.home)
                case .agent:
                    try createMarkdownEntry(
                        folder: "agents", name: name, text: newAgentText(name: name, description: description, model: model, tools: tools),
                        in: target, backup: session, home: context.home
                    )
                case .command:
                    try createMarkdownEntry(
                        folder: "commands", name: name, text: newCommandText(name: name, description: description),
                        in: target, backup: session, home: context.home
                    )
                }
                return
            }
            return "Created \(kind == .command ? "/" : "")\(name) on \(names)" + failed
        }
        if store.items(kind).contains(where: { $0.id == name }) {
            if kind == .skill { store.selectedSkill = name } else { store.selectedAgent = kind == .command ? "cmd-" + name : name }
        }
    }

    /// Copies a skill folder chosen on this Mac into each chosen account.
    func importSkill(from source: URL, name: String, on accountIDs: [String]) async {
        let targets = accountIDs.compactMap(copy)
        guard !targets.isEmpty else { return }
        await run(Job(owner: "Importing \(name)", backup: true)) { session, context in
            guard let session else { return "Nothing was changed." }
            let failed = try Self.each(targets, name: \.label) { target in
                _ = try importSkillFolder(from: source, as: name, into: target, backup: session, home: context.home)
            }
            return "Imported \(name) to \(targets.map(\.label).joined(separator: ", "))" + failed
        }
        if store.skills.contains(where: { $0.id == name }) { store.selectedSkill = name }
    }

    /// Copies what was found in a repository into each account's skills. True when all of it was added.
    func addFromRepository(_ items: [RepoItem], from page: String, to accountIDs: [String]) async -> Bool {
        let targets = accountIDs.compactMap(copy)
        guard !items.isEmpty, !targets.isEmpty else { return false }
        let pairs = targets.flatMap { target in items.map { (target: target, item: $0) } }
        let what = items.count == 1 ? items[0].name : "\(items.count) \(items[0].kind == .skill ? "skills" : "plugins")"
        let added = await run(Job(owner: "Adding \(what)", backup: true)) { session, context in
            guard let session else { return "Nothing was changed." }
            let failed = try Self.each(pairs, name: { "\($0.item.name) on \($0.target.label)" }) {
                _ = try addRepositoryItem($0.item, from: page, into: $0.target, backup: session, home: context.home)
            }
            return "Added \(what) to \(targets.map(\.label).joined(separator: ", "))" + failed
        }
        if added, items.count == 1, store.skills.contains(where: { $0.id == items[0].name }) { store.selectedSkill = items[0].name }
        return added
    }

    /// Copies an agent or command next to the original, as `<name>-copy`, on every account that has its own.
    func duplicate(_ item: LibraryItem) async {
        guard item.kind != .skill else { return }
        let holders = accounts().filter { item.has[$0.id] == .own }
        let paths = item.paths
        let newName = item.id + "-copy"
        await run(Job(owner: "Duplicating \(item.name)", backup: true)) { session, context in
            guard let session else { return "Nothing was changed." }
            let failed = try Self.each(holders.filter { paths[$0.id] != nil }, name: \.label) { holder in
                let text = String(decoding: try Data(contentsOf: URL(fileURLWithPath: paths[holder.id] ?? "")), as: UTF8.self)
                try createMarkdownEntry(
                    folder: item.kind == .agent ? "agents" : "commands", name: newName, text: text, in: holder, backup: session, home: context.home
                )
            }
            return "Duplicated as \(item.kind == .command ? "/" : "")\(newName)" + failed
        }
    }

    // MARK: Sharing

    /// What sharing or un-sharing does to this item on this account, in words, for the confirmation.
    func wholeFolderNote(_ item: LibraryItem) -> String? {
        switch item.kind {
        case .skill: return nil
        case .agent: return "Agents are shared as one folder, so this covers every agent, not only \(item.name)."
        case .command: return "Commands cannot be shared yet."
        }
    }

    func canShare(_ item: LibraryItem) -> Bool { item.kind != .command }

    /// Makes `account` read Main's copy of each item (a skill, or the whole agents folder).
    func share(_ items: [LibraryItem], with account: String) async {
        guard let target = copy(account), let main else { return }
        let shareable = items.filter(canShare)
        guard !shareable.isEmpty else { say("Commands cannot be shared yet. Copy it instead."); return }
        let wantsAgents = shareable.contains { $0.kind == .agent }
        let skills = shareable.filter { $0.kind == .skill }.map(\.id)
        let label = skills.count + (wantsAgents ? 1 : 0) == 1 && !wantsAgents ? skills[0] : "\(skills.count + (wantsAgents ? 1 : 0)) items"
        await run(Job(owner: "Sharing \(label) with \(target.label)", desktop: [target], folders: [cliFolder(target)].compactMap { $0 })) { _, context in
            var done = 0
            var notes: [String] = []
            var steps: [ShareItem] = skills.map { .skill($0) }
            if wantsAgents { steps.append(.agents) }
            for item in steps {
                let plan = planSwitch(item, to: .shared, copy: target, main: main)
                if let reason = plan.blockedReason { notes.append(reason); continue }
                if plan.steps.isEmpty { continue }
                // One that fails does not hide the ones that were already switched.
                do {
                    try applySwitch(plan, running: false, confirm: false, remover: context.remover)
                    done += 1
                } catch {
                    notes.append(error.localizedDescription)
                }
            }
            if done == 0 {
                if let note = notes.first { throw LibraryMessage(note) }
                return "Nothing to change: \(target.label) reads Main's already."
            }
            if !notes.isEmpty {
                return "\(target.label) now reads Main's copy of \(done) of \(steps.count). What it had of its own is in the Trash. Not shared: \(notes.joined(separator: " "))"
            }
            return "\(target.label) now reads Main's \(label). What it had of its own is in the Trash."
        }
    }

    /// Gives `account` its own copy of an item it reads from Main (a skill, or the whole agents folder).
    func makeOwn(_ item: LibraryItem, on account: String) async {
        guard let target = copy(account), let main else { return }
        guard canShare(item) else { say("Commands are not shared, so every account already has its own."); return }
        let shareItem: ShareItem = item.kind == .agent ? .agents : .skill(item.id)
        let folders = [cliFolder(target), cliFolder(main)].compactMap { $0 }
        await run(Job(owner: "Copying \(item.name) to \(target.label)", desktop: [target], folders: folders)) { _, context in
            let plan = planSwitch(shareItem, to: .fresh, copy: target, main: main)
            if let reason = plan.blockedReason { throw LibraryMessage(reason) }
            try applySwitch(plan, running: false, confirm: false, remover: context.remover)
            return "\(target.label) has its own \(item.kind == .agent ? "agents" : item.name) now"
        }
    }

    // MARK: Removing

    /// Moves an item off one account to the Trash. When the account is Main and others read its copy, they each get
    /// their own copy first, so only Main loses it.
    func remove(_ item: LibraryItem, from account: String) async {
        guard let target = copy(account), let main else { return }
        let readers = accounts().filter { $0.id != account && item.has[$0.id] == .shared }
        if account == main.id, item.kind == .command, !readers.isEmpty {
            say("\(readers.map(\.label).joined(separator: ", ")) read Main's commands folder. Give them their own first, then remove it.")
            return
        }
        let kind = item.kind
        let name = item.id
        let folders = ([target] + readers).compactMap { cliFolder($0) }
        await run(Job(owner: "Removing \(item.name) from \(target.label)", desktop: [target] + readers, folders: folders)) { _, context in
            if account == main.id {
                for reader in readers {
                    let plan = planSwitch(kind == .agent ? .agents : .skill(name), to: .fresh, copy: reader, main: main)
                    if let reason = plan.blockedReason { throw LibraryMessage(reason) }
                    try applySwitch(plan, running: false, confirm: false, remover: context.remover)
                }
            }
            try trashLibraryEntry(kind: kind == .skill ? "skills" : kind == .agent ? "agents" : "commands", name: name, in: target, remover: context.remover, home: context.home)
            return "Removed \(item.name) from \(target.label). It is in the Trash."
        }
    }

    /// Moves an item off every account that has it, to the Trash.
    func deleteEverywhere(_ item: LibraryItem) async {
        let holders = accounts().filter { item.has[$0.id] != nil }
        let kind = item.kind
        let name = item.id
        let folders = holders.compactMap { cliFolder($0) }
        await run(Job(owner: "Deleting \(item.name)", desktop: holders, folders: folders)) { _, context in
            // Accounts that read Main's folder lose it with Main's file; the others each move their own entry.
            for holder in holders where item.has[holder.id] == .own || (kind == .skill && item.has[holder.id] == .shared) {
                try trashLibraryEntry(kind: kind == .skill ? "skills" : kind == .agent ? "agents" : "commands", name: name, in: holder, remover: context.remover, home: context.home)
            }
            return "Deleted \(item.name) from every account. It is in the Trash."
        }
    }

    // MARK: Editing

    /// Writes the item's edited fields to its file after a short pause. The file is backed up first, once per editing
    /// burst, and only the fields that changed are rewritten. Each file has its own pause, so editing a second item
    /// never drops the first one's save.
    func scheduleSave(_ kind: ItemKind, _ id: String) {
        guard let item = store.item(kind, id), let path = editPath(item) else { return }
        pending[path] = item
        saving.insert(path)
        unsaved.remove(path)
        saveTasks[path]?.cancel()
        saveTasks[path] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self else { return }
            await self.save(path)
        }
    }

    /// Whether the last save of this item did not reach its file.
    func isUnsaved(_ item: LibraryItem) -> Bool { editPath(item).map(unsaved.contains) ?? false }

    private func save(_ path: String) async {
        // Another write may hold the gate for a moment, such as the save of another item.
        for _ in 0..<20 where dependencies.writeGate.owner != nil {
            try? await Task.sleep(for: .milliseconds(250))
            // A newer edit of this file took over.
            if Task.isCancelled { return }
        }
        guard let item = pending[path] else {
            saving.remove(path)
            return
        }
        let context = dependencies.context
        let box = editSession(for: path)
        var message: String?
        let refused = await dependencies.writeGate.perform("Saving \(item.name)") {
            message = await Self.write(path: path, item: item, box: box, context: context)
        }
        if let text = refused ?? message { say(text) }
        let written = message == nil && refused == nil
        if written { box.touch() }
        // A newer edit of the same file is waiting: its own task writes it.
        guard pending[path] == item else { return }
        if written { pending[path] = nil } else { unsaved.insert(path) }
        saving.remove(path)
        saveTasks[path] = nil
    }

    /// The item read from disk, with the fields of an edit that has not been written yet.
    private func keepingUnwritten(_ item: LibraryItem) -> LibraryItem {
        guard let path = editPath(item), let edit = pending[path] else { return item }
        var out = item
        out.desc = edit.desc
        out.model = edit.model
        out.tools = edit.tools
        out.prompt = edit.prompt
        return out
    }

    @concurrent
    private nonisolated static func write(path: String, item: LibraryItem, box: EditSession, context: RunnerContext) async -> String? {
        do {
            let current = String(decoding: try Data(contentsOf: URL(fileURLWithPath: path)), as: UTF8.self)
            guard let text = RealLibrary.updatedText(current: current, item: item) else { return nil }
            let session = try box.session(root: context.backupsRoot)
            try saveMarkdownEntry(at: path, text: text, backup: session)
            try session.finish()
            return nil
        } catch {
            return "Could not save \(item.name): \(error.localizedDescription)"
        }
    }

    /// The file the editor changes: Main's copy when Main has its own, else the first account that does.
    func editPath(_ item: LibraryItem) -> String? {
        let order = ([main?.id].compactMap { $0 } + accounts().map(\.id))
        guard let holder = order.first(where: { item.has[$0] == .own }) else { return nil }
        return item.paths[holder]
    }

    private func editSession(for path: String) -> EditSession {
        if let existing = editSessions[path], existing.isFresh { return existing }
        let box = EditSession()
        editSessions[path] = box
        return box
    }

    // MARK: Finder and editor

    /// A path as the pages show it ("~/.claude/skills/x") turned back into a real one.
    func expanded(_ shown: String) -> String { Paths.expandTilde(shown, home: home) }

    /// Asks for a folder on this Mac that holds a skill.
    func chooseSkillFolder() async -> URL? { await dependencies.chooseFolder("Choose a skill folder", nil) }

    func reveal(_ path: String) { dependencies.reveal(URL(fileURLWithPath: path)) }
    func open(_ path: String) { dependencies.openApplication(URL(fileURLWithPath: path)) }

    private func library(_ id: String) -> AccountLibrary? { libraries[id] }

    /// Runs `body` for every element, so one failure does not hide what was written for the others. Returns the words
    /// for what failed (empty when nothing did), and throws when nothing at all could be done.
    nonisolated static func each<T>(_ items: [T], name: (T) -> String, _ body: (T) throws -> Void) throws -> String {
        var failed: [String] = []
        for item in items {
            do { try body(item) } catch { failed.append("\(name(item)): \(error.localizedDescription)") }
        }
        if !items.isEmpty, failed.count == items.count { throw LibraryMessage(failed.joined(separator: " ")) }
        return failed.isEmpty ? "" : ". Failed for \(failed.joined(separator: "; "))"
    }

    /// The folder an account's Claude Code keeps its files in, or nil when it has none.
    private func cliFolder(_ account: AccountCopy) -> String? {
        if let dir = account.cliConfigDir, !dir.isEmpty { return Paths.expandTilde(dir, home: home) }
        return account.isDefault ? home.appendingPathComponent(".claude", isDirectory: true).path : nil
    }
}

/// A message from a step that failed, shown as it is.
struct LibraryMessage: Error, LocalizedError, Sendable {
    var text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

/// The backup session of one file being edited. Reused for ten minutes after its last save, so a run of edits is one
/// backup of the file as it was before the first of them.
final class EditSession: @unchecked Sendable {
    private let lock = NSLock()
    private var current: BackupSession?
    private var last = Date.distantPast

    var isFresh: Bool { lock.withLock { Date().timeIntervalSince(last) < 600 } }

    func touch() { lock.withLock { last = Date() } }

    func session(root: URL) throws -> BackupSession {
        try lock.withLock {
            if let current, Date().timeIntervalSince(last) < 600 { last = Date(); return current }
            let made = try BackupSession(root: root, label: "library-edit")
            current = made
            last = Date()
            return made
        }
    }
}

// MARK: - CLAUDE.md

extension LibraryFilesModel {
    /// Where an account's CLAUDE.md is (Main's, for an account that reads it).
    func instructionsPath(_ id: String) -> String? { instructionPaths[id] }

    /// Saves the text as the account's own CLAUDE.md after backing the old file up. True when it was written.
    func saveInstructions(_ id: String, text: String, message: String) async -> Bool {
        guard let target = copy(id) else { return false }
        return await run(Job(owner: "Saving the instructions of \(target.label)", backup: true)) { session, context in
            guard let session else { return "Nothing was changed." }
            try ClaudeAccountsCore.saveInstructions(text: text, in: target, backup: session, home: context.home)
            return message
        }
    }

    /// Makes the account read Main's CLAUDE.md. Its own file moves to the Trash.
    @discardableResult
    func shareInstructions(_ id: String) async -> Bool {
        guard let target = copy(id), let main else { return false }
        return await run(Job(owner: "Sharing the instructions with \(target.label)", desktop: [target], folders: [cliFolder(target)].compactMap { $0 })) { _, context in
            let plan = planSwitch(.claudeMD, to: .shared, copy: target, main: main)
            if let reason = plan.blockedReason { throw LibraryMessage(reason) }
            try applySwitch(plan, running: false, confirm: false, remover: context.remover)
            return "\(target.label) now reads Main's instructions. Its own file is in the Trash."
        }
    }

    /// Gives an account that reads Main's CLAUDE.md a file of its own, a copy of Main's.
    @discardableResult
    func makeInstructionsOwn(_ id: String) async -> Bool {
        guard let target = copy(id), let main else { return false }
        let folders = [cliFolder(target), cliFolder(main)].compactMap { $0 }
        return await run(Job(owner: "Copying the instructions to \(target.label)", desktop: [target], folders: folders)) { _, context in
            let plan = planSwitch(.claudeMD, to: .fresh, copy: target, main: main)
            if let reason = plan.blockedReason { throw LibraryMessage(reason) }
            try applySwitch(plan, running: false, confirm: false, remover: context.remover)
            return "\(target.label) has its own instructions now."
        }
    }
}
