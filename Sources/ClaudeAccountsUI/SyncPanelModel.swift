import Foundation
import Observation
import ClaudeAccountsCore

/// What a sync from one source would bring into the destination.
public struct SyncSourcePlan: Equatable, Sendable, Identifiable {
    public var sourceId: String
    public var sourceLabel: String
    /// Session records that would be added.
    public var adds: Int
    /// Session records whose conversation pointers would be refreshed.
    public var refreshes: Int
    /// The sidebar layout plan, when layout follows this source on a sync.
    public var layout: LayoutPlan?

    public var id: String { sourceId }

    public var hasWork: Bool { adds + refreshes > 0 || layout?.hasChanges == true }
}

/// The plan shown in the sync panel: what "Sync now" would do to one destination, from every source.
public struct SyncPanelPlan: Equatable, Sendable {
    public var destinationId: String
    public var destinationLabel: String
    public var sources: [SyncSourcePlan]
    /// What the engine refused (guard problems, not signed in, unusable layout). Any refusal keeps Sync now off.
    public var refusals: [String]
    /// Errors met while planning.
    public var failures: [String]
    /// Plain notes, such as a source that is not signed in yet.
    public var notes: [String]
    /// The destination is running, or its state could not be read (see `runningVerified`).
    public var destinationRunning: Bool
    /// The process list could be read.
    public var runningVerified: Bool

    public var hasWork: Bool { sources.contains(where: \.hasWork) }

    /// Sections the user has to create by hand in the destination, across all sources, in order.
    public var missingSections: [String] {
        var seen = Set<String>()
        return sources.flatMap { $0.layout?.missingSections ?? [] }.filter { seen.insert($0.lowercased()).inserted }
    }

    /// "Create these sections in <label>: A, B", or nil when none are missing.
    public var missingSectionsText: String? {
        let missing = missingSections
        guard !missing.isEmpty else { return nil }
        return "Create these sections in \(destinationLabel): \(missing.joined(separator: ", "))"
    }

    /// What is compared before applying: a plan that changed since it was shown is shown again first.
    var essentials: [String] {
        sources.map { "\($0.sourceId):\($0.adds):\($0.refreshes):\($0.layout?.assignmentsChanged ?? -1):\($0.layout?.pinsCopied ?? -1):\($0.layout?.hasChanges ?? false)" }
            + refusals.map { "refused: \($0)" } + failures.map { "failed: \($0)" }
    }
}

/// What the last "Sync now" did.
public struct SyncPanelResult: Equatable, Sendable {
    public var written: Int
    public var failed: Int
    /// The backup the run created; nil when it wrote nothing.
    public var stamp: String?
    /// Errors and refusals reported by the run.
    public var problems: [String]

    public var summary: String { "\(written) written, \(failed) failed" }
}

/// A backup the panel can undo.
public struct UndoCandidate: Equatable, Sendable {
    public var stamp: String
    public var date: Date?
    /// Files the run added (they go to the Trash).
    public var added: Int
    /// Files the run changed (they are restored from the backup).
    public var refreshed: Int
    /// Labels of the accounts the run wrote into.
    public var accountLabels: [String]
    /// The run was started from this panel while the app has been open.
    public var createdHere: Bool

    /// What the undo will do, in words.
    public var details: String {
        var parts: [String] = []
        if added > 0 { parts.append("moves \(added) added file\(added == 1 ? "" : "s") to the Trash") }
        if refreshed > 0 { parts.append("restores \(refreshed) changed file\(refreshed == 1 ? "" : "s") to how \(refreshed == 1 ? "it was" : "they were") before") }
        let action = parts.isEmpty ? "changes nothing (the run recorded no files)" : parts.joined(separator: " and ")
        let place = accountLabels.isEmpty ? "" : " in \(accountLabels.joined(separator: ", "))"
        let origin: String
        if createdHere {
            origin = "It is the sync you ran here."
        } else {
            let when = date.map { " from \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
            origin = "It is another run\(when) (a launcher or the terminal), the newest that changed this account."
        }
        return "Undoing \(stamp) \(action)\(place). \(origin) What it overwrites is backed up first."
    }
}

/// The sync panel of one account: the plan for that account as destination, Sync now and Undo last.
///
/// The plan is always computed and shown before Sync now can run. Planning, applying and undoing run off the
/// main actor; a result is applied only while it still belongs to the selected account (generation counter).
@MainActor
@Observable
public final class SyncPanelModel {
    public enum Phase: Equatable, Sendable {
        case idle
        case planning
        case ready
        case applying
        case undoing
    }

    public private(set) var destinationId: String?
    public private(set) var phase: Phase = .idle
    public private(set) var plan: SyncPanelPlan?
    /// The last Sync now of the selected account.
    public private(set) var result: SyncPanelResult?
    /// A short explanation when Sync now stopped before writing (the copy opened, the plan changed).
    public private(set) var notice: String?
    public private(set) var undoCandidate: UndoCandidate?
    /// Set by `requestUndo`; the view shows a confirmation for it.
    public private(set) var pendingUndo: UndoCandidate?
    public private(set) var undoMessage: String?
    /// A sync or undo is running, for whichever account; nothing else may start meanwhile.
    public private(set) var isBusy = false
    /// Also copy the main account's sidebar sections on this run (for an account whose setting is "Ask").
    public private(set) var includeLayout = false

    /// Called after something was written (sync or undo), so the window refreshes its status.
    @ObservationIgnored public var afterChange: @MainActor () async -> Void = {}

    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private var accounts: [AccountCopy] = []
    @ObservationIgnored private var generation = 0
    /// Stamps created by this panel since the app started, per destination id, oldest first.
    @ObservationIgnored private var createdStamps: [String: [String]] = [:]
    /// Stamps undone from this panel; never offered again, even if the engine's marker could not be written.
    @ObservationIgnored private var undoneStamps: Set<String> = []

    public init(dependencies: AppDependencies) {
        self.dependencies = dependencies
    }

    private var destination: AccountCopy? {
        guard let destinationId else { return nil }
        return accounts.first { $0.id == destinationId }
    }

    // MARK: Plan

    /// Selects the destination and computes its plan. A different destination drops everything shown.
    public func show(destination id: String?, accounts: [AccountCopy]) async {
        // The refresh that follows a sync or undo lands here too; the running operation replans itself.
        if id == destinationId, phase == .applying || phase == .undoing {
            self.accounts = accounts
            return
        }
        if id != destinationId {
            includeLayout = false
            plan = nil
            result = nil
            notice = nil
            undoCandidate = nil
            pendingUndo = nil
            undoMessage = nil
        }
        destinationId = id
        self.accounts = accounts
        await replan()
    }

    /// Turns the sidebar sections of the next run on or off (the "Ask" setting) and works the plan out again.
    public func setIncludeLayout(_ on: Bool) async {
        guard on != includeLayout, phase != .applying, phase != .undoing else { return }
        includeLayout = on
        await replan()
    }

    /// Computes the plan again for the selected destination. Ignored while a sync or undo runs.
    public func reload(accounts: [AccountCopy]) async {
        guard phase != .applying, phase != .undoing else { return }
        self.accounts = accounts
        await replan()
    }

    private func replan() async {
        generation += 1
        let current = generation
        guard let destination else {
            phase = .idle
            return
        }
        phase = .planning
        let computed = await Self.computePlan(
            destination: destination, accounts: accounts, context: dependencies.context, layout: includeLayout
        )
        let candidate = await Self.findUndoCandidate(
            destination: destination, accounts: accounts, created: createdStamps[destination.id] ?? [],
            undone: undoneStamps, context: dependencies.context
        )
        guard current == generation else { return }
        plan = computed
        undoCandidate = candidate
        phase = .ready
    }

    @concurrent
    nonisolated static func computePlan(
        destination: AccountCopy, accounts: [AccountCopy], context: RunnerContext, layout: Bool = false
    ) async -> SyncPanelPlan {
        // One listing for the whole plan, so every check sees the same moment.
        let listing = SnapshotLister(context.lister)
        var planContext = context
        planContext.lister = listing
        let running = RunningCopies(lister: listing).isRunning(destination)

        var plan = SyncPanelPlan(
            destinationId: destination.id, destinationLabel: destination.label, sources: [], refusals: [],
            failures: [], notes: [], destinationRunning: running, runningVerified: listing.isAvailable
        )
        func index(of source: AccountCopy) -> Int {
            if let found = plan.sources.firstIndex(where: { $0.sourceId == source.id }) { return found }
            plan.sources.append(SyncSourcePlan(sourceId: source.id, sourceLabel: source.label, adds: 0, refreshes: 0))
            return plan.sources.count - 1
        }
        do {
            _ = try performSync(SyncOptions(dryRun: true, layout: layout, target: destination.id), accounts: accounts, context: planContext) { event in
                switch event.kind {
                case .sessions(let adds, let refreshes, _):
                    guard let source = event.source else { return }
                    let at = index(of: source)
                    plan.sources[at].adds = adds
                    plan.sources[at].refreshes = refreshes
                case .layout(let layout, _):
                    guard let source = event.source else { return }
                    plan.sources[index(of: source)].layout = layout
                case .refusal:
                    plan.refusals.append(event.text)
                case .failure:
                    plan.failures.append(event.text)
                case .message:
                    // Per-pair count lines repeat the structured events; keep only the other notes.
                    if event.text.contains("not signed in yet") { plan.notes.append(event.text) }
                }
            }
        } catch {
            plan.failures.append(error.localizedDescription)
        }
        return plan
    }

    // MARK: Sync now

    /// Why Sync now is off, or nil when it can run.
    public var syncDisabledReason: String? {
        if isBusy, phase != .applying, phase != .undoing { return "Another sync or undo is running" }
        if !isBusy, let reason = dependencies.writeGate.busyReason { return reason }
        switch phase {
        case .idle, .planning: return "Working out what would change…"
        case .applying: return "Syncing…"
        case .undoing: return "Undoing…"
        case .ready: break
        }
        guard let plan, plan.destinationId == destinationId else { return "Working out what would change…" }
        if !plan.runningVerified {
            return "Cannot tell whether \(plan.destinationLabel) is open: the process list could not be read, so nothing is written"
        }
        if plan.destinationRunning { return Self.quitFirst(plan.destinationLabel) }
        if !plan.refusals.isEmpty { return "\(Brand.productName) does not recognise this data; nothing is written until the problems listed are resolved" }
        if !plan.failures.isEmpty { return "The plan could not be worked out completely" }
        if !plan.hasWork { return "Already in step with the other accounts" }
        return nil
    }

    public var canSyncNow: Bool { syncDisabledReason == nil }

    static func quitFirst(_ label: String) -> String {
        "Quit \(label) first: Claude cannot be changed while it is open"
    }

    /// Runs the shown plan: the same engine path as `claude-accounts sync --target <destination>`, in one
    /// backup. Does nothing unless a plan for this destination is shown and allows it. The running state
    /// is checked again first, and a plan that changed since it was shown is shown again instead of applied.
    /// True when the plan was applied. Otherwise nothing was written and `notice` says why.
    @discardableResult
    public func syncNow() async -> Bool {
        if !isBusy, let reason = dependencies.writeGate.busyReason {
            notice = reason
            return false
        }
        guard canSyncNow, let shown = plan, let destination else {
            notice = syncDisabledReason
            return false
        }
        var applied = false
        let refused = await dependencies.writeGate.perform("Syncing \(destination.label)") {
            applied = await runSync(shown: shown, destination: destination)
        }
        if let refused { notice = refused }
        return applied
    }

    /// True while any write (this one or another flow's) holds the app's write gate.
    public var isWriteGateHeld: Bool { dependencies.writeGate.isHeld }

    private func runSync(shown: SyncPanelPlan, destination: AccountCopy) async -> Bool {
        generation += 1
        let current = generation
        isBusy = true
        defer { isBusy = false }
        phase = .applying
        notice = nil
        undoMessage = nil
        let accounts = self.accounts
        let context = dependencies.context

        let layout = includeLayout
        let fresh = await Self.computePlan(destination: destination, accounts: accounts, context: context, layout: layout)
        guard current == generation else {
            if destinationId == destination.id { phase = .ready }
            notice = "The plan changed while it was being checked, so nothing was written."
            return false
        }
        if !fresh.runningVerified || fresh.destinationRunning {
            plan = fresh
            notice = fresh.runningVerified
                ? Self.quitFirst(destination.label)
                : "Cannot tell whether \(destination.label) is open, so nothing was written"
            phase = .ready
            return false
        }
        if fresh.essentials != shown.essentials {
            plan = fresh
            notice = "What would change is different from a moment ago. Check the plan again before syncing."
            phase = .ready
            return false
        }

        let outcome = await Self.apply(destination: destination, accounts: accounts, context: context, layout: layout)
        if let stamp = outcome.stamp {
            createdStamps[destination.id, default: []].append(stamp)
        }
        if current == generation {
            result = outcome
        }
        await afterChange()
        if current == generation {
            phase = .ready
            await replan()
        }
        return true
    }

    @concurrent
    nonisolated static func apply(
        destination: AccountCopy, accounts: [AccountCopy], context: RunnerContext, layout: Bool = false
    ) async -> SyncPanelResult {
        var problems: [String] = []
        do {
            let summary = try performSync(SyncOptions(layout: layout, target: destination.id), accounts: accounts, context: context) { event in
                switch event.kind {
                case .refusal, .failure: problems.append(event.text)
                default: break
                }
            }
            return SyncPanelResult(written: summary.written, failed: summary.failed, stamp: summary.backupStamp, problems: problems)
        } catch {
            return SyncPanelResult(written: 0, failed: 0, stamp: nil, problems: problems + [error.localizedDescription])
        }
    }

    // MARK: Undo

    /// The newest backup that touched `destination`, whoever made it (this panel, a launcher or the terminal), so
    /// an older run is never restored over a newer one. `createdHere` only says whether this panel made it. Runs
    /// already undone and the backups an undo took of what it overwrote (`undo-...`) are never offered here; the
    /// latter can be undone with `claude-accounts undo <stamp>`.
    @concurrent
    nonisolated static func findUndoCandidate(
        destination: AccountCopy, accounts: [AccountCopy], created: [String], undone: Set<String> = [],
        context: RunnerContext
    ) async -> UndoCandidate? {
        // A run that was already undone is never offered again: a second undo would restore old content over
        // whatever was written since.
        let entries = StatusProbe.backupEntries(backupsRoot: context.backupsRoot)
            .filter {
                !isUndoSafetyStamp($0.stamp) && !isUndone(stamp: $0.stamp, root: context.backupsRoot)
                    && !undone.contains($0.stamp)
            }
        let roots = StatusProbe.roots(of: destination, home: context.home)
        let chosen = entries.filter { StatusProbe.touches($0.manifest, roots: roots) }
            .max { ($0.date, $0.stamp) < ($1.date, $1.stamp) }
        let createdHere = chosen.map { created.contains($0.stamp) } ?? false
        guard let chosen else { return nil }
        let labels = accounts.filter { StatusProbe.touches(chosen.manifest, roots: StatusProbe.roots(of: $0, home: context.home)) }
            .map(\.label)
        return UndoCandidate(
            stamp: chosen.stamp, date: chosen.date, added: chosen.manifest.added.count,
            refreshed: chosen.manifest.refreshed.count, accountLabels: labels, createdHere: createdHere
        )
    }

    /// Asks for confirmation of undoing `undoCandidate`.
    public func requestUndo() {
        guard phase == .ready, !isBusy, let undoCandidate else { return }
        pendingUndo = undoCandidate
    }

    public func cancelUndo() {
        pendingUndo = nil
    }

    /// Runs the confirmed undo. Does nothing without a pending confirmation.
    public func confirmUndo() async {
        guard let candidate = pendingUndo, phase == .ready, !isBusy else { return }
        pendingUndo = nil
        let refused = await dependencies.writeGate.perform("Undoing a sync") { await runUndo(candidate) }
        if let refused { undoMessage = refused }
    }

    private func runUndo(_ candidate: UndoCandidate) async {
        generation += 1
        let current = generation
        isBusy = true
        defer { isBusy = false }
        phase = .undoing
        undoMessage = nil
        let outcome = await Self.runUndo(stamp: candidate.stamp, accounts: accounts, context: dependencies.context)
        if outcome.completed {
            undoneStamps.insert(candidate.stamp)
            for key in createdStamps.keys { createdStamps[key]?.removeAll { $0 == candidate.stamp } }
        }
        if current == generation { undoMessage = outcome.message }
        await afterChange()
        if current == generation {
            phase = .ready
            await replan()
        }
    }

    @concurrent
    nonisolated static func runUndo(stamp: String, accounts: [AccountCopy], context: RunnerContext) async -> (message: String, completed: Bool) {
        do {
            let report = try undo(
                stamp: stamp, root: context.backupsRoot, running: RunningCopies(lister: context.lister),
                copies: accounts, remover: context.remover
            )
            var text = "Undid \(stamp): removed \(report.removed), restored \(report.restored), skipped \(report.skipped), failed \(report.failed)."
            if let safety = report.safetyStamp {
                text += " What it replaced is saved in backup \(safety) (to put it back, run: claude-accounts undo \(safety))."
            }
            if !report.notes.isEmpty { text += "\n" + report.notes.joined(separator: "\n") }
            return (text, report.failed == 0)
        } catch BackupError.alreadyUndone(let stamp) {
            return (BackupError.alreadyUndone(stamp: stamp).errorDescription ?? "Already undone.", true)
        } catch {
            return ("Nothing was undone: \(error.localizedDescription)", false)
        }
    }
}
