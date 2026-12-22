import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// Taking back a removal and a rename, against temp folders only.
@MainActor
@Suite struct UndoAccountChangesTests {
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

    @Test func aRemovedAccountComesBackWithItsEntryItsCommandAndItsLauncher() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try setUp(box)
        let before = try loadConfig(at: box.configURL)
        let builder = FakeLauncherBuilder()
        let model = RemoveAccountModel(dependencies: box.accountDependencies(builder: builder), accountId: "beta")
        await model.load()
        #expect(!model.canUndo)
        await model.removeAccount()
        #expect(model.isFinished && model.canUndo)
        #expect(try loadConfig(at: box.configURL).accounts.map(\.id) == ["alpha"])
        #expect(!(try String(contentsOf: box.zshrc, encoding: .utf8)).contains("claude-beta"))

        let message = await model.undoRemoval()

        #expect(message == "Put Beta back. The launcher was rebuilt.")
        #expect(try loadConfig(at: box.configURL) == before)
        #expect((try String(contentsOf: box.zshrc, encoding: .utf8)).contains("alias claude-beta="))
        #expect(builder.calls.map(\.account.id) == ["beta"])
        #expect(!model.canUndo)
        #expect(await model.undoRemoval() == "Nothing to undo.")
    }

    @Test func nothingIsOfferedWhenTheFoldersWentToTheTrash() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try setUp(box)
        let model = RemoveAccountModel(dependencies: box.accountDependencies(builder: FakeLauncherBuilder()), accountId: "beta")
        await model.load()
        model.alsoTrashData = true
        await model.removeAccount()
        #expect(model.isFinished && !model.canUndo)
    }

    @Test func anAccountListThatChangedSinceIsNeverOverwritten() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try setUp(box)
        let builder = FakeLauncherBuilder()
        let model = RemoveAccountModel(dependencies: box.accountDependencies(builder: builder), accountId: "beta")
        await model.load()
        await model.removeAccount()
        var changed = try loadConfig(at: box.configURL)
        changed.accounts.append(AccountCopy(id: "gamma", label: "Gamma", badge: "G", isDefault: false, dataDir: box.root.appendingPathComponent("gamma").path))
        try saveConfig(changed, to: box.configURL)
        let kept = try Data(contentsOf: box.configURL)

        let message = await model.undoRemoval()

        #expect(message.hasPrefix("The account list changed since Beta was removed"))
        #expect(try Data(contentsOf: box.configURL) == kept)
        #expect(builder.calls.isEmpty)
        #expect(model.canUndo)
        _ = cli
    }

    @Test func aRenameCanBeTakenBack() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let apps = box.applications
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        let builder = FakeLauncherBuilder()
        var deps = box.dependencies(launcherLocator: LauncherLocator(applicationsFolder: apps, needsRepair: { _ in false }))
        deps.launcherBuilder = builder.building
        let old = apps.appendingPathComponent(try LauncherNaming.bundleName(label: "Beta"), isDirectory: true)
        try writeLauncherPlist(accountId: "beta", in: old)
        let form = RenameAccountModel(account: box.beta, others: [box.alpha], dependencies: deps)
        #expect(!form.canUndo)
        form.label = "Studio"
        form.badge = "st"
        form.color = .rose
        await form.save()
        #expect(form.canUndo)
        #expect(try loadConfig(at: box.configURL).accounts.first { $0.id == "beta" }?.label == "Studio")

        let message = await form.undoSave()

        #expect(message == "Put the name back to Beta.")
        let back = try #require(try loadConfig(at: box.configURL).accounts.first { $0.id == "beta" })
        #expect(back.label == "Beta" && back.badge == box.beta.badge)
        #expect(builder.calls.map(\.account.label) == ["Studio", "Beta"])
        #expect(!form.canUndo)
    }

    @Test func aRenameIsNotUndoneOnceAnotherAccountHasTheOldName() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let apps = box.root.appendingPathComponent("apps", isDirectory: true)
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        let builder = FakeLauncherBuilder()
        var deps = box.dependencies(launcherLocator: LauncherLocator(applicationsFolder: apps, needsRepair: { _ in false }))
        deps.launcherBuilder = builder.building
        try writeLauncherPlist(accountId: "beta", in: apps.appendingPathComponent(try LauncherNaming.bundleName(label: "Beta"), isDirectory: true))
        let form = RenameAccountModel(account: box.beta, others: [box.alpha], dependencies: deps)
        form.label = "Studio"
        await form.save()
        #expect(form.canUndo)
        // Another account takes the old name in the meantime.
        var accounts = try loadConfig(at: box.configURL).accounts
        accounts[0].label = "Beta"
        try box.writeConfig(accounts)
        let built = builder.calls.count

        let message = await form.undoSave()

        #expect(message == "Another account is already called Beta. Nothing was changed.")
        #expect(builder.calls.count == built)
        #expect(form.canUndo)
        #expect(try loadConfig(at: box.configURL).accounts.first { $0.id == "beta" }?.label == "Studio")
    }
}
