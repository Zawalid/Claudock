import Foundation
import Observation
import ClaudeAccountsCore

/// One switchable item and its current state.
public struct ShareRow: Equatable, Sendable, Identifiable {
    public var item: ShareItem
    public var state: ShareState

    public var id: String { item.relativePath }

    /// The item's name as shown in the window.
    public var title: String {
        switch item {
        case .projects: return "Projects"
        case .claudeMD: return "CLAUDE.md"
        case .agents: return "Agents"
        case .skill(let name): return name
        }
    }
}

extension ShareState {
    /// The state in words.
    public var words: String {
        switch self {
        case .shared: return "Shared"
        case .fresh: return "Own copy"
        case .absent: return "Not present"
        case .broken: return "Broken link"
        }
    }
}

/// What it takes to take a finished switch back.
struct SwitchUndo: Sendable {
    enum Kind: Sendable {
        /// The account's own copy went to the Trash and a link took its place: put the copy back.
        case putBackOwnCopy(trashed: URL)
        /// A link was replaced by a copy of the shared item: trash the copy and make the link again, pointing where it did.
        case putBackLink(destination: String)
    }

    var kind: Kind
    var plan: SwitchPlan
    var copy: AccountCopy
}

/// A switch waiting for the user's confirmation.
public struct PendingSwitch: Equatable, Sendable {
    public var plan: SwitchPlan
    public var title: String
    /// `bytes` in words, with "at least" when the size is approximate.
    public var sizeText: String
    /// The switch copies or moves more than `largeSwitchBytes`, or its size is approximate: it needs an
    /// explicit acknowledgement before it can be confirmed.
    public var requiresExplicitConfirm: Bool
    /// The path of the account's own item that moves to the Trash (switch to shared from an own copy).
    public var movesToTrash: String?

    public var isBlocked: Bool { plan.blockedReason != nil }
    public var hasNothingToDo: Bool { plan.steps.isEmpty && plan.blockedReason == nil }
}

/// The share switches of one account's CLI folder. Every engine call runs off the main actor.
@MainActor
@Observable
public final class ShareModel {
    public enum Availability: Equatable, Sendable {
        /// Nothing read yet.
        case unknown
        /// The default copy owns the main folder; nothing to share with.
        case defaultAccount
        /// The account has no CLI folder.
        case noCLIFolder
        /// The account's CLI folder is the main one.
        case sameAsMain
        case ready
    }

    public private(set) var accountId: String?
    public private(set) var availability: Availability = .unknown
    /// Projects, CLAUDE.md and Agents, in that order.
    public private(set) var items: [ShareRow] = []
    /// One row per skill, by name.
    public private(set) var skills: [ShareRow] = []
    /// Leftovers of an interrupted switch, listed for the user; never deleted here.
    public private(set) var staleItems: [String] = []
    /// The label of the default copy, for "Shared with <label>".
    public private(set) var mainLabel = "the default copy"
    public private(set) var pending: PendingSwitch?
    /// The user ticked the acknowledgement a large switch needs.
    public var largeSwitchAcknowledged = false
    public private(set) var isSwitching = false
    public private(set) var isWorking = false
    /// The outcome of the last switch or repair, or why it failed.
    public private(set) var message: String?
    /// How to take the last switch back, while that is still possible.
    @ObservationIgnored private var lastSwitch: SwitchUndo?
    /// The last switch can be taken back.
    public var canUndoSwitch: Bool { lastSwitch != nil }

    /// Testing hook: called before each item the fresh copy copies, off the main actor.
    @ObservationIgnored var beforeEachCopiedItem: (@Sendable () -> Void)?

    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private var copy: AccountCopy?
    @ObservationIgnored private var main: AccountCopy?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var cancelFlag = CancelFlag()

    public init(dependencies: AppDependencies) {
        self.dependencies = dependencies
    }

    /// The Share section is shown only for an account with its own CLI folder; it is hidden for the default
    /// copy and for a copy without a CLI folder.
    public var isSectionVisible: Bool {
        switch availability {
        case .defaultAccount, .noCLIFolder: return false
        case .unknown, .sameAsMain, .ready: return true
        }
    }

    public func state(of item: ShareItem) -> ShareState? {
        (items + skills).first { $0.item == item }?.state
    }

    // MARK: Reading

    /// Selects the account and reads its states.
    public func show(account id: String?, accounts: [AccountCopy]) async {
        if id != accountId {
            pending = nil
            message = nil
            items = []
            skills = []
            staleItems = []
            availability = .unknown
        }
        accountId = id
        let home = dependencies.context.home
        let defaultCopy = accounts.first(where: \.isDefault)
        mainLabel = defaultCopy?.label ?? "the default copy"
        copy = accounts.first { $0.id == id }.map { Self.normalized($0, home: home) }
        main = defaultCopy.map { Self.normalized($0, home: home, isMain: true) }
        await reread()
    }

    /// Reads the states again for the selected account.
    public func reload() async {
        guard !isSwitching else { return }
        await reread()
    }

    private func reread() async {
        generation += 1
        let current = generation
        guard let copy, let main else {
            availability = .unknown
            return
        }
        let read = await Self.read(copy: copy, main: main)
        guard current == generation else { return }
        availability = read.availability
        items = read.items
        skills = read.skills
        staleItems = read.stale
    }

    /// Expands `~` with the window's home, and gives the main copy its default folder explicitly so the
    /// engine never falls back to the process's own home.
    nonisolated static func normalized(_ account: AccountCopy, home: URL, isMain: Bool = false) -> AccountCopy {
        var result = account
        if let dir = account.cliConfigDir, !dir.isEmpty {
            result.cliConfigDir = Paths.expandTilde(dir, home: home)
        } else if isMain {
            result.cliConfigDir = home.appendingPathComponent(".claude", isDirectory: true).path
        }
        return result
    }

    struct ReadResult: Sendable {
        var availability: Availability
        var items: [ShareRow]
        var skills: [ShareRow]
        var stale: [String]
    }

    @concurrent
    nonisolated static func read(copy: AccountCopy, main: AccountCopy) async -> ReadResult {
        if copy.isDefault { return ReadResult(availability: .defaultAccount, items: [], skills: [], stale: []) }
        guard let dir = copy.cliConfigDir, !dir.isEmpty else {
            return ReadResult(availability: .noCLIFolder, items: [], skills: [], stale: [])
        }
        let states = shareState(for: copy, main: main)
        if states.isEmpty { return ReadResult(availability: .sameAsMain, items: [], skills: [], stale: []) }
        let items = [ShareItem.projects, .claudeMD, .agents].map { ShareRow(item: $0, state: states[$0] ?? .absent) }
        let skills = states.compactMap { entry -> ShareRow? in
            guard case .skill = entry.key else { return nil }
            return ShareRow(item: entry.key, state: entry.value)
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let stale = staleTempItems(copy: copy).map(\.path)
        return ReadResult(availability: .ready, items: items, skills: skills, stale: stale)
    }

    // MARK: Switching

    /// Plans flipping `item` to shared or to its own copy and shows the plan for confirmation.
    public func requestSwitch(_ item: ShareItem, shared: Bool) async {
        guard let copy, let main, !isSwitching else { return }
        let current = generation
        isWorking = true
        let plan = await Self.plan(item, target: shared ? .shared : .fresh, copy: copy, main: main)
        isWorking = false
        guard current == generation else { return }
        largeSwitchAcknowledged = false
        message = nil
        pending = Self.describe(plan, account: copy.label, mainLabel: mainLabel)
    }

    @concurrent
    nonisolated static func plan(_ item: ShareItem, target: ShareState, copy: AccountCopy, main: AccountCopy) async -> SwitchPlan {
        planSwitch(item, to: target, copy: copy, main: main)
    }

    static func describe(_ plan: SwitchPlan, account: String, mainLabel: String) -> PendingSwitch {
        let name = ShareRow(item: plan.item, state: plan.from).title
        let size = ByteCountFormatter.string(fromByteCount: plan.bytes, countStyle: .file)
        let sizeText = plan.sizeIsApproximate ? "at least \(size)" : size
        let title = plan.target == .shared
            ? "Share \(name) with \(mainLabel)?"
            : "Give \(account) its own copy of \(name)?"
        let large = plan.bytes > largeSwitchBytes || plan.sizeIsApproximate
        let trash = plan.target == .shared && plan.from == .fresh ? plan.linkPath : nil
        return PendingSwitch(plan: plan, title: title, sizeText: sizeText, requiresExplicitConfirm: large, movesToTrash: trash)
    }

    public func cancelPending() {
        pending = nil
        largeSwitchAcknowledged = false
    }

    public var canConfirmPending: Bool {
        guard let pending, !isSwitching, !pending.isBlocked, !pending.hasNothingToDo else { return false }
        return !pending.requiresExplicitConfirm || largeSwitchAcknowledged
    }

    /// Called after a switch or a repair, so every page shows what is shared now.
    @ObservationIgnored public var afterChange: @MainActor () async -> Void = {}

    /// Runs the confirmed switch. The running state is checked right before applying.
    public func confirmPending() async {
        guard canConfirmPending, let pending, let copy else { return }
        let refused = await dependencies.writeGate.perform("Changing what \(copy.label) shares") {
            await runSwitch(pending, copy: copy)
        }
        if let refused {
            lastSwitch = nil
            message = refused
        }
    }

    /// True while any write (this one or another flow's) holds the app's write gate.
    public var isWriteGateHeld: Bool { dependencies.writeGate.isHeld }

    private func runSwitch(_ pending: PendingSwitch, copy: AccountCopy) async {
        let startedFor = accountId
        // `canConfirmPending` made sure a large switch was acknowledged; the click is the confirmation.
        let confirmed = true
        isSwitching = true
        message = nil
        let flag = CancelFlag()
        cancelFlag = flag
        let hook = beforeEachCopiedItem
        lastSwitch = nil
        let outcome = await Self.apply(
            pending.plan, copy: copy, confirmed: confirmed, context: dependencies.context,
            isCancelled: {
                hook?()
                return flag.isSet
            }
        )
        isSwitching = false
        self.pending = nil
        largeSwitchAcknowledged = false
        await afterChange()
        // The user may have moved to another account meanwhile; its section shows nothing of this switch.
        guard accountId == startedFor else { return }
        lastSwitch = outcome.undo
        message = outcome.message
        await reread()
    }

    /// Takes the last switch back: the account's own copy returns from the Trash, or the link returns in place of the
    /// copy. Checked again like the switch (the account must be closed). Returns what to tell the user.
    public func undoLastSwitch() async -> String {
        guard let undo = lastSwitch else { return "Nothing to undo." }
        let context = dependencies.context
        var result = (text: "", done: false)
        let refused = await dependencies.writeGate.perform("Undoing the change to what \(undo.copy.label) shares") {
            result = await Self.takeBack(undo, context: context)
        }
        if let refused { return refused }
        if result.done { lastSwitch = nil }
        await afterChange()
        await reread()
        return result.text
    }

    @concurrent
    nonisolated static func takeBack(_ undo: SwitchUndo, context: RunnerContext) async -> (text: String, done: Bool) {
        let fm = FileManager.default
        let plan = undo.plan
        let link = plan.linkPath
        let name = ShareRow(item: plan.item, state: plan.target).title
        if RunningCopies(lister: context.lister).isRunning(undo.copy) {
            return ("Quit \(undo.copy.label) first: Claude cannot be changed while it is open. Nothing was changed.", false)
        }
        if let folder = busyCLIFolder(plan, copy: undo.copy, context: context) {
            return ("Quit the Claude Code sessions using \(folder) first (or their state cannot be read). Nothing was changed.", false)
        }
        let current = try? fm.destinationOfSymbolicLink(atPath: link)
        switch undo.kind {
        case .putBackOwnCopy(let trashed):
            guard let destination = current else {
                return ("\(name) has changed since, so it was not undone.", false)
            }
            guard fm.fileExists(atPath: trashed.path) else {
                return ("The copy is no longer in the Trash, so it cannot be put back.", false)
            }
            do {
                try fm.removeItem(atPath: link)  // a symlink: removes the link only
                do {
                    try fm.moveItem(at: trashed, to: URL(fileURLWithPath: link))
                } catch {
                    try? fm.createSymbolicLink(atPath: link, withDestinationPath: destination)
                    return ("The copy could not be put back: \(error.localizedDescription) \(name) is still shared.", false)
                }
            } catch {
                return ("The link could not be removed: \(error.localizedDescription) Nothing was changed.", false)
            }
            return ("\(name) is this account's own copy again.", true)
        case .putBackLink(let destination):
            guard current == nil, fm.fileExists(atPath: link) else {
                return ("\(name) has changed since, so it was not undone.", false)
            }
            do {
                try context.remover(URL(fileURLWithPath: link))
            } catch {
                return ("The copy could not be moved to the Trash: \(error.localizedDescription) Nothing was changed.", false)
            }
            do {
                try fm.createSymbolicLink(atPath: link, withDestinationPath: destination)
            } catch {
                return ("The copy is in the Trash but the link could not be made again: \(error.localizedDescription)", false)
            }
            return ("\(name) is shared again.", true)
        }
    }

    /// Asks a running switch to stop; a fresh copy in progress is removed and the link left as it was.
    public func cancelSwitch() {
        cancelFlag.set()
    }

    /// Where the own copy went when the switch moved it to the Trash.
    private final class TrashNote: @unchecked Sendable {
        private let lock = NSLock()
        private var url: URL?
        func set(_ value: URL?) { lock.withLock { url = value } }
        var value: URL? { lock.withLock { url } }
    }

    @concurrent
    nonisolated static func apply(
        _ plan: SwitchPlan, copy: AccountCopy, confirmed: Bool, context: RunnerContext,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> (message: String, undo: SwitchUndo?) {
        // Fails closed: a listing that cannot be read counts as running.
        if RunningCopies(lister: context.lister).isRunning(copy) {
            return ("Quit \(copy.label) first: Claude cannot be changed while it is open. Nothing was changed.", nil)
        }
        if let folder = busyCLIFolder(plan, copy: copy, context: context) {
            return ("Quit the Claude Code sessions using \(folder) first (or their state cannot be read). Nothing was changed.", nil)
        }
        // What a link pointed at, read before it is replaced by a copy.
        let oldDestination = try? FileManager.default.destinationOfSymbolicLink(atPath: plan.linkPath)
        let note = TrashNote()
        do {
            try applySwitch(
                plan, running: false, confirm: confirmed,
                remover: { url in note.set(try context.removerLocating(url)) }, isCancelled: isCancelled
            )
            let name = ShareRow(item: plan.item, state: plan.target).title
            var undo: SwitchUndo?
            if plan.from == .fresh, plan.target == .shared, let trashed = note.value {
                undo = SwitchUndo(kind: .putBackOwnCopy(trashed: trashed), plan: plan, copy: copy)
            } else if plan.from == .shared, plan.target == .fresh, let oldDestination {
                undo = SwitchUndo(kind: .putBackLink(destination: oldDestination), plan: plan, copy: copy)
            }
            return (plan.target == .shared ? "\(name) is now shared." : "\(name) is now this account's own copy.", undo)
        } catch let error as ShareError {
            if error == .copyRunning {
                return ("Quit \(copy.label) first: Claude cannot be changed while it is open. Nothing was changed.", nil)
            }
            return (error.errorDescription ?? "The switch failed.", nil)
        } catch {
            return ("The switch failed: \(error.localizedDescription)", nil)
        }
    }

    /// The CLI folder a running Claude Code session uses that this switch would change: the account's own folder,
    /// and for a fresh copy also the main folder it copies from. Nil when none (fails closed).
    nonisolated static func busyCLIFolder(_ plan: SwitchPlan, copy: AccountCopy, context: RunnerContext) -> String? {
        let clis = RunningCLIs(lister: context.cliLister, home: context.home)
        var folders: [String] = []
        if !plan.copyFolder.isEmpty { folders.append(plan.copyFolder) }
        if let own = copy.cliConfigDir, !own.isEmpty, own != plan.copyFolder { folders.append(own) }
        if plan.target == .fresh, !plan.mainFolder.isEmpty { folders.append(plan.mainFolder) }
        return folders.first { clis.isRunning(configDir: $0) }
    }

    // MARK: Skills

    /// Links every skill of the main folder that is missing here and prunes dead links.
    public func linkAllSkills() async {
        guard let copy, let main, !isSwitching else { return }
        let refused = await dependencies.writeGate.perform("Linking skills for \(copy.label)") {
            await runLinkAllSkills(copy: copy, main: main)
        }
        if let refused {
            lastSwitch = nil
            message = refused
        }
    }

    private func runLinkAllSkills(copy: AccountCopy, main: AccountCopy) async {
        lastSwitch = nil
        let startedFor = accountId
        // Links are added and pruned in this folder, so nothing may be using it. Unknown counts as running.
        if let folder = copy.cliConfigDir, !folder.isEmpty,
           RunningCLIs(lister: dependencies.context.cliLister, home: dependencies.context.home).isRunning(configDir: folder) {
            message = "Quit the Claude Code sessions using \(folder) first (or their state cannot be read). Nothing was changed."
            return
        }
        // Sharing all skills also ends the "keeps its own skills" choice, so later ones are linked as they appear.
        if copy.keepsOwnSkills == true {
            do {
                try editAccount(id: copy.id, context: dependencies.context, now: dependencies.now()) { account, _ in
                    account.keepsOwnSkills = nil
                }
            } catch {
                message = error.localizedDescription
                return
            }
        }
        isWorking = true
        let result = await Self.repair(copy: copy, main: main)
        isWorking = false
        await afterChange()
        guard accountId == startedFor else { return }
        var text = "Linked \(result.linked), pruned \(result.pruned)."
        if !result.kept.isEmpty { text += " Left alone: " + result.kept.joined(separator: "; ") + "." }
        message = text
        await reread()
    }

    @concurrent
    nonisolated static func repair(copy: AccountCopy, main: AccountCopy) async -> SkillLinkRepair {
        repairSkillLinks(copy: copy, main: main)
    }
}

/// A flag set from the main actor and read by the copy running elsewhere.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
