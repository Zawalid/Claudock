import Foundation
import Observation
import ClaudeAccountsCore

/// What a new account's command takes from the main account. The desktop app is not affected: its Code tab reads the
/// main folder whatever is chosen here.
public struct AccountShares: Equatable, Sendable {
    public var conversations: Bool
    public var instructions: Bool
    public var skills: Bool
    public var agents: Bool

    public init(conversations: Bool = true, instructions: Bool = true, skills: Bool = true, agents: Bool = true) {
        self.conversations = conversations
        self.instructions = instructions
        self.skills = skills
        self.agents = agents
    }

    public static let all = AccountShares()
    public static let nothing = AccountShares(conversations: false, instructions: false, skills: false, agents: false)

    /// The whole items to link, skills aside.
    var items: [ShareItem] {
        (conversations ? [ShareItem.projects] : []) + (instructions ? [.claudeMD] : []) + (agents ? [.agents] : [])
    }
}

/// Everything adding an account would create, worked out without writing anything.
public struct AddAccountPlan: Equatable, Sendable {
    /// The config entry that would be added.
    public var account: AccountCopy
    /// The slot number: `.claude-account<N>` and `claude<N>`.
    public var number: Int
    public var aliasName: String
    /// The account's CLI folder, created with links into the main one.
    public var cliFolder: String
    /// The desktop data folder. Not created here: Claude makes it the first time the copy opens.
    public var dataFolder: String
    /// `~/Applications/Claude – <Label>.app`.
    public var launcherPath: String
    /// Items of the main CLI folder that would be linked, such as `projects` and `skills/review`.
    public var sharedItems: [String]
    /// What was chosen to share.
    public var shares: AccountShares
    /// The main CLI folder the links point into.
    public var mainCLIFolder: String
    /// The new entry as it would be written into `config.json`.
    public var configEntry: String
    public var configPath: String
    /// With no default account configured yet, the normal Claude copy is added to the config first.
    public var defaultEntry: AccountCopy?
    /// The change to the managed alias block, applied only after a second confirmation.
    public var aliasDiff: [DiffLine]
    /// Why the alias block cannot be changed, if it cannot.
    public var aliasProblem: String?
    public var zshrcPath: String
    /// Alias names the new block would define that the shell file already defines outside the block.
    public var aliasConflicts: [String]
    /// Where `config.json` is copied before Create rewrites it.
    public var configBackupDir: String
    /// The engine path the aliases call.
    var enginePath: String
    /// `config.json` as it was read for this plan (nil: no file); a different file at Create means the plan is stale.
    var baseConfig: Data?
    /// The full config that Create writes.
    var newConfig: AppConfig
}

/// The second confirmation: the alias block change in the shell file.
public struct AliasReview: Equatable, Sendable {
    public var diff: [DiffLine]
    /// Why the block cannot be written (damaged markers, unreadable file). Only Skip is offered then.
    public var problem: String?
    public var zshrcPath: String
    /// The new account's alias line, for copying by hand when the step is skipped.
    public var aliasLine: String?
    var change: AliasChange

    /// Names the new block would define that the file already defines outside the block.
    public var conflicts: [String] { change.conflicts }

    public var hasChange: Bool { change.changes }
}

/// The add-account sheet: name and badge, a preview of everything that would be created, Create, then the alias
/// change shown for a second confirmation, then the sign-in instruction.
///
/// Nothing is written before Create. Engine work runs off the main actor. A failure while creating puts back
/// only what this run created (the config as it was, the new CLI folder and launcher through the remover).
@MainActor
@Observable
public final class AddAccountModel {
    public enum Step: Equatable, Sendable {
        case form
        case preview
        case creating
        case aliasReview
        case applyingAlias
        case done
        case failed
        case cancelled
    }

    public var label: String = "" {
        didSet {
            refusal = nil
            applyDefaultBadge()
        }
    }

    /// The colour of the new account: the first of the four non-main colours no account has yet, until chosen.
    public var color: BadgeColor = .jade

    /// What the new account's command takes from the main account; everything unless changed before the preview.
    public var shares = AccountShares.all

    public var badge: String = "" {
        didSet {
            if !settingDefaultBadge { badgeEdited = true }
            refusal = nil
        }
    }

    public private(set) var step: Step = .form
    /// The next free slot, read by `load()`.
    public private(set) var number = 2
    public private(set) var plan: AddAccountPlan?
    /// Why the preview or Create was refused (a name taken on disk, an unreadable config).
    public private(set) var refusal: String?
    /// A short note, such as "the account list changed; review again".
    public private(set) var notice: String?
    public private(set) var isPlanning = false
    public private(set) var aliasReview: AliasReview?
    /// Why applying the alias change failed; the step stays open so it can be skipped.
    public private(set) var aliasError: String?
    /// True when the alias was written, false when skipped, nil before.
    public private(set) var aliasApplied: Bool?
    /// What Create did, in order.
    public private(set) var log: [String] = []
    public private(set) var error: String?
    /// What was put back after a failure.
    public private(set) var rollbackNotes: [String] = []
    /// The id of the account Create added.
    public private(set) var createdAccountId: String?

    /// Called after something was written (the account was created, or the alias applied).
    @ObservationIgnored public var afterChange: (@MainActor () async -> Void)?

    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private var existingLabels: [String] = []
    @ObservationIgnored private var badgeEdited = false
    /// The person picked a colour, so loading does not replace it.
    @ObservationIgnored public var colorChosen = false
    @ObservationIgnored private var settingDefaultBadge = false
    @ObservationIgnored private var generation = 0

    public init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        applyDefaultBadge()
    }

    public var isBusy: Bool { isPlanning || step == .creating || step == .applyingAlias }

    /// Why Create and the alias step must wait: another flow is writing. Nil when nothing else holds the gate.
    public var writeBusyReason: String? {
        step == .creating || step == .applyingAlias ? nil : dependencies.writeGate.busyReason
    }

    /// "Open <Label>, sign in once, then come back and sync."
    public var finishText: String {
        "Open \(plan?.account.label ?? label), sign in once, then come back and sync."
    }

    /// The alias line to copy by hand after skipping the shell file step.
    public var aliasText: String? { aliasReview?.aliasLine }

    // MARK: Form

    /// Reads the account list and the next free slot.
    public func load() async {
        let read = await Self.readExisting(context: dependencies.context, zshrc: dependencies.zshrc)
        existingLabels = read.labels
        number = read.number
        if !colorChosen, let free = [BadgeColor.jade, .violet, .rose, .graphite].first(where: { !read.usedColors.contains($0) }) {
            color = free
        }
        if let problem = read.problem { refusal = problem }
        applyDefaultBadge()
    }

    struct Existing: Sendable {
        var labels: [String]
        var number: Int
        var problem: String?
        var usedColors: [BadgeColor] = []
    }

    @concurrent
    nonisolated static func readExisting(context: RunnerContext, zshrc: URL) async -> Existing {
        do {
            let config = try readConfig(context.configURL).config
            let accounts = config?.accounts ?? []
            let number = nextFreeNumber(accounts: accounts, home: context.home, shellNames: ShellFile.read(zshrc).outsideNames)
            return Existing(labels: accounts.map(\.label), number: number, usedColors: accounts.map { BadgeColor.resolve(for: $0) })
        } catch {
            return Existing(labels: [], number: 2, problem: error.localizedDescription)
        }
    }

    /// Why the name or badge cannot be used, or nil when both are fine. Disk collisions are found by the preview.
    public var validationMessage: String? {
        guard let clean = try? LauncherNaming.sanitizedLabel(label) else {
            return "Enter a name for the account."
        }
        if existingLabels.contains(where: { $0.lowercased() == clean.lowercased() }) {
            return "An account called \(clean) already exists."
        }
        if !Self.isValidBadge(badge) {
            return "The badge is 1 to 3 letters or digits."
        }
        return nil
    }

    /// 1 to 3 ASCII letters or digits, the rule of the old `claude-desktop-add-account` script.
    static func isValidBadge(_ badge: String) -> Bool {
        (1...3).contains(badge.count) && badge.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
    }

    /// The first letter of each word (up to 3, letters and digits only), or the slot number.
    static func defaultBadge(label: String, number: Int) -> String {
        let initials = label.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" })
            .compactMap { word in word.unicodeScalars.first { $0.isASCII && CharacterSet.alphanumerics.contains($0) } }
            .prefix(3)
            .map { String($0).uppercased() }
            .joined()
        return initials.isEmpty ? String(number) : initials
    }

    private func applyDefaultBadge() {
        guard !badgeEdited else { return }
        settingDefaultBadge = true
        badge = Self.defaultBadge(label: label, number: number)
        settingDefaultBadge = false
    }

    // MARK: Preview

    /// Works out everything Create would make and shows it. Writes nothing.
    public func showPreview() async {
        guard step == .form, !isBusy, validationMessage == nil else { return }
        generation += 1
        let current = generation
        isPlanning = true
        notice = nil
        let outcome = await Self.makePlan(
            label: label, badge: badge, color: color, context: dependencies.context,
            applications: dependencies.launcherLocator.applicationsFolder,
            zshrc: dependencies.zshrc, enginePath: dependencies.enginePath, configBackupDir: dependencies.configBackupDir,
            shares: shares
        )
        isPlanning = false
        guard current == generation, step == .form else { return }
        switch outcome {
        case .success(let plan):
            self.plan = plan
            number = plan.number
            step = .preview
        case .failure(let refused):
            refusal = refused.reason
        }
    }

    public func back() {
        guard step == .preview else { return }
        generation += 1
        step = .form
        plan = nil
    }

    /// Closes the flow before Create; nothing was written.
    public func cancel() {
        guard step == .form || step == .preview else { return }
        generation += 1
        step = .cancelled
        plan = nil
    }

    struct Refused: Error, Equatable {
        var reason: String
    }

    @concurrent
    nonisolated static func makePlan(
        label rawLabel: String, badge: String, color: BadgeColor? = nil, context: RunnerContext, applications: URL, zshrc: URL,
        enginePath: String, configBackupDir: URL, shares: AccountShares = .all
    ) async -> Result<AddAccountPlan, Refused> {
        do {
            return .success(try plan(
                label: rawLabel, badge: badge, color: color, context: context, applications: applications, zshrc: zshrc,
                enginePath: enginePath, configBackupDir: configBackupDir, shares: shares
            ))
        } catch let refused as Refused {
            return .failure(refused)
        } catch {
            return .failure(Refused(reason: error.localizedDescription))
        }
    }

    nonisolated static func plan(
        label rawLabel: String, badge: String, color: BadgeColor? = nil, context: RunnerContext, applications: URL, zshrc: URL,
        enginePath: String, configBackupDir: URL, shares: AccountShares = .all
    ) throws -> AddAccountPlan {
        let fm = FileManager.default
        let home = context.home
        let label = try LauncherNaming.sanitizedLabel(rawLabel)
        let read = try readConfig(context.configURL)
        let base = read.config ?? AppConfig(accounts: [])
        let accounts = base.accounts
        if accounts.contains(where: { $0.label.lowercased() == label.lowercased() }) {
            throw Refused(reason: "An account called \(label) already exists.")
        }

        var defaultEntry: AccountCopy?
        if !accounts.contains(where: \.isDefault) {
            defaultEntry = AccountCopy(
                id: uniqueId("main", among: accounts), label: "Main", badge: "M", isDefault: true,
                dataDir: home.appendingPathComponent("Library/Application Support/Claude", isDirectory: true).path
            )
        }
        let everyone = (defaultEntry.map { [$0] } ?? []) + accounts
        let number = nextFreeNumber(accounts: everyone, home: home, shellNames: ShellFile.read(zshrc).outsideNames)
        let cliFolder = home.appendingPathComponent(".claude-account\(number)", isDirectory: true)
        let dataFolder = home.appendingPathComponent("Library/Application Support/Claude-\(label)", isDirectory: true)
        let launcher = applications.appendingPathComponent(try LauncherNaming.bundleName(label: label), isDirectory: true)

        try refuseExisting(launcher: launcher, dataFolder: dataFolder, cliFolder: cliFolder)
        let canonicalData = canonical(dataFolder.path)
        if let owner = everyone.first(where: { canonical(Paths.expandTilde($0.dataDir, home: home)) == canonicalData }) {
            throw Refused(reason: "\(owner.label) already uses \(dataFolder.path).")
        }

        let account = AccountCopy(
            id: uniqueId(slug(label), among: everyone), label: label, badge: badge, isDefault: false,
            dataDir: dataFolder.path, cliConfigDir: cliFolder.path, color: color?.rawValue,
            keepsOwnSkills: shares.skills ? nil : true
        )
        let main = mainAccount(in: everyone, home: home)
        let mainFolder = main.flatMap(\.cliConfigDir) ?? home.appendingPathComponent(".claude").path
        var shared = shares.items.map(\.relativePath).filter { fm.fileExists(atPath: mainFolder + "/" + $0) }
        if shares.skills { shared += skillNames(in: mainFolder).map { "skills/\($0)" } }

        let newConfig = AppConfig(accounts: everyone + [account], enginePath: base.enginePath)
        // A recorded engine that is gone (the app moved) is not written into new aliases.
        let engine = usableEnginePath(configured: base.enginePath, home: home) ?? enginePath
        let alias = AliasChange.compute(accounts: newConfig.accounts, enginePath: engine, zshrc: zshrc, home: home)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let entry = String(decoding: try encoder.encode(account), as: UTF8.self)

        return AddAccountPlan(
            account: account, number: number, aliasName: aliasName(for: account) ?? "claude\(number)",
            cliFolder: cliFolder.path, dataFolder: dataFolder.path, launcherPath: launcher.path,
            sharedItems: shared, shares: shares, mainCLIFolder: mainFolder, configEntry: entry, configPath: context.configURL.path,
            defaultEntry: defaultEntry, aliasDiff: alias.diff, aliasProblem: alias.problem, zshrcPath: zshrc.path,
            aliasConflicts: alias.conflicts, configBackupDir: configBackupDir.path, enginePath: engine, baseConfig: read.data, newConfig: newConfig
        )
    }

    /// The skills of a command line folder that can be linked, in name order.
    nonisolated static func skillNames(in folder: String) -> [String] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: folder + "/skills")) ?? [])
            .filter { !$0.hasPrefix(".") && $0 != "synced" && fm.fileExists(atPath: folder + "/skills/" + $0) }
            .sorted()
    }

    /// Never creates an account over something already on disk.
    nonisolated static func refuseExisting(launcher: URL, dataFolder: URL, cliFolder: URL) throws {
        if exists(launcher) {
            throw Refused(reason: "\(launcher.path) already exists. Pick another name, or remove that app first.")
        }
        if exists(dataFolder) {
            throw Refused(reason: "\(dataFolder.path) already exists, so it may hold another copy's data. Pick another name.")
        }
        if exists(cliFolder) {
            throw Refused(reason: "\(cliFolder.path) already exists. Review again to pick the next free folder.")
        }
    }

    // MARK: Undo

    /// The account was just made and can be taken back: removed again with what this run created, as long as nothing
    /// has used it since.
    public var canUndo: Bool { createdAccountId != nil && !wasUndone && (step == .done || step == .aliasReview) }
    @ObservationIgnored private var wasUndone = false

    /// Takes the new account back through the removal: its entry, its command if it was added, its launcher and its new CLI
    /// folder (only links) go. It refuses when the account has been used since (its Claude data folder exists, or its CLI
    /// folder holds anything of its own) or is open. Returns what to tell the user.
    public func undoCreate() async -> String {
        guard canUndo, let id = createdAccountId, let label = plan?.account.label else { return "Nothing to undo." }
        let removal = RemoveAccountModel(dependencies: dependencies, accountId: id)
        await removal.load()
        guard let removalPlan = removal.plan else { return "\(label) could not be checked, so it was not taken back." }
        if let refusal = removalPlan.refusal { return refusal }
        if removalPlan.dataFolder != nil || removalPlan.cliFolder.map(Self.holdsMoreThanLinks) ?? false {
            return "\(label) has been used since it was added, so it was not taken back. Remove it from its page instead."
        }
        removal.alsoTrashData = true
        removal.updateShellFile = aliasApplied == true
        await removal.removeAccount()
        guard removal.isFinished else { return removal.error ?? "\(label) could not be taken back." }
        wasUndone = true
        await afterChange?()
        return "Took back \(label). Its launcher and folder are in the Trash." + (removal.error.map { " \($0)" } ?? "")
    }

    /// What the account's CLI folder holds is more than the links this app made: anything that is not a link, except a
    /// `skills` folder that holds only links.
    nonisolated static func holdsMoreThanLinks(_ folder: String) -> Bool {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] {
            let path = folder + "/" + name
            if isLink(URL(fileURLWithPath: path)) { continue }
            guard name == "skills", isDirectory(URL(fileURLWithPath: path)) else { return true }
            for entry in (try? fm.contentsOfDirectory(atPath: path)) ?? [] where !isLink(URL(fileURLWithPath: path + "/" + entry)) {
                return true
            }
        }
        return false
    }

    // MARK: Create

    /// Saves the config entry, creates the CLI folder with its links and builds the launcher, then shows the alias
    /// change for a second confirmation. A failure puts back what this run created.
    public func create() async {
        guard step == .preview, let plan else { return }
        let refused = await dependencies.writeGate.perform("Adding \(plan.account.label)") {
            await runCreate(plan)
        }
        if let refused { refusal = refused }
    }

    private func runCreate(_ plan: AddAccountPlan) async {
        step = .creating
        error = nil
        rollbackNotes = []
        log = []
        let outcome = await Self.performCreate(
            plan, context: dependencies.context, builder: dependencies.launcherBuilder,
            applications: dependencies.launcherLocator.applicationsFolder, now: dependencies.now()
        )
        log = outcome.log
        switch outcome.result {
        case .stale:
            step = .form
            self.plan = nil
            notice = "The account list changed since the preview. Review it again."
            await showPreview()
            return
        case .failed(let message):
            error = message
            rollbackNotes = outcome.rollback
            step = .failed
            if outcome.wroteSomething { await afterChange?() }
            return
        case .created:
            createdAccountId = plan.account.id
        }
        await afterChange?()
        aliasReview = await Self.review(plan, zshrc: dependencies.zshrc, home: dependencies.context.home)
        step = .aliasReview
    }

    struct CreateOutcome: Sendable {
        enum Result: Sendable {
            case created
            case stale
            case failed(String)
        }

        var result: Result
        var log: [String] = []
        var rollback: [String] = []
        /// Something stayed written after a failure (a rollback step failed too).
        var wroteSomething = false
    }

    @concurrent
    nonisolated static func performCreate(
        _ plan: AddAccountPlan, context: RunnerContext, builder: LauncherBuilding, applications: URL, now: Date
    ) async -> CreateOutcome {
        let fm = FileManager.default
        var outcome = CreateOutcome(result: .created)
        // The file must be exactly what the preview read.
        do {
            guard try readConfig(context.configURL).data == plan.baseConfig else {
                return CreateOutcome(result: .stale)
            }
        } catch {
            return CreateOutcome(result: .failed(error.localizedDescription))
        }

        let cliFolder = URL(fileURLWithPath: plan.cliFolder, isDirectory: true)
        let launcher = URL(fileURLWithPath: plan.launcherPath, isDirectory: true)
        do {
            try refuseExisting(launcher: launcher, dataFolder: URL(fileURLWithPath: plan.dataFolder), cliFolder: cliFolder)
        } catch let refused as Refused {
            return CreateOutcome(result: .failed(refused.reason))
        } catch {
            return CreateOutcome(result: .failed(error.localizedDescription))
        }

        // The list as it is now is copied aside first; without that copy nothing is written.
        do {
            if let copy = try backUpConfig(context.configURL, into: URL(fileURLWithPath: plan.configBackupDir), now: now) {
                outcome.log.append("Backed up \(context.configURL.lastPathComponent) to \(copy.path)")
            }
        } catch {
            return CreateOutcome(result: .failed(error.localizedDescription))
        }

        var wroteConfig = false
        var madeFolder = false
        var builtLauncher: URL?
        do {
            try saveConfig(plan.newConfig, to: context.configURL)
            wroteConfig = true
            outcome.log.append("Added \(plan.account.label) to \(context.configURL.path)")

            try fm.createDirectory(at: cliFolder, withIntermediateDirectories: false)
            madeFolder = true
            outcome.log.append("Created \(cliFolder.path)")
            outcome.log += try linkSharedItems(plan, context: context)

            builtLauncher = try builder.build(plan.account, applications)
            outcome.log.append("Built \(builtLauncher?.path ?? launcher.path)")
            return outcome
        } catch {
            outcome.result = .failed(error.localizedDescription)
        }

        // Undo only what this run made, newest first. A builder that failed part way may have left a bundle; it
        // was not there before (`refuseExisting`), so it is this run's when its Info.plist names this account.
        if builtLauncher == nil, case .ours(let partial) = RemoveAccountModel.ownLauncher(of: plan.account, in: applications) {
            builtLauncher = partial
        }
        if let builtLauncher {
            do {
                try context.remover(builtLauncher)
                outcome.rollback.append("Moved the new launcher to the Trash.")
            } catch {
                outcome.rollback.append("Could not move \(builtLauncher.path) to the Trash: \(error.localizedDescription)")
                outcome.wroteSomething = true
            }
        }
        if madeFolder {
            do {
                try context.remover(cliFolder)
                outcome.rollback.append("Moved the new CLI folder \(cliFolder.path) to the Trash.")
            } catch {
                outcome.rollback.append("Could not move \(cliFolder.path) to the Trash: \(error.localizedDescription)")
                outcome.wroteSomething = true
            }
        }
        if wroteConfig {
            do {
                if let base = plan.baseConfig {
                    try base.write(to: context.configURL, options: .atomic)
                } else {
                    try context.remover(context.configURL)
                }
                outcome.rollback.append("Put \(context.configURL.lastPathComponent) back as it was.")
            } catch {
                outcome.rollback.append("Could not put \(context.configURL.path) back: \(error.localizedDescription)")
                outcome.wroteSomething = true
            }
        }
        return outcome
    }

    /// Links what was chosen from the main CLI folder into the new one: `projects`, `CLAUDE.md`, `agents`, each skill.
    nonisolated static func linkSharedItems(_ plan: AddAccountPlan, context: RunnerContext) throws -> [String] {
        var log: [String] = []
        let main = AccountCopy(
            id: "main-cli", label: "Main", badge: "M", isDefault: true, dataDir: "/nonexistent",
            cliConfigDir: plan.mainCLIFolder
        )
        for item in plan.shares.items {
            let switchPlan = planSwitch(item, to: .shared, copy: plan.account, main: main)
            if let reason = switchPlan.blockedReason {
                log.append("Skipped \(item.relativePath): \(reason)")
                continue
            }
            // The folder was created by this run a moment ago, so no Claude CLI can be using it.
            try applySwitch(switchPlan, running: false, confirm: true, remover: context.remover)
            log.append("Linked \(item.relativePath)")
        }
        guard plan.shares.skills else { return log }
        let skills = repairSkillLinks(copy: plan.account, main: main)
        log.append("Linked \(counted(skills.linked, "skill"))")
        log += skills.kept.map { "Left alone: \($0)" }
        return log
    }

    @concurrent
    nonisolated static func review(_ plan: AddAccountPlan, zshrc: URL, home: URL) async -> AliasReview {
        let change = AliasChange.compute(accounts: plan.newConfig.accounts, enginePath: plan.enginePath, zshrc: zshrc, home: home)
        let line = change.proposed.first { $0.hasPrefix("alias \(plan.aliasName)=") }
        return AliasReview(diff: change.diff, problem: change.problem, zshrcPath: zshrc.path, aliasLine: line, change: change)
    }

    // MARK: Alias

    /// Writes the alias block shown in the review. When the file changed since it was shown, the new change is
    /// shown instead and nothing is written. The file is backed up first by `applyAliasBlock`.
    public func applyAlias() async {
        guard step == .aliasReview, let plan, let shown = aliasReview, shown.problem == nil else { return }
        let refused = await dependencies.writeGate.perform("Updating the shell file") {
            await runApplyAlias(plan, shown: shown)
        }
        if let refused { aliasError = refused }
    }

    private func runApplyAlias(_ plan: AddAccountPlan, shown: AliasReview) async {
        step = .applyingAlias
        aliasError = nil
        let zshrc = dependencies.zshrc
        let home = dependencies.context.home
        let backupDir = dependencies.zshrcBackupDir
        let fresh = await Self.review(plan, zshrc: zshrc, home: home)
        guard fresh.change == shown.change else {
            aliasReview = fresh
            notice = "The shell file changed since the change was shown. Review it again."
            step = .aliasReview
            return
        }
        let failure = await Self.writeAlias(plan, zshrc: zshrc, backupDir: backupDir, home: home)
        if let failure {
            aliasError = failure
            step = .aliasReview
            return
        }
        aliasApplied = true
        step = .done
    }

    @concurrent
    nonisolated static func writeAlias(_ plan: AddAccountPlan, zshrc: URL, backupDir: URL, home: URL) async -> String? {
        do {
            try applyAliasBlock(
                accounts: plan.newConfig.accounts, enginePath: plan.enginePath, zshrc: zshrc, backupDir: backupDir, home: home
            )
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Leaves the shell file alone; the alias line is shown to copy by hand.
    public func skipAlias() {
        guard step == .aliasReview else { return }
        aliasApplied = false
        step = .done
    }
}

// MARK: - Helpers

/// `config.json` as bytes and decoded, or nils when there is no file. A file that cannot be read or decoded throws.
func readConfig(_ url: URL) throws -> (data: Data?, config: AppConfig?) {
    guard FileManager.default.fileExists(atPath: url.path) else { return (nil, nil) }
    let data = try Data(contentsOf: url)
    return (data, try JSONDecoder().decode(AppConfig.self, from: data))
}

/// The smallest N from 2 whose alias `claude<N>` and folder `~/.claude-account<N>` are both free. `shellNames`
/// are the aliases and functions the shell file defines outside the managed block; those names are taken too.
func nextFreeNumber(accounts: [AccountCopy], home: URL, shellNames: Set<String> = []) -> Int {
    let aliases = Set(accounts.compactMap(aliasName(for:))).union(shellNames)
    let folders = Set(accounts.compactMap { $0.cliConfigDir.map { canonical(Paths.expandTilde($0, home: home)) } })
    var number = 2
    while true {
        let folder = home.appendingPathComponent(".claude-account\(number)")
        if !aliases.contains("claude\(number)"), !folders.contains(canonical(folder.path)), !exists(folder) {
            return number
        }
        number += 1
    }
}

/// Lowercase letters and digits, other runs turned into one `-`.
func slug(_ label: String) -> String {
    var result = ""
    for scalar in label.lowercased().unicodeScalars {
        if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
            result.unicodeScalars.append(scalar)
        } else if !result.isEmpty, !result.hasSuffix("-") {
            result += "-"
        }
    }
    while result.hasSuffix("-") { result.removeLast() }
    return result.isEmpty ? "account" : result
}

/// `base`, or `base-2`, `base-3`, ... when an account already has that id (ignoring case).
func uniqueId(_ base: String, among accounts: [AccountCopy]) -> String {
    let taken = Set(accounts.map { $0.id.lowercased() })
    if !taken.contains(base.lowercased()) { return base }
    var n = 2
    while taken.contains("\(base)-\(n)".lowercased()) { n += 1 }
    return "\(base)-\(n)"
}

/// The default account with its CLI folder spelled out (`~/.claude` when it names none).
func mainAccount(in accounts: [AccountCopy], home: URL) -> AccountCopy? {
    guard var main = accounts.first(where: \.isDefault) else { return nil }
    if let dir = main.cliConfigDir, !dir.isEmpty {
        main.cliConfigDir = Paths.expandTilde(dir, home: home)
    } else {
        main.cliConfigDir = home.appendingPathComponent(".claude", isDirectory: true).path
    }
    return main
}

/// Something is at the path, a dangling link included.
func exists(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
}

/// The path with symlinks resolved as far as it exists.
func canonical(_ path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
}
