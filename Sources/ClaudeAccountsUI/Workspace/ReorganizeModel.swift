import Foundation
import Observation
import ClaudeAccountsCore

/// What the reorganize dialog shows and does: noting the folders, then looking where they went and reconnecting
/// them all. Reading and writing run off the main actor; every write goes through the app's one write gate.
@MainActor
@Observable
final class ReorganizeModel {
    enum Stage: Equatable { case reading, prepare, noted, review, done }

    private(set) var stage = Stage.reading
    private(set) var working = false
    private(set) var failure: String?

    private(set) var folderCount = 0
    private(set) var missingCount = 0
    private(set) var unfollowable: [String] = []
    private(set) var copySize: Int64 = 0
    private(set) var copy: URL?

    private(set) var followed: [FollowedFolder] = []
    private(set) var left: Set<String> = []
    private(set) var plan: RenamePlan?
    private(set) var mentioned: [String] = []
    private(set) var blockers: [RenameBlocker] = []
    private(set) var summary = ""

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let trash: (URL) throws -> Void
    @ObservationIgnored private var found: Preparation?

    init(app: AppModel, trash: @escaping (URL) throws -> Void = trashItem) {
        self.app = app
        self.trash = trash
    }

    // MARK: What the dialog says

    /// Folders that moved by themselves. What is inside one comes with it.
    var moved: [FollowedFolder] {
        followed.filter { if case .moved(_, nil) = $0.fate { true } else { false } }
    }

    /// Folders that were there when noted, cannot be found now, and that Claude still has something for. One
    /// already missing then was never this reorganization's to follow.
    var gone: [FollowedFolder] {
        followed.filter { $0.fate == .gone && $0.folder.number != nil && hasHistory($0.folder) }
    }

    /// Moved folders that wait for another to leave their new name.
    var held: [String] { plan?.held ?? [] }

    /// New places that have history already, which the reconnect adds to.
    var joining: [String] {
        guard let plan else { return [] }
        let names = Set(plan.moves.filter(\.merges).map { ($0.to as NSString).lastPathComponent })
        return plan.batch.map(\.new).filter { names.contains(encodedFolderName($0)) }
    }

    var refused: [(folder: String, why: String)] {
        followed.compactMap { one in
            if case .refused(let why) = one.fate { (one.folder.path, why.errorDescription ?? "") } else { nil }
        }
    }

    func destination(_ one: FollowedFolder) -> String {
        if case .moved(let new, _) = one.fate { new } else { "" }
    }

    func along(with path: String) -> Int {
        followed.filter { if case .moved(_, path) = $0.fate { true } else { false } }.count
    }

    var canReconnect: Bool { plan?.batch.isEmpty == false && blockers.isEmpty && !working }

    var instructions: String {
        guard let notes = app.reorganizing ?? found else { return "" }
        return moveInstructions(notes, home: app.dependencies.context.home)
    }

    private func hasHistory(_ folder: NotedFolder) -> Bool {
        app.renameWorld.hasHistory(folder.path)
    }

    // MARK: Steps

    func load() async {
        app.loadReorganizing()
        let world = app.renameWorld
        copy = Self.latestCopy(world.supportDir)
        if app.reorganizing != nil {
            stage = .noted
            return
        }
        do {
            let (notes, size) = try await Self.scan(world, at: app.dependencies.now())
            found = notes
            folderCount = notes.folders.filter { $0.number != nil }.count
            missingCount = notes.folders.count - folderCount
            unfollowable = cannotFollow(notes)
            copySize = size
        } catch {
            failure = error.localizedDescription
        }
        stage = .prepare
    }

    /// The copy first: the notes are only kept once there is something to fall back on.
    func prepare() async {
        guard stage == .prepare, let notes = found, !working else { return }
        working = true
        failure = nil
        defer { working = false }
        let world = app.renameWorld
        let refusedBy = await app.writeGate.perform("Preparing to reorganize") { [self] in
            do {
                copy = try await Self.keep(notes, in: world)
                app.loadReorganizing()
                stage = .noted
            } catch {
                failure = error.localizedDescription
            }
        }
        if let refusedBy { failure = refusedBy }
    }

    func check() async {
        app.loadReorganizing()
        guard let notes = app.reorganizing else { return }
        working = true
        failure = nil
        defer { working = false }
        do {
            let result = try await Self.look(notes, leaving: left, in: app.renameWorld)
            followed = result.followed
            plan = result.plan
            mentioned = result.mentioned
            blockers = result.plan.batch.isEmpty ? [] : await app.renameBlockers(for: result.plan)
            stage = .review
        } catch {
            failure = error.localizedDescription
            stage = .noted
        }
    }

    func include(_ path: String, _ included: Bool) async {
        if included { left.remove(path) } else { left.insert(path) }
        await check()
    }

    /// What has to be closed, looked at again while the dialog is open.
    func refreshBlockers() async {
        guard stage == .review, !working, let plan, !plan.batch.isEmpty else { return }
        let found = await app.renameBlockers(for: plan)
        if self.plan == plan, blockers != found { blockers = found }
    }

    func reconnect() async {
        guard canReconnect, let notes = app.reorganizing else { return }
        working = true
        failure = nil
        defer { working = false }
        let world = app.renameWorld
        let leaving = left
        var outcome: RenameOutcome?
        let refusedBy = await app.writeGate.perform("Reconnecting folders") { [self] in
            do {
                // Looked at again inside the gate: something may have moved or started since the list was shown.
                let now = try await Self.look(notes, leaving: leaving, in: world)
                plan = now.plan
                followed = now.followed
                blockers = await app.renameBlockers(for: now.plan)
                guard blockers.isEmpty, !now.plan.batch.isEmpty else { return }
                outcome = try await Self.perform(now.plan, in: world, at: app.dependencies.now())
            } catch {
                failure = error.localizedDescription
            }
        }
        if let refusedBy { failure = refusedBy }
        guard let outcome else { return }
        try? keepNotes(notes, for: outcome.record.stamp, in: world.supportDir)
        keepWhatIsLeft(of: notes, after: outcome, in: world)
        await app.finishReorganize(outcome)
        let count = outcome.record.batch?.count ?? 0
        summary = "\(Words.plural(count, "folder")) reconnected."
        if !outcome.keptBeside.isEmpty { summary += " Kept beside the notes already there: \(outcome.keptBeside.joined(separator: ", "))." }
        if outcome.gitProblem != nil || !outcome.leftBehind.isEmpty { summary += " Activity lists what still needs a hand." }
        stage = .done
        if app.reorganizing != nil { await check() }
    }

    /// What was reconnected leaves the notes. With nothing more to follow, they are finished with.
    private func keepWhatIsLeft(of notes: Preparation, after outcome: RenameOutcome, in world: RenameWorld) {
        var rest = notes
        let done = Set((outcome.record.batch ?? []).map(\.old))
        // What was noted at a place a folder has since taken is part of that folder's history now.
        let taken = Set((outcome.record.batch ?? []).map(\.new))
        rest.folders.removeAll { done.contains($0.path) || taken.contains($0.path) }
        let open = followFolders(rest, in: world).contains { one in
            switch one.fate {
            case .unchanged: false
            case .gone: one.folder.number != nil && world.hasHistory(one.folder.path)
            case .moved, .refused: true
            }
        }
        if open { try? saveNotes(rest, in: world.supportDir) } else { discardNotes(in: world.supportDir) }
        app.loadReorganizing()
        left = []
    }

    /// Forgets the notes. The copy stays until it is deleted.
    func finish() {
        discardNotes(in: app.renameWorld.supportDir)
        app.loadReorganizing()
        plan = nil
        followed = []
        stage = .done
        summary = "The notes are cleared."
    }

    func showCopy() {
        if let copy { app.dependencies.reveal(copy) }
    }

    func deleteCopy() {
        guard let copy else { return }
        do {
            try trash(copy)
            self.copy = nil
        } catch {
            failure = error.localizedDescription
        }
    }

    // MARK: Off the main actor

    private static func latestCopy(_ supportDir: URL) -> URL? {
        let root = safetyCopiesFolder(supportDir)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { Int($0) != nil }.max { Int($0)! < Int($1)! }.map { root.appendingPathComponent($0, isDirectory: true) }
    }

    @concurrent
    private nonisolated static func scan(_ world: RenameWorld, at now: Date) async throws -> (Preparation, Int64) {
        let notes = try noteFolders(in: world, now: now)
        return (notes, safetyCopySize(notes, in: world))
    }

    @concurrent
    private nonisolated static func keep(_ notes: Preparation, in world: RenameWorld) async throws -> URL {
        let copy = try makeSafetyCopy(notes, in: world)
        try saveNotes(notes, in: world.supportDir)
        return copy
    }

    private struct Look: Sendable {
        var followed: [FollowedFolder]
        var plan: RenamePlan
        var mentioned: [String]
    }

    @concurrent
    private nonisolated static func look(_ notes: Preparation, leaving: Set<String>, in world: RenameWorld) async throws -> Look {
        let plan = try planReorganize(notes, leaving: leaving, in: world)
        return Look(followed: followFolders(notes, in: world), plan: plan, mentioned: mentions(of: plan.batch, in: world))
    }

    @concurrent
    private nonisolated static func perform(_ plan: RenamePlan, in world: RenameWorld, at now: Date) async throws -> RenameOutcome {
        try performRename(plan, world: world, now: now)
    }
}

extension AppModel {
    /// All at once: one folder's new name may be another's old one.
    func movePreferredAccounts(_ pairs: [(from: String, to: String)]) {
        let key = SessionFilesModel.defaultAccountsKey
        guard let map = sessionFiles.defaults.dictionary(forKey: key) as? [String: String] else { return }
        var out = map
        for pair in pairs where map[pair.from] != nil { out[pair.from] = nil }
        for pair in pairs { if let account = map[pair.from] { out[pair.to] = account } }
        sessionFiles.defaults.set(out, forKey: key)
    }

    /// An undo that stopped and was then put back is an undo all the same: the notes it used open again.
    func reopenReorganization(_ stamp: String, _ batch: [RenameRequest]) {
        guard (try? reopenNotes(for: stamp, in: dependencies.context.supportDir)) == true else { return }
        movePreferredAccounts(batch.map { (from: $0.new, to: $0.old) })
        loadReorganizing()
    }

    func loadReorganizing() {
        let notes = savedNotes(in: dependencies.context.supportDir)
        if reorganizing != notes { reorganizing = notes }
    }

    /// The app's own preference keyed by folder follows each one, then everything is read again.
    func finishReorganize(_ outcome: RenameOutcome) async {
        let undone = outcome.record.state == .undone
        let batch = outcome.record.batch ?? []
        if undone {
            try? reopenNotes(for: outcome.record.stamp, in: dependencies.context.supportDir)
            loadReorganizing()
        }
        movePreferredAccounts(batch.map { undone ? (from: $0.new, to: $0.old) : (from: $0.old, to: $0.new) })
        await afterRename()
        let count = Words.plural(batch.count, "folder")
        guard !undone else { return notify("Undone for \(count)") }
        let stamp = outcome.record.stamp
        notify("Reconnected \(count)", actionLabel: "Undo") { [weak self] in
            Task { await self?.undoRename(stamp: stamp) }
        }
    }
}
