import AppKit
import Foundation
import Observation
import ClaudeAccountsCore

/// Whether the welcome has been finished or skipped. It opens by itself only on a Mac with no account yet.
public enum OnboardingPreference {
    static let key = "onboardingDone"
    public static var isDone: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// The first run: what is on this Mac, the second account's name, what it shares, its sign-in, what to bring over,
/// and the settings worth choosing once. Accounts are made by `AddAccountModel` and filled by `SyncPanelModel`, so
/// this adds no way of writing of its own, apart from quitting the new account's window before conversations are
/// copied into it.
@MainActor
@Observable
public final class OnboardingModel {
    public enum Step: Int, CaseIterable, Sendable {
        case welcome, name, setUp, signIn, preferences, done
    }

    /// What is already on this Mac, read once and never written.
    public struct Found: Equatable, Sendable {
        public var email: String?
        public var plan: String?
        public var claudeInstalled = false
        public var conversations = 0
        public var hasInstructions = false
        public var skills = 0
        public var agents = 0
        /// Accounts already listed, so the words can say "another" instead of "a second".
        public var accounts = 0

        public init() {}
    }

    /// The command line change as it was shown before anything was created.
    public struct CommandPreview: Equatable, Sendable {
        public var name: String
        public var review: AliasReview
    }

    public enum SignIn: Equatable, Sendable {
        case notOpened
        case waiting
        /// `seen` is false when the person said so before the Code tab left anything to see.
        case signedIn(seen: Bool)
    }

    /// What can be copied into the new account now.
    public struct Bringable: Equatable, Sendable {
        public var conversations: Int
        public var pins: Int
    }

    public enum Bring: Equatable, Sendable {
        case idle
        case closing
        case copying
        case opening
        case done(conversations: Int, pins: Int)
        case failed(String)

        public var isRunning: Bool { self == .closing || self == .copying || self == .opening }
    }

    public private(set) var step: Step = .welcome
    public private(set) var found: Found?
    /// The account being added: its name, colour and, after Create, what happened.
    public private(set) var add: AddAccountModel

    public var shares = AccountShares.all
    /// Also add the `claudeN` command. Off when the shell file cannot be changed safely.
    public var wantsCommand = true
    public private(set) var command: CommandPreview?
    public private(set) var isCreating = false
    /// Why the current step could not go on.
    public private(set) var problem: String?

    /// The account this run created.
    public private(set) var accountId: String?
    public private(set) var accountLabel = ""
    public private(set) var accountColor: BadgeColor = .jade
    public private(set) var accountBadge = ""
    public private(set) var commandName = "claude2"
    public private(set) var commandAdded = false
    /// Why the command was wanted but not added.
    public private(set) var commandProblem: String?

    public private(set) var signIn: SignIn = .notOpened
    public private(set) var bringable: Bringable?
    public var bringPins = true
    public private(set) var bring: Bring = .idle

    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var watch: Task<Void, Never>?
    /// How many times the running state is looked at while waiting for a window to close.
    @ObservationIgnored private let closeChecks = 40

    public init(app: AppModel, dependencies: AppDependencies) {
        self.app = app
        self.dependencies = dependencies
        add = AddAccountModel(dependencies: dependencies)
        add.afterChange = { [weak app] in await app?.refreshAfterChange() }
    }

    // MARK: Reading

    public func load() async {
        await add.load()
        found = await Self.read(context: dependencies.context, installed: dependencies.desktop.installed(dependencies.claudeApp))
    }

    /// Looks again for the Claude app, which the person may have installed while this was open.
    public func checkClaude() {
        found?.claudeInstalled = dependencies.desktop.installed(dependencies.claudeApp)
    }

    @concurrent
    nonisolated static func read(context: RunnerContext, installed: Bool) async -> Found {
        let fm = FileManager.default
        var found = Found()
        found.claudeInstalled = installed
        let accounts = (try? readConfig(context.configURL))?.config?.accounts ?? []
        found.accounts = accounts.count
        let main = mainAccount(in: accounts, home: context.home) ?? AccountCopy(
            id: "main", label: "Main", badge: "M", isDefault: true,
            dataDir: context.home.appendingPathComponent("Library/Application Support/Claude").path,
            cliConfigDir: context.home.appendingPathComponent(".claude").path
        )
        let identity = readAccountIdentity(for: main, home: context.home)
        found.email = identity.email
        found.plan = identity.plan
        let folder = main.cliConfigDir ?? context.home.appendingPathComponent(".claude").path
        for project in (try? fm.contentsOfDirectory(atPath: folder + "/projects")) ?? [] {
            found.conversations += ((try? fm.contentsOfDirectory(atPath: folder + "/projects/" + project)) ?? [])
                .count { $0.hasSuffix(".jsonl") }
        }
        found.hasInstructions = fm.fileExists(atPath: folder + "/CLAUDE.md")
        found.skills = AddAccountModel.skillNames(in: folder).count
        found.agents = ((try? fm.contentsOfDirectory(atPath: folder + "/agents")) ?? []).count { $0.hasSuffix(".md") }
        return found
    }

    // MARK: Steps

    public var nameProblem: String? { add.validationMessage }

    public func begin() {
        guard step == .welcome, found?.claudeInstalled == true else { return }
        step = .name
    }

    public func back() {
        problem = nil
        switch step {
        case .name: step = .welcome
        case .setUp where !isCreating: step = .name
        default: break
        }
    }

    /// From the name to what gets set up: works out the command line change, writing nothing.
    public func confirmName() async {
        guard step == .name, nameProblem == nil else { return }
        problem = nil
        let outcome = await AddAccountModel.makePlan(
            label: add.label, badge: add.badge, color: add.color, context: dependencies.context,
            applications: dependencies.launcherLocator.applicationsFolder, zshrc: dependencies.zshrc,
            enginePath: dependencies.enginePath, configBackupDir: dependencies.configBackupDir
        )
        switch outcome {
        case .failure(let refused):
            problem = refused.reason
        case .success(let plan):
            let review = await AddAccountModel.review(plan, zshrc: dependencies.zshrc, home: dependencies.context.home)
            command = CommandPreview(name: plan.aliasName, review: review)
            commandName = plan.aliasName
            accountLabel = plan.account.label
            accountBadge = plan.account.badge
            accountColor = BadgeColor.resolve(for: plan.account)
            wantsCommand = review.problem == nil && review.conflicts.isEmpty
            step = .setUp
        }
    }

    public var writeBusyReason: String? { isCreating ? nil : dependencies.writeGate.busyReason }

    /// Creates the account and, when asked and the shell file is as it was shown, adds its command.
    public func create() async {
        guard step == .setUp, !isCreating, writeBusyReason == nil else { return }
        isCreating = true
        problem = nil
        defer { isCreating = false }
        add.shares = shares
        await add.showPreview()
        guard add.step == .preview else {
            problem = add.refusal ?? "The account could not be prepared."
            return
        }
        await add.create()
        guard add.step == .aliasReview, let id = add.createdAccountId else {
            problem = add.error ?? add.refusal ?? add.notice ?? "The account was not created."
            if !add.rollbackNotes.isEmpty { problem = ([problem ?? ""] + add.rollbackNotes).joined(separator: " ") }
            startOver()
            return
        }
        accountId = id
        await addCommand()
        step = .signIn
    }

    /// The command is written only when the change is exactly the one that was on screen.
    private func addCommand() async {
        commandProblem = nil
        commandAdded = false
        guard wantsCommand, let shown = command?.review, shown.problem == nil, let now = add.aliasReview else {
            add.skipAlias()
            return
        }
        guard now.change == shown.change, now.problem == nil else {
            commandProblem = "The shell file changed while the account was being made, so the command was not added."
            add.skipAlias()
            return
        }
        await add.applyAlias()
        commandAdded = add.aliasApplied == true
        if !commandAdded {
            commandProblem = add.aliasError ?? add.notice ?? "The command was not added."
            add.skipAlias()
        }
    }

    /// A failed run leaves the flow model at its end; a fresh one keeps the name and colour.
    private func startOver() {
        let fresh = AddAccountModel(dependencies: dependencies)
        fresh.afterChange = add.afterChange
        fresh.color = add.color
        fresh.colorChosen = true
        fresh.label = add.label
        add = fresh
        Task { await fresh.load() }
    }

    // MARK: Sign in

    private var account: AccountCopy? {
        guard let accountId else { return nil }
        return app?.account(id: accountId)
    }

    public func openAccount() {
        guard let account, let app else { return }
        problem = app.openKey(for: account).disabledReason
        guard problem == nil else { return }
        app.open(accountId: account.id)
        guard case .signedIn = signIn else {
            signIn = .waiting
            startWatching()
            return
        }
    }

    /// Looks for the new account's sessions folder, which is what the rest of the app takes as signed in.
    private func startWatching() {
        watch?.cancel()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if await self.lookForSignIn() { return }
                do { try await self.dependencies.sleep(.seconds(2)) } catch { return }
            }
        }
    }

    /// True once there is something to see.
    @discardableResult
    func lookForSignIn() async -> Bool {
        guard let account, resolveSessionsDir(for: account, home: dependencies.context.home) != nil else { return false }
        signIn = .signedIn(seen: true)
        await countBringable()
        return true
    }

    public func confirmSignedIn() async {
        if await lookForSignIn() { return }
        signIn = .signedIn(seen: false)
        startWatching()
    }

    /// What a sync into the new account would copy.
    func countBringable() async {
        guard let account, let app else { return }
        let plan = await SyncPanelModel.computePlan(
            destination: account, accounts: app.accounts, context: dependencies.context, layout: true
        )
        bringable = Bringable(
            conversations: plan.sources.reduce(0) { $0 + $1.adds },
            pins: plan.sources.reduce(0) { $0 + ($1.layout?.pinsCopied ?? 0) }
        )
    }

    public var canBring: Bool { (bringable?.conversations ?? 0) > 0 && !bring.isRunning }

    /// Closes the new account's window, copies the conversations (and pins when ticked) in one backup, and opens it
    /// again. Nothing is written while the window is open or when that cannot be told.
    public func bringOver() async {
        guard canBring, let account, let app else { return }
        watch?.cancel()
        bring = .closing
        guard await close(account) else {
            bring = .failed("\(account.label) is still open. Quit it yourself, then try again.")
            return
        }
        bring = .copying
        let panel = SyncPanelModel(dependencies: dependencies)
        await panel.show(destination: account.id, accounts: app.accounts)
        await panel.setIncludeLayout(bringPins)
        let shown = panel.plan
        guard await panel.syncNow(), let result = panel.result else {
            bring = .failed(panel.notice ?? panel.syncDisabledReason ?? "Nothing was copied.")
            app.open(accountId: account.id)
            return
        }
        await app.refreshAfterChange()
        bring = .opening
        app.open(accountId: account.id)
        if result.failed > 0 || !result.problems.isEmpty {
            bring = .failed(result.problems.first ?? "\(result.failed) could not be copied.")
            return
        }
        bring = .done(
            conversations: shown?.sources.reduce(0) { $0 + $1.adds } ?? result.written,
            pins: bringPins ? shown?.sources.reduce(0) { $0 + ($1.layout?.pinsCopied ?? 0) } ?? 0 : 0
        )
    }

    /// A normal quit, never a forced one. True once the account's window is known to be closed.
    private func close(_ account: AccountCopy) async -> Bool {
        let lister = dependencies.context.lister
        for check in 0..<closeChecks {
            switch await Self.window(of: account, lister: lister) {
            case .closed: return true
            case .unknown: return false
            case .open(let pid):
                if check == 0, !dependencies.quitApplication(pid) { return false }
            }
            do { try await dependencies.sleep(.milliseconds(500)) } catch { return false }
        }
        return false
    }

    private enum Window: Sendable {
        case closed
        case open(Int32)
        case unknown
    }

    @concurrent
    nonisolated private static func window(of account: AccountCopy, lister: ProcessLister) async -> Window {
        let running = RunningCopies(lister: lister)
        do {
            guard let pid = try running.pids(of: account).first else { return .closed }
            return .open(pid)
        } catch {
            return .unknown
        }
    }

    public func continueFromSignIn() {
        guard step == .signIn, !bring.isRunning else { return }
        watch?.cancel()
        step = .preferences
    }

    public func finishPreferences() {
        guard step == .preferences else { return }
        step = .done
    }

    /// Ends the welcome, wherever it got to. An account already created stays.
    public func close() {
        watch?.cancel()
        OnboardingPreference.isDone = true
    }
}
