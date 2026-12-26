import Foundation
import Observation
import ClaudeAccountsCore

/// Reads the change journal into Activity and undoes a change from it. The journal is the set of backup folders this
/// app makes before every write, so there is nothing separate to keep in step.
@MainActor
@Observable
final class SafetyFilesModel {
    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private let store: SafetyStore
    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var generation = 0

    @ObservationIgnored var accounts: () -> [AccountCopy] = { [] }
    @ObservationIgnored var snapshots: () -> [SnapshotRow] = { [] }
    @ObservationIgnored var name: (String) -> String = { $0 }
    @ObservationIgnored var say: @MainActor (String) -> Void = { _ in }
    /// Runs after an undo, so the pages that show the files read them again.
    @ObservationIgnored var afterChange: @MainActor () async -> Void = {}

    private(set) var isLoading = false

    init(dependencies: AppDependencies, store: SafetyStore) {
        self.dependencies = dependencies
        self.store = store
    }

    func reload(maxAge: TimeInterval = 0) async {
        if maxAge > 0, let loadedAt, dependencies.now().timeIntervalSince(loadedAt) < maxAge { return }
        generation += 1
        let mine = generation
        isLoading = true
        let root = dependencies.context.backupsRoot
        let since = dependencies.now().addingTimeInterval(-Double(ActivityReal.days) * 86_400)
        let journal = await Self.read(root: root, since: since)
        let renames = await Self.readRenames(dependencies.context.supportDir)
        guard mine == generation else { return }
        let entries = ActivityReal.entries(
            journal: journal, accounts: accounts(), home: dependencies.context.home, snapshots: snapshots(), name: name,
            renames: renames, since: since
        )
        store.load(entries: entries, capped: journal.count >= ActivityReal.limit)
        loadedAt = dependencies.now()
        isLoading = false
    }

    @concurrent
    private nonisolated static func read(root: URL, since: Date) async -> [JournalEntry] {
        readChangeJournal(root: root, since: since, limit: ActivityReal.limit)
    }

    @concurrent
    private nonisolated static func readRenames(_ supportDir: URL) async -> [RenameRecord] {
        renameRecords(in: supportDir)
    }

    /// Undoes the change of `entry` after the person confirmed: added files go to the Trash and replaced files come
    /// back from the backup. Refused while a copy it touches is open, and the engine takes a safety copy first.
    func undo(_ entry: ActivityEntry) async {
        guard let stamp = entry.journal else { return }
        let context = dependencies.context
        let copies = accounts()
        var failure: String?
        store.problem = nil
        let refused = await dependencies.writeGate.perform("Undoing a change") {
            failure = await Self.undoRun(stamp: stamp, context: context, copies: copies)
        }
        // A failure stays on the Activity page: a passing message would cut it short.
        store.problem = refused ?? failure
        say(store.problem == nil ? "Undone" : "The undo did not finish. Activity says why.")
        await afterChange()
        await reload()
    }

    @concurrent
    private nonisolated static func undoRun(stamp: String, context: RunnerContext, copies: [AccountCopy]) async -> String? {
        do {
            let report = try ClaudeAccountsCore.undo(
                stamp: stamp, root: context.backupsRoot, running: RunningCopies(lister: context.lister), copies: copies, remover: context.remover
            )
            return report.failed > 0 ? "Undone, except \(report.failed) item\(report.failed == 1 ? "" : "s"): " + report.notes.joined(separator: " ") : nil
        } catch {
            return error.localizedDescription
        }
    }
}
