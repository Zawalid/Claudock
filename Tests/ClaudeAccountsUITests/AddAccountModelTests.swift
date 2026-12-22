import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// A launcher builder that writes a minimal bundle (or fails) and records its calls. Never runs codesign.
final class FakeLauncherBuilder: @unchecked Sendable {
    struct Failure: Error, LocalizedError {
        var errorDescription: String? { "the fake builder failed" }
    }

    enum Mode {
        case works
        case fails
        /// Writes a bundle naming `accountId` (nil: the account being built), then throws.
        case writesThenFails(accountId: String?)
    }

    private let lock = NSLock()
    private var recorded: [(account: AccountCopy, folder: URL)] = []
    private let mode: Mode
    /// When set, each build waits for it before doing anything.
    let gate: DispatchSemaphore?

    init(fails: Bool = false, gate: DispatchSemaphore? = nil) {
        self.mode = fails ? .fails : .works
        self.gate = gate
    }

    init(mode: Mode) {
        self.mode = mode
        self.gate = nil
    }

    var calls: [(account: AccountCopy, folder: URL)] { lock.withLock { recorded } }

    var building: LauncherBuilding {
        LauncherBuilding { account, folder in try self.build(account, folder) }
    }

    private func build(_ account: AccountCopy, _ folder: URL) throws -> URL {
        lock.withLock { recorded.append((account, folder)) }
        gate?.wait()
        let app = folder.appendingPathComponent(try LauncherNaming.bundleName(label: account.label), isDirectory: true)
        switch mode {
        case .fails:
            throw Failure()
        case .writesThenFails(let id):
            try writeLauncherPlist(accountId: id ?? account.id, in: app)
            throw Failure()
        case .works:
            try writeLauncherPlist(accountId: account.id, in: app)
            return app
        }
    }
}

/// Writes `Contents/Info.plist` naming `accountId`, the way a real launcher records its account.
func writeLauncherPlist(accountId: String, in app: URL) throws {
    let plist: [String: Any] = ["ClaudeAccountId": accountId, "CFBundleExecutable": "launch"]
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
}

/// Every path under `root` with its kind and, for files and links, content or destination. Links are not followed.
func treeListing(_ root: URL) -> [String] {
    let fm = FileManager.default
    var lines: [String] = []
    func walk(_ url: URL, _ relative: String) {
        guard let attributes = try? fm.attributesOfItem(atPath: url.path) else { return }
        switch attributes[.type] as? FileAttributeType {
        case .typeSymbolicLink:
            lines.append("L \(relative) -> \((try? fm.destinationOfSymbolicLink(atPath: url.path)) ?? "?")")
        case .typeDirectory:
            lines.append("D \(relative)")
            // The write lock file appears with the first write attempt and carries no data; not a change.
            for name in ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted() where name != writeLockFileName {
                walk(url.appendingPathComponent(name), relative + "/" + name)
            }
        default:
            let content = (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } ?? "?"
            lines.append("F \(relative) \(content.hashValue)")
        }
    }
    walk(root, "")
    return lines
}

extension UIBox {
    /// Dependencies for the add and remove flows: a fake builder, a fixed engine path, never a real panel.
    func accountDependencies(builder: FakeLauncherBuilder, lister: ProcessLister = ProbeLister()) -> AppDependencies {
        var deps = dependencies(lister: lister)
        deps.launcherBuilder = builder.building
        deps.enginePath = "/opt/ca/claude-accounts"
        deps.chooseFolder = { _, _ in nil }
        return deps
    }

    var zshrc: URL { home.appendingPathComponent(".zshrc") }
    var applications: URL { home.appendingPathComponent("Applications", isDirectory: true) }
    var zshrcBackups: URL { support.appendingPathComponent("zshrc-backups", isDirectory: true) }
    var configBackups: URL { support.appendingPathComponent("config-backups", isDirectory: true) }

    /// The files in `config-backups`, oldest name first.
    func configBackupFiles() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: configBackups.path)) ?? []).sorted()
            .map { configBackups.appendingPathComponent($0) }
    }

    func isLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }
}

@MainActor
@Suite struct AddAccountModelTests {
    @Test func addAccountCreatesAllArtifacts() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        try Data("export EDITOR=vim\n".utf8).write(to: box.zshrc)
        let builder = FakeLauncherBuilder()
        let model = AddAccountModel(dependencies: box.accountDependencies(builder: builder))
        await model.load()

        model.label = "Test 3"
        #expect(model.badge == "T3")
        await model.showPreview()
        #expect(model.step == .preview)
        let plan = try #require(model.plan)
        let cliFolder = box.home.appendingPathComponent(".claude-account2", isDirectory: true)
        #expect(plan.cliFolder == cliFolder.path)
        #expect(plan.aliasName == "claude2")
        #expect(plan.dataFolder == box.home.appendingPathComponent("Library/Application Support/Claude-Test 3").path)
        #expect(plan.launcherPath == box.applications.appendingPathComponent("Claude – Test 3.app").path)
        #expect(plan.aliasDiff.contains { $0.kind == .added && $0.text.hasPrefix("alias claude2=") })
        #expect(plan.configEntry.contains("\"label\" : \"Test 3\""))
        #expect(plan.sharedItems.contains("projects"))

        #expect(plan.configBackupDir == box.configBackups.path)
        let configBefore = try Data(contentsOf: box.configURL)
        await model.create()
        #expect(model.step == .aliasReview)

        // The list was backed up before it was rewritten.
        #expect(box.configBackupFiles().count == 1)
        #expect(try box.configBackupFiles().first.map { try Data(contentsOf: $0) } == configBefore)

        // Config entry.
        let config = try loadConfig(at: box.configURL)
        #expect(config.accounts.map(\.id) == ["alpha", "beta", "test-3"])
        let added = try #require(config.accounts.last)
        #expect(added.label == "Test 3")
        #expect(added.badge == "T3")
        #expect(added.isDefault == false)
        #expect(added.cliConfigDir == cliFolder.path)
        #expect(added.dataDir == plan.dataFolder)

        // CLI folder with links into the main folder.
        for item in ["projects", "CLAUDE.md", "agents", "skills/one", "skills/two"] {
            let url = cliFolder.appendingPathComponent(item)
            #expect(box.isLink(url), "\(item) is a link")
            #expect(url.resolvingSymlinksInPath().path == cli.main.appendingPathComponent(item).resolvingSymlinksInPath().path)
        }

        // Launcher built once, for the new account, into ~/Applications.
        #expect(builder.calls.count == 1)
        #expect(builder.calls.first?.account.id == "test-3")
        #expect(builder.calls.first?.account.dataDir == plan.dataFolder)
        #expect(builder.calls.first?.folder.path == box.applications.path)

        // The shell file is untouched until the second confirmation.
        #expect(try String(contentsOf: box.zshrc, encoding: .utf8) == "export EDITOR=vim\n")
        let review = try #require(model.aliasReview)
        #expect(review.diff.contains { $0.kind == .added && $0.text.hasPrefix("alias claude2=") })

        await model.applyAlias()
        #expect(model.step == .done)
        #expect(model.aliasApplied == true)
        let zshrc = try String(contentsOf: box.zshrc, encoding: .utf8)
        #expect(zshrc.hasPrefix("export EDITOR=vim\n"))
        #expect(zshrc.contains("alias claude2='/opt/ca/claude-accounts ensure-cli test-3 --quiet; CLAUDE_CONFIG_DIR=$HOME/.claude-account2 claude'"))
        let backups = try FileManager.default.contentsOfDirectory(atPath: box.zshrcBackups.path)
        #expect(backups.count == 1)
        let backup = try String(contentsOf: box.zshrcBackups.appendingPathComponent(backups[0]), encoding: .utf8)
        #expect(backup == "export EDITOR=vim\n")
        #expect(model.finishText == "Open Test 3, sign in once, then come back and sync.")
    }

    @Test func previewAndCancelWriteNothing() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        try Data("export A=1\n".utf8).write(to: box.zshrc)
        let before = treeListing(box.root)
        let builder = FakeLauncherBuilder()
        let model = AddAccountModel(dependencies: box.accountDependencies(builder: builder))
        await model.load()
        model.label = "Gamma"
        await model.showPreview()
        #expect(model.step == .preview)
        #expect(treeListing(box.root) == before)

        model.back()
        #expect(model.step == .form)
        await model.showPreview()
        model.cancel()
        #expect(model.step == .cancelled)
        await model.create()
        #expect(treeListing(box.root) == before)
        #expect(box.configBackupFiles().isEmpty, "no config copy without Create")
        #expect(builder.calls.isEmpty)
    }

    @Test func defaultsPickNextFreeSlotAndBadge() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        // Slot 2 is taken on disk (a folder no account lists), so the new account gets 3.
        try FileManager.default.createDirectory(at: box.home.appendingPathComponent(".claude-account2"), withIntermediateDirectories: true)
        _ = cli
        let model = AddAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder()))
        await model.load()
        #expect(model.number == 3)
        #expect(model.badge == "3")
        model.label = "work stuff"
        #expect(model.badge == "WS")
        model.badge = "X"
        model.label = "Other"
        #expect(model.badge == "X", "an edited badge is kept")
        await model.showPreview()
        #expect(model.plan?.cliFolder == box.home.appendingPathComponent(".claude-account3").path)
        #expect(model.plan?.aliasName == "claude3")
    }

    @Test func duplicateOrCollidingLabelIsRefused() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        let fm = FileManager.default
        try fm.createDirectory(at: box.applications.appendingPathComponent("Claude – Gamma.app"), withIntermediateDirectories: true)
        try fm.createDirectory(
            at: box.home.appendingPathComponent("Library/Application Support/Claude-Delta"), withIntermediateDirectories: true
        )
        let before = treeListing(box.root)
        let model = AddAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder()))
        await model.load()

        model.label = "BETA"
        #expect(model.validationMessage?.contains("already") == true)
        await model.showPreview()
        #expect(model.step == .form)

        model.label = "Gamma"
        await model.showPreview()
        #expect(model.step == .form)
        #expect(model.refusal?.contains("Claude – Gamma.app") == true)

        model.label = "Delta"
        await model.showPreview()
        #expect(model.step == .form)
        #expect(model.refusal?.contains("Claude-Delta") == true)

        model.label = "   "
        #expect(model.validationMessage != nil)
        model.label = "Fine"
        model.badge = "ABCD"
        #expect(model.validationMessage?.contains("1 to 3") == true)
        model.badge = "a-b"
        #expect(model.validationMessage?.contains("1 to 3") == true)
        model.badge = "F2"
        #expect(model.validationMessage == nil)
        #expect(treeListing(box.root) == before)
    }

    @Test func aliasStepCanBeSkipped() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        try Data("export A=1\n".utf8).write(to: box.zshrc)
        let model = AddAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder()))
        await model.load()
        model.label = "Gamma"
        await model.showPreview()
        await model.create()
        #expect(model.step == .aliasReview)
        model.skipAlias()
        #expect(model.step == .done)
        #expect(model.aliasApplied == false)
        #expect(model.aliasText?.contains("alias claude2=") == true)
        #expect(try String(contentsOf: box.zshrc, encoding: .utf8) == "export A=1\n")
        #expect(!FileManager.default.fileExists(atPath: box.zshrcBackups.path))
        #expect(try loadConfig(at: box.configURL).accounts.count == 3)
    }

    @Test func failingBuilderRollsBackOnlyWhatTheRunCreated() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        try Data("export A=1\n".utf8).write(to: box.zshrc)
        // Something already in ~/Applications must survive the rollback.
        let other = box.applications.appendingPathComponent("Other.app", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let configBefore = try Data(contentsOf: box.configURL)
        let before = treeListing(box.root)

        let model = AddAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder(fails: true)))
        await model.load()
        model.label = "Gamma"
        await model.showPreview()
        await model.create()

        #expect(model.step == .failed)
        #expect(model.error?.contains("the fake builder failed") == true)
        #expect(try Data(contentsOf: box.configURL) == configBefore)
        #expect(box.trashedNames() == [".claude-account2"])
        #expect(model.rollbackNotes.isEmpty == false)
        // The list was copied aside before it was written; the copy stays.
        #expect(try box.configBackupFiles().map { try Data(contentsOf: $0) } == [configBefore])
        // Everything else is exactly as before (the trash box and the config copy are new).
        let after = treeListing(box.root).filter { !$0.contains("/trash") && !$0.contains("/config-backups") }
        #expect(after == before)
    }

    @Test func addingIntoAnEmptySetupAlsoListsTheDefaultCopy() async throws {
        let box = try UIBox(writeConfig: false)
        defer { box.cleanup() }
        let model = AddAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder()))
        await model.load()
        model.label = "Work"
        await model.showPreview()
        let plan = try #require(model.plan)
        #expect(plan.defaultEntry?.isDefault == true)
        #expect(plan.defaultEntry?.dataDir == box.home.appendingPathComponent("Library/Application Support/Claude").path)
        #expect(!FileManager.default.fileExists(atPath: box.configURL.path))
        await model.create()
        let config = try loadConfig(at: box.configURL)
        #expect(config.accounts.map(\.isDefault) == [true, false])
    }

    @Test func aliasesWrittenOutsideTheBlockTakeTheirSlot() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        try FileManager.default.createDirectory(at: box.home.appendingPathComponent(".claude-account2"), withIntermediateDirectories: true)
        try Data("export A=1\nalias claude3='x'\nclaude5() { echo hi; }\nalias claude-beta='old'\n".utf8).write(to: box.zshrc)
        let model = AddAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder()))
        await model.load()
        #expect(model.number == 4)
        model.label = "Gamma"
        await model.showPreview()
        let plan = try #require(model.plan)
        #expect(plan.aliasName == "claude4")
        #expect(plan.aliasConflicts == ["claude-beta"])
        await model.create()
        #expect(model.aliasReview?.conflicts == ["claude-beta"])
    }

    @Test func partialLauncherOfThisAccountIsRolledBack() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        let model = AddAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder(mode: .writesThenFails(accountId: nil))))
        await model.load()
        model.label = "Gamma"
        await model.showPreview()
        await model.create()
        #expect(model.step == .failed)
        #expect(box.trashedNames() == [".claude-account2", "Claude – Gamma.app"])
        #expect(!FileManager.default.fileExists(atPath: box.applications.appendingPathComponent("Claude – Gamma.app").path))
    }

    @Test func launcherNamingAnotherAccountIsNeverRolledBack() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        let model = AddAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder(mode: .writesThenFails(accountId: "beta"))))
        await model.load()
        model.label = "Gamma"
        await model.showPreview()
        await model.create()
        #expect(model.step == .failed)
        #expect(box.trashedNames() == [".claude-account2"])
        #expect(FileManager.default.fileExists(atPath: box.applications.appendingPathComponent("Claude – Gamma.app").path))
    }

    @Test func configBackupFailureRefusesTheWrite() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        // A file where the backup folder should be: the backup cannot be made.
        try Data("x".utf8).write(to: box.configBackups)
        let configBefore = try Data(contentsOf: box.configURL)
        let builder = FakeLauncherBuilder()
        let model = AddAccountModel(dependencies: box.accountDependencies(builder: builder))
        await model.load()
        model.label = "Gamma"
        await model.showPreview()
        await model.create()
        #expect(model.step == .failed)
        #expect(model.error?.contains("backed up") == true)
        #expect(try Data(contentsOf: box.configURL) == configBefore)
        #expect(!FileManager.default.fileExists(atPath: box.home.appendingPathComponent(".claude-account2").path))
        #expect(builder.calls.isEmpty)
    }
}

@MainActor
@Suite struct WriteGateTests {
    @Test func secondWriteFlowIsRefusedWhileTheFirstRuns() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let launcher = box.applications.appendingPathComponent("Claude – Beta.app", isDirectory: true)
        try writeLauncherPlist(accountId: "beta", in: launcher)
        try FileManager.default.createDirectory(at: box.snapshotsFolder, withIntermediateDirectories: true)
        let gate = DispatchSemaphore(value: 0)
        let builder = FakeLauncherBuilder(gate: gate)
        // One set of dependencies, so every model shares the app's gate.
        var deps = box.accountDependencies(builder: builder)
        deps.chooseFolder = { _, _ in box.snapshotsFolder }

        let add = AddAccountModel(dependencies: deps)
        await add.load()
        add.label = "Gamma"
        await add.showPreview()
        let creating = Task { await add.create() }
        try await waitUntil("builder is running") { builder.calls.count == 1 }
        #expect(deps.writeGate.owner == "Adding Gamma")

        let remove = RemoveAccountModel(dependencies: deps, accountId: "beta")
        await remove.load()
        #expect(remove.canRemove)
        await remove.removeAccount()
        #expect(remove.isFinished == false)
        #expect(remove.error?.contains("Adding Gamma") == true)

        let backups = BackupsModel(dependencies: deps)
        await backups.load()
        await backups.chooseDestination()
        await backups.prepareBackup()
        #expect(backups.pendingBackup != nil, "planning writes nothing and is allowed")
        await backups.startBackup()
        #expect(backups.errors.first?.contains("Adding Gamma") == true)
        #expect(listSnapshots(in: box.snapshotsFolder).isEmpty)

        let share = ShareModel(dependencies: deps)
        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])
        await share.requestSwitch(.agents, shared: false)
        await share.confirmPending()
        #expect(share.message?.contains("Adding Gamma") == true)
        #expect(box.isLink(cli.copy.appendingPathComponent("agents")))

        gate.signal()
        await creating.value
        #expect(add.step == .aliasReview)
        #expect(deps.writeGate.isHeld == false)

        // Free again: the removal now runs.
        await remove.load()
        await remove.removeAccount()
        #expect(remove.isFinished)
    }

    @Test func gateIsReleasedAfterFailureAndAfterCancel() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        try Data("{}\n".utf8).write(to: cli.main.appendingPathComponent("projects/p/a.jsonl"))
        let deps = box.accountDependencies(builder: FakeLauncherBuilder(fails: true))

        let add = AddAccountModel(dependencies: deps)
        await add.load()
        add.label = "Gamma"
        await add.showPreview()
        await add.create()
        #expect(add.step == .failed)
        #expect(deps.writeGate.isHeld == false)

        let fm = FileManager.default
        try fm.createDirectory(at: box.snapshotsFolder, withIntermediateDirectories: true)
        try fm.createDirectory(at: box.transcriptsFolder, withIntermediateDirectories: true)
        var backupDeps = deps
        backupDeps.chooseFolder = { _, _ in box.snapshotsFolder }
        let backups = BackupsModel(dependencies: backupDeps)
        await backups.load()
        await backups.chooseDestination()
        await backups.setTranscriptsDestination(box.transcriptsFolder)
        backups.transcriptsEnabled = true
        await backups.prepareBackup()
        let hold = DispatchSemaphore(value: 0)
        let once = OnceFlag()
        backups.beforeTranscriptCheck = { if once.first() { hold.wait() } }
        let running = Task { await backups.startBackup() }
        try await waitUntil("transcripts started") { backups.phase == .copyingTranscripts && once.wasUsed }
        #expect(deps.writeGate.owner == "Backing up")
        backups.cancelBackup()
        hold.signal()
        await running.value
        #expect(backups.message?.contains("Cancelled") == true)
        #expect(deps.writeGate.isHeld == false)
    }
}

@MainActor
@Suite struct RemoveAccountModelTests {
    /// Beta with a launcher, an alias in the managed block, its CLI folder (own CLAUDE.md, linked agents and
    /// skills/one) and its data folder.
    private func setUp(_ box: UIBox) throws -> (alpha: AccountCopy, beta: AccountCopy, main: URL, copy: URL) {
        let cli = try box.writeCLIFolders()
        let launcher = box.applications.appendingPathComponent("Claude – Beta.app", isDirectory: true)
        try writeLauncherPlist(accountId: "beta", in: launcher)
        try Data("export A=1\n".utf8).write(to: box.zshrc)
        try applyAliasBlock(
            accounts: [cli.alpha, cli.beta], enginePath: "/opt/ca/claude-accounts", zshrc: box.zshrc,
            backupDir: box.root.appendingPathComponent("setup-backups"), home: box.home
        )
        return cli
    }

    @Test func removeAccountTrashesArtifactsNotSharedData() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try setUp(box)
        let model = RemoveAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder()), accountId: "beta")
        await model.load()
        let plan = try #require(model.plan)
        #expect(plan.refusal == nil)
        #expect(plan.launcher == box.applications.appendingPathComponent("Claude – Beta.app").path)
        #expect(plan.aliasDiff.contains { $0.kind == .removed && $0.text.hasPrefix("alias claude-beta=") })
        #expect(plan.cliLinks.sorted() == ["agents", "skills/one"])
        #expect(plan.cliOwnItems.contains("CLAUDE.md"))
        #expect(plan.dataFolder == box.betaData.path)
        #expect(model.alsoTrashData == false, "the data checkbox starts off")

        #expect(plan.configBackupDir == box.configBackups.path)
        let configBefore = try Data(contentsOf: box.configURL)
        model.alsoTrashData = true
        await model.removeAccount()
        #expect(model.isFinished)
        #expect(model.error == nil)
        #expect(box.configBackupFiles().count == 1)
        #expect(try box.configBackupFiles().first.map { try Data(contentsOf: $0) } == configBefore)

        // Config entry and alias gone; the zshrc was backed up first.
        #expect(try loadConfig(at: box.configURL).accounts.map(\.id) == ["alpha"])
        let zshrc = try String(contentsOf: box.zshrc, encoding: .utf8)
        #expect(!zshrc.contains("claude-beta"))
        #expect(zshrc.hasPrefix("export A=1\n"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.zshrcBackups.path).count == 1)

        // Launcher, CLI folder and data folder went to the (test) trash.
        #expect(box.trashedNames() == [".claude-beta", "Beta", "Claude – Beta.app"])
        // Shared data is untouched, and the trashed CLI folder holds no links into it.
        #expect(FileManager.default.fileExists(atPath: cli.main.appendingPathComponent("agents/reviewer.md").path))
        #expect(FileManager.default.fileExists(atPath: cli.main.appendingPathComponent("skills/one/SKILL.md").path))
        #expect(FileManager.default.fileExists(atPath: cli.main.appendingPathComponent("CLAUDE.md").path))
        let trashedCLI = try #require(
            try FileManager.default.contentsOfDirectory(at: box.trash, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasSuffix(".claude-beta") }
        )
        let listing = treeListing(trashedCLI)
        #expect(!listing.contains { $0.hasPrefix("L ") }, "no links were moved to the Trash")
        #expect(listing.contains { $0.hasPrefix("F /CLAUDE.md") })
    }

    @Test func removeKeepsFoldersWithoutTheCheckbox() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try setUp(box)
        let model = RemoveAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder()), accountId: "beta")
        await model.load()
        await model.removeAccount()
        #expect(model.isFinished)
        #expect(box.trashedNames() == ["Claude – Beta.app"])
        #expect(box.isLink(cli.copy.appendingPathComponent("agents")))
        #expect(FileManager.default.fileExists(atPath: box.betaData.path))
        #expect(try loadConfig(at: box.configURL).accounts.map(\.id) == ["alpha"])
    }

    @Test func removeRefusesDefaultAndRunningAccounts() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try setUp(box)
        let before = treeListing(box.root)

        let main = RemoveAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder()), accountId: "alpha")
        await main.load()
        #expect(main.plan?.refusal?.contains("default") == true)
        await main.removeAccount()
        #expect(main.isFinished == false)

        let lister = ProbeLister([box.processLine(for: box.beta)])
        let running = RemoveAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder(), lister: lister), accountId: "beta")
        await running.load()
        #expect(running.plan?.refusal?.contains("Quit") == true)
        #expect(running.canRemove == false)
        await running.removeAccount()

        let unknown = RemoveAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder(), lister: FailingLister()), accountId: "beta")
        await unknown.load()
        #expect(unknown.plan?.refusal != nil, "an unreadable process list counts as running")

        // Closed when planned, opened before the click: checked again, nothing changes.
        let late = ProbeLister()
        let model = RemoveAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder(), lister: late), accountId: "beta")
        await model.load()
        #expect(model.canRemove)
        late.set([box.processLine(for: box.beta)])
        model.alsoTrashData = true
        await model.removeAccount()
        #expect(model.isFinished == false)
        #expect(model.error?.contains("Quit") == true)

        #expect(treeListing(box.root) == before)
    }

    /// Final review I4: a Claude Code session on the account's CLI folder blocks the removal, at plan and at apply.
    @Test func removeRefusesWhileTheAccountsCLIRuns() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try setUp(box)
        let before = treeListing(box.root)
        let line = "77 claude HOME=\(box.home.path) PATH=/usr/bin CLAUDE_CONFIG_DIR=\(cli.copy.path)"
        let busy = RemoveAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder(), lister: ProbeLister([line])), accountId: "beta")
        await busy.load()
        #expect(busy.plan?.refusal?.contains("Claude Code") == true)
        #expect(busy.canRemove == false)

        let late = ProbeLister()
        let model = RemoveAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder(), lister: late), accountId: "beta")
        await model.load()
        #expect(model.canRemove)
        late.set([line])
        model.alsoTrashData = true
        await model.removeAccount()
        #expect(model.isFinished == false)
        #expect(model.error?.contains("Claude Code") == true)
        #expect(treeListing(box.root) == before)
    }

    @Test func removeRefusesWhenTheListCannotBeBackedUp() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try setUp(box)
        try Data("x".utf8).write(to: box.configBackups)
        let before = treeListing(box.root)
        let model = RemoveAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder()), accountId: "beta")
        await model.load()
        await model.removeAccount()
        #expect(model.isFinished == false)
        #expect(model.error?.contains("backed up") == true)
        #expect(treeListing(box.root) == before, "neither the shell file nor anything else changed")
    }
}

/// The engine path written into aliases: the one recorded in `config.json` only while it still works.
@Suite struct EnginePathChoiceTests {
    private func plan(_ box: UIBox, recorded: String?) throws -> AddAccountPlan {
        let cli = try box.writeCLIFolders()
        try saveConfig(AppConfig(accounts: [cli.alpha, cli.beta], enginePath: recorded), to: box.configURL)
        return try AddAccountModel.plan(
            label: "Gamma", badge: "G", context: box.dependencies().context, applications: box.applications,
            zshrc: box.zshrc, enginePath: "/opt/ca/claude-accounts", configBackupDir: box.configBackups
        )
    }

    @Test func aStaleRecordedEngineIsNotWrittenIntoAliases() throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let plan = try plan(box, recorded: "/Old/Place/Claude Accounts.app/Contents/Helpers/claude-accounts")
        #expect(plan.enginePath == "/opt/ca/claude-accounts")
        #expect(plan.aliasDiff.contains { $0.text.contains("/opt/ca/claude-accounts ensure-cli") })
    }

    @Test func aWorkingRecordedEngineWins() throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let engine = box.root.appendingPathComponent("bin/claude-accounts")
        try FileManager.default.createDirectory(at: engine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: engine)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.path)
        let plan = try plan(box, recorded: engine.path)
        #expect(plan.enginePath == engine.path)
    }
}

/// Final review I6: the window rebuilds an incomplete or missing launcher, preview first, behind the gate.
@MainActor
@Suite struct LauncherRebuildTests {
    @Test func previewThenRebuildThroughTheInjectedBuilder() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let builder = FakeLauncherBuilder()
        let model = AppModel(dependencies: box.accountDependencies(builder: builder))
        await model.refresh()

        // Confirming without a preview does nothing.
        await model.confirmLauncherRebuild()
        #expect(builder.calls.isEmpty)

        await model.previewLauncherRebuild(accountId: "beta")
        let preview = try #require(model.launcherRebuild)
        #expect(preview.refusal == nil)
        #expect(preview.bundlePath == box.applications.appendingPathComponent("Claude – Beta.app").path)
        #expect(builder.calls.isEmpty)

        await model.confirmLauncherRebuild()
        #expect(builder.calls.map(\.account.id) == ["beta"])
        #expect(builder.calls.first?.folder == box.applications)
        #expect(model.launcherRebuild == nil)
        #expect(model.launcherRebuildMessage?.contains("Rebuilt") == true)
    }

    @Test func refusedForTheDefaultCopyAndWhileTheCopyRuns() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let builder = FakeLauncherBuilder()
        let lister = ProbeLister()
        let model = AppModel(dependencies: box.accountDependencies(builder: builder, lister: lister))
        await model.refresh()

        await model.previewLauncherRebuild(accountId: "alpha")
        #expect(model.launcherRebuild?.refusal?.contains("default") == true)
        model.cancelLauncherRebuild()

        lister.set([box.processLine(for: box.beta)])
        await model.previewLauncherRebuild(accountId: "beta")
        #expect(model.launcherRebuild?.refusal?.contains("Quit Beta") == true)
        await model.confirmLauncherRebuild()
        #expect(builder.calls.isEmpty)

        // Closed when previewed, opened before the click: checked again.
        lister.set([])
        await model.previewLauncherRebuild(accountId: "beta")
        #expect(model.launcherRebuild?.refusal == nil)
        lister.set([box.processLine(for: box.beta)])
        await model.confirmLauncherRebuild()
        #expect(builder.calls.isEmpty)
        #expect(model.launcherRebuildMessage?.contains("Quit Beta") == true)
    }
}
