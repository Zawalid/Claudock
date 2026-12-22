import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// Taking back a share switch and a new account, against temp folders only (the box's trash stands for the Trash).
@MainActor
@Suite struct UndoAddAndShareTests {
    private func isLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    @Test func sharingAnOwnCopyCanBeTakenBackAndTheCopyComesBackFromTheTrash() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let share = ShareModel(dependencies: box.dependencies())
        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])
        let file = cli.copy.appendingPathComponent("CLAUDE.md")
        #expect(!share.canUndoSwitch)

        await share.requestSwitch(.claudeMD, shared: true)
        await share.confirmPending()
        #expect(share.message == "CLAUDE.md is now shared.")
        #expect(isLink(file) && share.canUndoSwitch)

        let text = await share.undoLastSwitch()

        #expect(text == "CLAUDE.md is this account's own copy again.")
        #expect(!isLink(file))
        #expect(try String(contentsOf: file, encoding: .utf8) == "beta rules\n")
        #expect(box.trashedNames().isEmpty)
        #expect(share.state(of: .claudeMD) == .fresh)
        #expect(!share.canUndoSwitch)
        #expect(await share.undoLastSwitch() == "Nothing to undo.")
    }

    @Test func anOwnCopyAccountCanGoBackToTheLinkItReplaced() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let share = ShareModel(dependencies: box.dependencies())
        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])
        let agents = cli.copy.appendingPathComponent("agents")
        let destination = try FileManager.default.destinationOfSymbolicLink(atPath: agents.path)

        await share.requestSwitch(.agents, shared: false)
        await share.confirmPending()
        #expect(!isLink(agents) && share.canUndoSwitch)

        let text = await share.undoLastSwitch()

        #expect(text == "Agents is shared again.")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: agents.path) == destination)
        #expect(box.trashedNames() == ["agents"])
        #expect(share.state(of: .agents) == .shared)
    }

    @Test func aSwitchThatChangedSinceIsNotUndone() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let share = ShareModel(dependencies: box.dependencies())
        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])
        let file = cli.copy.appendingPathComponent("CLAUDE.md")
        await share.requestSwitch(.claudeMD, shared: true)
        await share.confirmPending()
        try FileManager.default.removeItem(at: file)
        try Data("typed since\n".utf8).write(to: file)

        let text = await share.undoLastSwitch()

        #expect(text == "CLAUDE.md has changed since, so it was not undone.")
        #expect(try String(contentsOf: file, encoding: .utf8) == "typed since\n")
        #expect(box.trashedNames() == ["CLAUDE.md"])
    }

    @Test func aSwitchIsNotUndoneWhileTheAccountIsOpen() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let lister = ProbeLister()
        let share = ShareModel(dependencies: box.dependencies(lister: lister))
        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])
        await share.requestSwitch(.claudeMD, shared: true)
        await share.confirmPending()
        lister.set([box.processLine(for: box.beta)])

        let text = await share.undoLastSwitch()

        #expect(text.hasPrefix("Quit Beta first"))
        #expect(isLink(cli.copy.appendingPathComponent("CLAUDE.md")))
        #expect(share.canUndoSwitch)
    }

    private func addGamma(_ box: UIBox, builder: FakeLauncherBuilder) async throws -> AddAccountModel {
        let cli = try box.writeCLIFolders()
        try Data("{}\n".utf8).write(to: cli.main.appendingPathComponent("projects/p/a.jsonl"))
        let add = AddAccountModel(dependencies: box.accountDependencies(builder: builder))
        await add.load()
        add.label = "Gamma"
        await add.showPreview()
        await add.create()
        #expect(add.step == .aliasReview)
        add.skipAlias()
        #expect(add.step == .done)
        return add
    }

    @Test func aNewAccountCanBeTakenBackWithItsLauncherAndFolder() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let builder = FakeLauncherBuilder()
        let add = try await addGamma(box, builder: builder)
        let created = try #require(add.createdAccountId)
        #expect(try loadConfig(at: box.configURL).accounts.map(\.id).contains(created))
        let folder = try #require(try loadConfig(at: box.configURL).accounts.first { $0.id == created }?.cliConfigDir)
        #expect(FileManager.default.fileExists(atPath: folder))
        #expect(add.canUndo)

        let text = await add.undoCreate()

        #expect(text.hasPrefix("Took back Gamma."))
        #expect(try loadConfig(at: box.configURL).accounts.map(\.id) == ["alpha", "beta"])
        #expect(!FileManager.default.fileExists(atPath: folder))
        #expect(box.trashedNames().contains("Claude – Gamma.app"))
        #expect(!add.canUndo)
        #expect(await add.undoCreate() == "Nothing to undo.")
    }

    @Test func aNewAccountThatWasUsedIsNotTakenBack() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let add = try await addGamma(box, builder: FakeLauncherBuilder())
        let created = try #require(add.createdAccountId)
        let folder = try #require(try loadConfig(at: box.configURL).accounts.first { $0.id == created }?.cliConfigDir)
        try Data("{}".utf8).write(to: URL(fileURLWithPath: folder).appendingPathComponent("settings.json"))

        let text = await add.undoCreate()

        #expect(text == "Gamma has been used since it was added, so it was not taken back. Remove it from its page instead.")
        #expect(try loadConfig(at: box.configURL).accounts.map(\.id).contains(created))
        #expect(FileManager.default.fileExists(atPath: folder))
        #expect(add.canUndo)
    }
}
