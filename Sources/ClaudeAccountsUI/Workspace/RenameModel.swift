import Foundation
import Observation
import ClaudeAccountsCore

/// What the rename sheet shows and does: the plan for the name typed, what has to be closed first, and the run.
/// Planning and writing run off the main actor; every write goes through the app's one write gate.
@MainActor
@Observable
final class RenameModel: Identifiable {
    nonisolated let id = UUID()
    let kind: RenameRequest.Kind
    let old: String
    /// Renaming, the new name of the folder. Reconnecting, the folder it became.
    var name: String {
        didSet { if name != oldValue { replan() } }
    }
    private(set) var plan: RenamePlan?
    private(set) var blockers: [RenameBlocker] = []
    private(set) var working = false

    private var refusal: String?
    private var failure: String?

    /// Why the name typed cannot be used, or else why the last run did not happen.
    var problem: String? { refusal ?? failure }
    /// A run that was refused or failed can be tried again: it plans and checks everything anew.
    var canRun: Bool { plan != nil && refusal == nil && blockers.isEmpty && !working }

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private var planning: Task<Void, Never>?

    init(app: AppModel, kind: RenameRequest.Kind, old: String, new: String?) {
        self.app = app
        self.kind = kind
        self.old = old
        name = new ?? (old as NSString).lastPathComponent
        if new != nil { replan() }
    }

    // MARK: What the sheet says

    /// The accounts that hold something of the project.
    private var accountsTouched: Int {
        guard let plan else { return 0 }
        let home = app.dependencies.context.home
        let paths = plan.files + plan.histories
        var ids = Set(plan.holdingApps)
        ids.formUnion(ActivityReal.owners(of: paths, accounts: app.accounts, home: home).map(\.id))
        // The main folder and its settings file belong to the default account, which may not name them.
        let main = home.appendingPathComponent(".claude").path
        if paths.contains(where: { $0 == main + ".json" || $0.hasPrefix(main + "/") }),
           let account = app.accounts.first(where: \.isDefault) {
            ids.insert(account.id)
        }
        return ids.count
    }

    var comingAlong: String {
        guard let plan else { return "" }
        var parts: [String] = []
        if plan.conversations > 0 { parts.append(Words.plural(plan.conversations, "conversation")) }
        if plan.memoryNotes > 0 { parts.append(Words.plural(plan.memoryNotes, "memory note")) }
        // Only those inside the folder move with it; the list also holds the folder itself and any kept elsewhere.
        let folders = [plan.request.old, plan.request.new]
        let inside = plan.worktrees.filter { path in
            !folders.contains(path) && folders.contains { path.hasPrefix($0 + "/") }
        }.count
        if inside > 0 { parts.append(Words.plural(inside, "worktree")) }
        if accountsTouched > 0 { parts.append("settings in \(Words.plural(accountsTouched, "account"))") }
        return parts.isEmpty ? "Claude keeps nothing for this folder yet." : parts.joined(separator: ", ")
    }

    var staying: String {
        guard let plan else { return "" }
        var parts = ["words inside conversations"]
        if !plan.rulesLeft.isEmpty {
            let count = plan.rulesLeft.count
            parts.append("\(Words.plural(count, "permission rule")) that \(count == 1 ? "names" : "name") the old path")
        }
        if hasBuiltPackages { parts.append("installed packages may need rebuilding") }
        return parts.joined(separator: "; ")
    }

    private var hasBuiltPackages: Bool {
        guard let request else { return false }
        let folder = kind == .rename ? request.old : request.new
        return ["node_modules", ".venv", ".build"].contains { FileManager.default.fileExists(atPath: folder + "/" + $0) }
    }

    /// Nil while the name is empty or still the folder's own.
    private var request: RenameRequest? {
        // Spaces around a typed name are not meant. A chosen folder is taken as it is.
        let typed = kind == .rename ? name.trimmingCharacters(in: .whitespacesAndNewlines) : name
        let new: String
        switch kind {
        case .rename: new = (old as NSString).deletingLastPathComponent + "/" + typed
        case .reconnect: new = typed
        }
        return typed.isEmpty || new == old ? nil : RenameRequest(kind: kind, old: old, new: new)
    }

    private func replan() {
        planning?.cancel()
        refusal = nil
        failure = nil
        guard let request else {
            plan = nil
            blockers = []
            return
        }
        let world = app.renameWorld
        planning = Task { [weak self] in
            let result = await Self.plan(request, in: world)
            guard let self, !Task.isCancelled else { return }
            switch result {
            case .success(let plan):
                self.plan = plan
            case .failure(let error):
                self.plan = nil
                self.blockers = []
                self.refusal = error.localizedDescription
            }
        }
    }

    /// Waits for the plan, then looks again at what has to be closed. The sheet calls it every second.
    func refresh() async {
        await planning?.value
        guard let plan, !working else { return }
        let found = await app.renameBlockers(for: plan)
        if self.plan == plan, blockers != found { blockers = found }
    }

    func run() async -> Bool {
        guard canRun, let request else { return false }
        working = true
        failure = nil
        defer { working = false }
        let world = app.renameWorld
        var outcome: RenameOutcome?
        let refused = await app.writeGate.perform("Renaming a project") { [self] in
            // Planned and asked again inside the gate: something may have started or changed since the sheet looked.
            switch await Self.plan(request, in: world) {
            case .failure(let error):
                failure = error.localizedDescription
            case .success(let now):
                plan = now
                blockers = await app.renameBlockers(for: now)
                guard blockers.isEmpty else { return }
                do {
                    outcome = try await Self.perform(now, in: world, at: app.dependencies.now())
                } catch {
                    failure = error.localizedDescription
                }
            }
        }
        if let refused { failure = refused }
        guard let outcome else {
            await app.afterRename()
            return false
        }
        await app.finishRename(outcome)
        return true
    }

    @concurrent
    private nonisolated static func plan(_ request: RenameRequest, in world: RenameWorld) async -> Result<RenamePlan, any Error> {
        Result { try planRename(request, in: world) }
    }

    @concurrent
    private nonisolated static func perform(_ plan: RenamePlan, in world: RenameWorld, at now: Date) async throws -> RenameOutcome {
        try performRename(plan, world: world, now: now)
    }
}

extension AppModel {
    var renameWorld: RenameWorld {
        RenameWorld(home: dependencies.context.home, supportDir: dependencies.context.supportDir, accounts: accounts)
    }

    func renameBlockers(for plan: RenamePlan) async -> [RenameBlocker] {
        await Self.blockers(plan, renameWorld, dependencies.context.lister, dependencies.processes)
    }

    @concurrent
    private nonisolated static func blockers(
        _ plan: RenamePlan, _ world: RenameWorld, _ lister: any ProcessLister, _ processes: any ProcessInspector
    ) async -> [RenameBlocker] {
        ClaudeAccountsCore.renameBlockers(plan, world: world, lister: lister, processes: processes)
    }

    /// The folder to look for again when a conversation's own is gone, or nil when there is nothing to reconnect.
    func missingProjectFolder(of session: WorkSession) -> String? {
        guard !session.cwd.isEmpty else { return nil }
        return missingFolder(above: session.cwd) { FileManager.default.fileExists(atPath: $0) }
    }

    func presentProjectRename(of folder: String) {
        let rename = RenameModel(app: self, kind: .rename, old: folder, new: nil)
        present { RenameProjectSheet(app: self, rename: rename) }
    }

    /// Asks for the folder it became, then shows what reconnecting would do.
    func chooseReconnect(for missing: String) async {
        let parent = URL(fileURLWithPath: (missing as NSString).deletingLastPathComponent, isDirectory: true)
        guard let chosen = await FolderChooser.choose(
            prompt: "Choose the folder that \((missing as NSString).lastPathComponent) was renamed or moved to", startingAt: parent
        ) else { return }
        let rename = RenameModel(app: self, kind: .reconnect, old: missing, new: chosen.path)
        present { RenameProjectSheet(app: self, rename: rename) }
    }

    /// The words for one thing that has to be closed.
    func renameBlockerText(_ blocker: RenameBlocker) -> String {
        switch blocker {
        case .app(let id):
            return "\(accountLabel(id)) is open"
        case .session(let folder, let inTerminal):
            let name = (folder as NSString).lastPathComponent
            return "\(inTerminal ? "A Terminal session" : "A session") is running in \(name)"
        }
    }

    /// The app's own preference keyed by folder, then everything read again.
    func finishRename(_ outcome: RenameOutcome) async {
        if outcome.record.batch != nil { return await finishReorganize(outcome) }
        let request = outcome.record.request
        let undone = outcome.record.state == .undone
        let from = undone ? request.new : request.old
        let to = undone ? request.old : request.new
        let selected = workspace.sessions.projects.first { $0.full == from }.map { Selection.project($0.id) }
        let wasShown = selected != nil && selection == selected
        movePreferredAccount(from: from, to: to)
        await afterRename()
        if wasShown, let project = workspace.sessions.projects.first(where: { $0.full == to }) {
            selection = .project(project.id)
        }
        let name = (to as NSString).lastPathComponent
        var text = undone
            ? (request.kind == .reconnect ? "Reconnect undone" : "Renamed back to \(name)")
            : (request.kind == .reconnect ? "Reconnected to \(name)" : "Renamed to \(name)")
        if !outcome.keptBeside.isEmpty {
            text += ". Kept beside the notes already there: \(outcome.keptBeside.joined(separator: ", "))"
        }
        // A passing message would cut a path or a command short.
        if outcome.gitProblem != nil || !outcome.leftBehind.isEmpty { text += ". Activity lists what still needs a hand." }
        guard !undone else { return notify(text) }
        let stamp = outcome.record.stamp
        notify(text, actionLabel: "Undo") { [weak self] in
            Task { await self?.undoRename(stamp: stamp) }
        }
    }

    private func movePreferredAccount(from: String, to: String) {
        let key = SessionFilesModel.defaultAccountsKey
        guard var map = sessionFiles.defaults.dictionary(forKey: key) as? [String: String],
              let account = map.removeValue(forKey: from)
        else { return }
        map[to] = account
        sessionFiles.defaults.set(map, forKey: key)
    }

    func afterRename() async {
        await sessionFiles.reload()
        await libraryFiles.reload()
        await pluginFiles.reload()
        await safetyFiles.reload()
    }

    /// Takes a finished rename back, under the same checks as doing it.
    func undoRename(stamp: String) async {
        await takeBack(stamp: stamp, interrupted: false)
    }

    /// Puts back what an interrupted rename had done.
    func putBackRename(stamp: String) async {
        await takeBack(stamp: stamp, interrupted: true)
    }

    private func takeBack(stamp: String, interrupted: Bool) async {
        let world = renameWorld
        var outcome: RenameOutcome?
        var putBack: RenameRequest?
        var stayed: [String] = []
        var many: [RenameRequest]?
        var failure: String?
        let refused = await writeGate.perform("Undoing a rename") { [self] in
            do {
                let plan = try await Self.takingBackPlan(stamp: stamp, in: world, interrupted: interrupted)
                let open = await renameBlockers(for: plan)
                guard open.isEmpty else {
                    failure = "Close first: " + open.map(renameBlockerText).joined(separator: ", ")
                    return
                }
                if interrupted {
                    many = renameRecords(in: world.supportDir).first { $0.stamp == stamp }?.batch
                    (putBack, stayed) = try await Self.putBack(stamp: stamp, in: world)
                } else {
                    outcome = try await Self.takeBack(stamp: stamp, in: world)
                }
            } catch {
                failure = error.localizedDescription
            }
        }
        if let outcome {
            await finishRename(outcome)
        } else if let putBack {
            // Many stopped part way have moved no preference yet, unless it was their undo that stopped.
            if let many { reopenReorganization(stamp, many) } else { movePreferredAccount(from: putBack.new, to: putBack.old) }
            await afterRename()
            if !stayed.isEmpty {
                workspace.safety.problem = "Put back, except these, newer conversations having their names: \(stayed.joined(separator: ", "))"
            }
            notify("Put back")
        } else {
            // A failure stays on the Activity page: a passing message would cut it short.
            workspace.safety.problem = refused ?? failure
            notify("Not undone. Activity says why.")
            await afterRename()
        }
    }

    @concurrent
    private nonisolated static func takingBackPlan(stamp: String, in world: RenameWorld, interrupted: Bool) async throws -> RenamePlan {
        interrupted ? try putBackPlan(stamp: stamp, world: world) : try undoPlan(stamp: stamp, world: world)
    }

    @concurrent
    private nonisolated static func takeBack(stamp: String, in world: RenameWorld) async throws -> RenameOutcome {
        try ClaudeAccountsCore.undoRename(stamp: stamp, world: world)
    }

    @concurrent
    private nonisolated static func putBack(stamp: String, in world: RenameWorld) async throws -> (RenameRequest?, [String]) {
        let request = renameRecords(in: world.supportDir).first { $0.stamp == stamp }?.request
        let stayed = try ClaudeAccountsCore.putBack(stamp: stamp, world: world)
        return (request, stayed)
    }
}
