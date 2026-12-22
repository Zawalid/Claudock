import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// Skills, agents and commands against temp folders only: a main CLI folder and a Beta one under the box's home.
@MainActor
@Suite struct LibraryFilesModelTests {
    private struct Setup {
        let box: UIBox
        let cli: (alpha: AccountCopy, beta: AccountCopy, main: URL, copy: URL)
        let model: AppModel
        let lister: ProbeLister
    }

    private func make(commands: Bool = false) async throws -> Setup {
        let box = try UIBox()
        let cli = try box.writeCLIFolders()
        // Richer than the shared fixture: descriptions, an unshared skill, and Main's agent with fields the editor does not show.
        try Data("---\nname: one\ndescription: First skill\n---\nbody one\n".utf8).write(to: cli.main.appendingPathComponent("skills/one/SKILL.md"))
        try Data("---\nname: two\ndescription: Second skill\n---\nbody two\n".utf8).write(to: cli.main.appendingPathComponent("skills/two/SKILL.md"))
        try Data("---\nname: reviewer\ndescription: Reviews code\ncolor: blue\nmodel: opus\n---\n\nYou review.\n".utf8)
            .write(to: cli.main.appendingPathComponent("agents/reviewer.md"))
        if commands {
            try FileManager.default.createDirectory(at: cli.main.appendingPathComponent("commands"), withIntermediateDirectories: true)
            try Data("---\ndescription: Ship it\n---\nDo it\n".utf8).write(to: cli.main.appendingPathComponent("commands/ship.md"))
        }
        let lister = ProbeLister()
        let model = AppModel(dependencies: box.dependencies(lister: lister))
        await model.refresh()
        await model.libraryFiles.reload()
        return Setup(box: box, cli: cli, model: model, lister: lister)
    }

    private func isLink(_ url: URL) -> Bool { (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil }

    private func waitUntil(_ what: () -> Bool) async {
        for _ in 0..<100 where !what() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func readsTheRealFoldersIntoItems() async throws {
        let s = try await make(commands: true)
        defer { s.box.cleanup() }
        let lib = s.model.workspace.library

        #expect(lib.skills.map(\.id) == ["one", "two"])
        let one = try #require(lib.item(.skill, "one"))
        #expect(one.desc == "First skill")
        #expect(one.has == ["alpha": .own, "beta": .shared])
        #expect(one.paths["alpha"] == s.cli.main.appendingPathComponent("skills/one").path)
        #expect(one.body?.contains("body one") == true)
        #expect(try #require(lib.item(.skill, "two")).has == ["alpha": .own])

        let agent = try #require(lib.item(.agent, "reviewer"))
        #expect(agent.has == ["alpha": .own, "beta": .shared])
        #expect(agent.model == "Opus")
        #expect(agent.tools == "All tools")
        #expect(agent.prompt == "You review.\n")
        #expect(lib.item(.command, "ship")?.has == ["alpha": .own])
        #expect(lib.item(.command, "ship")?.name == "/ship")
        // Nothing is listed that no file holds.
        #expect(lib.plugins.isEmpty && lib.servers.isEmpty)
    }

    @Test func copyingASkillMakesARealFolderAndUndoRemovesIt() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let two = try #require(s.model.workspace.library.item(.skill, "two"))
        let target = s.cli.copy.appendingPathComponent("skills/two")

        await s.model.libraryFiles.addCopies([two], to: "beta")

        #expect(FileManager.default.fileExists(atPath: target.appendingPathComponent("SKILL.md").path))
        #expect(!isLink(target))
        #expect(s.model.workspace.library.item(.skill, "two")?.has["beta"] == .own)
        #expect(s.model.toastAction?.label == "Undo")

        // Text being typed in an editor is not part of the undo.
        s.model.workspace.library.drafts["alpha"] = "half written"
        s.model.runToastAction()
        await waitUntil { !FileManager.default.fileExists(atPath: target.path) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        await waitUntil { s.model.workspace.library.item(.skill, "two")?.has["beta"] == nil }
        #expect(s.model.workspace.library.item(.skill, "two")?.has["beta"] == nil)
        #expect(s.box.trashedNames().contains("two"))
        #expect(s.model.workspace.library.drafts["alpha"] == "half written")
    }

    @Test func sharingMovesTheOwnCopyToTheTrashAndLinksMains() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let betaTwo = s.cli.copy.appendingPathComponent("skills/two")
        try FileManager.default.createDirectory(at: betaTwo, withIntermediateDirectories: true)
        try Data("beta's own\n".utf8).write(to: betaTwo.appendingPathComponent("SKILL.md"))
        await s.model.libraryFiles.reload()
        let two = try #require(s.model.workspace.library.item(.skill, "two"))
        #expect(two.has["beta"] == .own)

        await s.model.libraryFiles.share([two], with: "beta")

        #expect(isLink(betaTwo))
        #expect(s.box.trashedNames().contains("two"))
        #expect(s.model.workspace.library.item(.skill, "two")?.has["beta"] == .shared)
    }

    @Test func makingItsOwnCopyReplacesTheLinkWithAFolder() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let one = try #require(s.model.workspace.library.item(.skill, "one"))

        await s.model.libraryFiles.makeOwn(one, on: "beta")

        let betaOne = s.cli.copy.appendingPathComponent("skills/one")
        #expect(!isLink(betaOne))
        #expect(FileManager.default.fileExists(atPath: betaOne.appendingPathComponent("SKILL.md").path))
        #expect(FileManager.default.fileExists(atPath: s.cli.main.appendingPathComponent("skills/one/SKILL.md").path))
        #expect(s.model.workspace.library.item(.skill, "one")?.has["beta"] == .own)
    }

    @Test func aRunningClaudeStopsAChangeAndNothingIsTouched() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let one = try #require(s.model.workspace.library.item(.skill, "one"))
        s.lister.set([s.box.processLine(for: s.cli.beta)])

        await s.model.libraryFiles.makeOwn(one, on: "beta")

        #expect(s.model.toast?.hasPrefix("Quit Beta first") == true)
        #expect(isLink(s.cli.copy.appendingPathComponent("skills/one")))
        #expect(s.box.trashedNames().isEmpty)
    }

    @Test func aCommandLineSessionOnTheFolderStopsARemoval() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let two = try #require(s.model.workspace.library.item(.skill, "two"))
        s.lister.set(["77 claude CLAUDE_CONFIG_DIR=\(s.cli.main.path)"])

        await s.model.libraryFiles.remove(two, from: "alpha")

        #expect(FileManager.default.fileExists(atPath: s.cli.main.appendingPathComponent("skills/two/SKILL.md").path))
        #expect(s.box.trashedNames().isEmpty)
    }

    @Test func removingFromMainFirstGivesReadersTheirOwnCopy() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let one = try #require(s.model.workspace.library.item(.skill, "one"))

        await s.model.libraryFiles.remove(one, from: "alpha")

        let betaOne = s.cli.copy.appendingPathComponent("skills/one")
        #expect(!isLink(betaOne))
        #expect(FileManager.default.fileExists(atPath: betaOne.appendingPathComponent("SKILL.md").path))
        #expect(!FileManager.default.fileExists(atPath: s.cli.main.appendingPathComponent("skills/one").path))
        #expect(s.model.workspace.library.item(.skill, "one")?.has == ["beta": .own])
    }

    @Test func deletingEverywhereMovesEveryEntryToTheTrash() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let one = try #require(s.model.workspace.library.item(.skill, "one"))

        await s.model.libraryFiles.deleteEverywhere(one)

        #expect(!FileManager.default.fileExists(atPath: s.cli.main.appendingPathComponent("skills/one").path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: s.cli.copy.appendingPathComponent("skills/one").path)) == nil)
        #expect(s.box.trashedNames().filter { $0 == "one" }.count == 2)
        #expect(s.model.workspace.library.item(.skill, "one") == nil)
    }

    @Test func creatingAnAgentWritesItOnceWhenTheOtherAccountReadsMainsFolder() async throws {
        let s = try await make()
        defer { s.box.cleanup() }

        await s.model.libraryFiles.create(kind: .agent, name: "helper", description: "Helps", model: "Sonnet", tools: "Read, Grep", on: ["alpha", "beta"])

        let file = s.cli.main.appendingPathComponent("agents/helper.md")
        let parsed = parseFrontMatter(try String(contentsOf: file, encoding: .utf8))
        #expect(parsed["description"] == "Helps")
        #expect(parsed["model"] == "sonnet")
        #expect(parsed["tools"] == "Read, Grep")
        let helper = try #require(s.model.workspace.library.item(.agent, "helper"))
        #expect(helper.has == ["alpha": .own, "beta": .shared])
        #expect(s.model.workspace.library.selectedAgent == "helper")
    }

    @Test func creatingARefusedNameChangesNothingAndSaysWhy() async throws {
        let s = try await make()
        defer { s.box.cleanup() }

        await s.model.libraryFiles.create(kind: .skill, name: "one", description: "x", model: "", tools: "", on: ["alpha"])

        #expect(s.model.toast?.contains("already there") == true)
        #expect(try String(contentsOf: s.cli.main.appendingPathComponent("skills/one/SKILL.md"), encoding: .utf8).contains("body one"))
    }

    @Test func editingSavesOnlyTheChangedFieldsAndBacksTheFileUp() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let lib = s.model.workspace.library
        let file = s.cli.main.appendingPathComponent("agents/reviewer.md")

        lib.update(.agent, "reviewer") {
            $0.desc = "Reviews carefully"
            $0.prompt = "You review every change."
        }
        s.model.libraryFiles.scheduleSave(.agent, "reviewer")
        await waitUntil { (try? String(contentsOf: file, encoding: .utf8))?.contains("carefully") == true }

        let parsed = parseFrontMatter(try String(contentsOf: file, encoding: .utf8))
        #expect(parsed["description"] == "Reviews carefully")
        #expect(parsed["color"] == "blue")
        #expect(parsed["model"] == "opus")
        #expect(parsed.body == "You review every change.")
        await waitUntil { !s.model.libraryFiles.isSaving }
        let stamps = try FileManager.default.contentsOfDirectory(atPath: s.box.backups.path)
        let stamp = try #require(stamps.first { $0.hasSuffix("library-edit") })
        let manifest = try JSONDecoder().decode(
            BackupManifest.self, from: Data(contentsOf: s.box.backups.appendingPathComponent(stamp + "/manifest.json"))
        )
        let saved = try #require(manifest.refreshed.first)
        #expect(try String(contentsOfFile: saved.backup, encoding: .utf8).contains("Reviews code"))
    }

    @Test func aSecondEditInTheSameBurstKeepsTheFirstBackup() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let lib = s.model.workspace.library
        let file = s.cli.main.appendingPathComponent("agents/reviewer.md")

        lib.update(.agent, "reviewer") { $0.desc = "One" }
        s.model.libraryFiles.scheduleSave(.agent, "reviewer")
        await waitUntil { (try? String(contentsOf: file, encoding: .utf8))?.contains("description: One") == true }
        await waitUntil { !s.model.libraryFiles.isSaving }
        lib.update(.agent, "reviewer") { $0.desc = "Two" }
        s.model.libraryFiles.scheduleSave(.agent, "reviewer")
        await waitUntil { (try? String(contentsOf: file, encoding: .utf8))?.contains("description: Two") == true }
        await waitUntil { !s.model.libraryFiles.isSaving }

        let stamps = try FileManager.default.contentsOfDirectory(atPath: s.box.backups.path).filter { $0.hasSuffix("library-edit") }
        #expect(stamps.count == 1)
        let manifest = try JSONDecoder().decode(
            BackupManifest.self, from: Data(contentsOf: s.box.backups.appendingPathComponent(stamps[0] + "/manifest.json"))
        )
        #expect(try String(contentsOfFile: #require(manifest.refreshed.first).backup, encoding: .utf8).contains("Reviews code"))
    }

    @Test func duplicatingACommandCopiesItNextToTheOriginal() async throws {
        let s = try await make(commands: true)
        defer { s.box.cleanup() }
        let ship = try #require(s.model.workspace.library.item(.command, "ship"))

        await s.model.libraryFiles.duplicate(ship)

        #expect(FileManager.default.fileExists(atPath: s.cli.main.appendingPathComponent("commands/ship-copy.md").path))
        #expect(s.model.workspace.library.item(.command, "ship-copy") != nil)
    }

    @Test func commandsCannotBeShared() async throws {
        let s = try await make(commands: true)
        defer { s.box.cleanup() }
        let ship = try #require(s.model.workspace.library.item(.command, "ship"))

        await s.model.libraryFiles.share([ship], with: "beta")

        #expect(s.model.toast?.contains("cannot be shared") == true)
        #expect(!FileManager.default.fileExists(atPath: s.cli.copy.appendingPathComponent("commands").path))
    }

    @Test func readsEachAccountsInstructionsAndWhoReadsMains() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let lib = s.model.workspace.library

        #expect(lib.claudeMd["alpha"] == "main rules\n")
        #expect(lib.instructionMode["alpha"] == .own)
        #expect(lib.claudeMd["beta"] == "beta rules\n")
        #expect(lib.instructionMode["beta"] == .own)
        #expect(s.model.libraryFiles.instructionsPath("beta") == s.cli.copy.appendingPathComponent("CLAUDE.md").path)
    }

    @Test func savingInstructionsBacksUpAndUndoRestores() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let file = s.cli.copy.appendingPathComponent("CLAUDE.md")

        let ok = await s.model.libraryFiles.saveInstructions("beta", text: "new rules\n", message: "Saved")

        #expect(ok)
        #expect(try String(contentsOf: file, encoding: .utf8) == "new rules\n")
        #expect(s.model.workspace.library.claudeMd["beta"] == "new rules\n")
        s.model.runToastAction()
        await waitUntil { (try? String(contentsOf: file, encoding: .utf8)) == "beta rules\n" }
        #expect(try String(contentsOf: file, encoding: .utf8) == "beta rules\n")
    }

    @Test func sharingInstructionsLinksMainsFileAndMakingItsOwnCopiesBack() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let file = s.cli.copy.appendingPathComponent("CLAUDE.md")

        await s.model.libraryFiles.shareInstructions("beta")
        #expect(isLink(file))
        #expect(s.model.workspace.library.instructionMode["beta"] == .shared)
        #expect(s.model.workspace.library.claudeMd["beta"] == "main rules\n")
        #expect(s.box.trashedNames().contains("CLAUDE.md"))

        // A shared account cannot be saved through: Main's file would change.
        let refused = await s.model.libraryFiles.saveInstructions("beta", text: "x", message: "Saved")
        #expect(!refused)
        #expect(try String(contentsOf: s.cli.main.appendingPathComponent("CLAUDE.md"), encoding: .utf8) == "main rules\n")

        let ok = await s.model.libraryFiles.makeInstructionsOwn("beta")
        #expect(ok)
        #expect(!isLink(file))
        #expect(try String(contentsOf: file, encoding: .utf8) == "main rules\n")
        #expect(s.model.workspace.library.instructionMode["beta"] == .own)
    }

    @Test func aRunningClaudeStopsSharingInstructions() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        s.lister.set([s.box.processLine(for: s.cli.beta)])

        await s.model.libraryFiles.shareInstructions("beta")

        #expect(s.model.toast?.hasPrefix("Quit Beta first") == true)
        #expect(!isLink(s.cli.copy.appendingPathComponent("CLAUDE.md")))
    }
}

@Suite struct RealLibraryItemsTests {
    @Test func displayValuesRoundTrip() {
        #expect(RealLibrary.displayModel("claude-opus-4-1") == "Opus")
        #expect(RealLibrary.displayModel("") == "Inherit")
        #expect(RealLibrary.displayModel("claude-x-9") == "claude-x-9")
        #expect(RealLibrary.fileModel("claude-x-9") == "claude-x-9")
        #expect(RealLibrary.fileModel("Inherit") == nil)
        #expect(RealLibrary.fileModel("Haiku") == "haiku")
        #expect(RealLibrary.displayTools("  ") == "All tools")
        #expect(RealLibrary.fileTools("All tools") == nil)
    }

    @Test func updatedTextChangesOnlyWhatTheOwnerChanged() {
        var item = LibraryItem(id: "a", kind: .agent, name: "a", desc: "Same", has: [:])
        item.model = "Opus"
        item.tools = "All tools"
        item.prompt = "Body\n"
        let current = "---\nname: a\ndescription: Same\nmodel: claude-opus-4-1\n---\nBody\n"
        #expect(RealLibrary.updatedText(current: current, item: item) == nil)

        item.tools = "Read, Grep"
        let changed = RealLibrary.updatedText(current: current, item: item)
        #expect(changed.map { parseFrontMatter($0)["tools"] } == "Read, Grep")
        #expect(changed?.contains("model: claude-opus-4-1") == true)
    }

    @Test func aCommandKeepsItsAllowedToolsKey() {
        var item = LibraryItem(id: "c", kind: .command, name: "/c", desc: "D", has: [:])
        item.tools = "Bash(git status:*)"
        item.prompt = "Do it\n"
        let text = RealLibrary.updatedText(current: "---\ndescription: D\n---\nDo it\n", item: item)
        #expect(text.map { parseFrontMatter($0)["allowed-tools"] } == "Bash(git status:*)")
    }

    @Test func daysReadAsWords() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(RealLibrary.day(now, now: now) == "Today")
        #expect(RealLibrary.day(now.addingTimeInterval(-86_400), now: now) == "Yesterday")
        #expect(RealLibrary.day(now.addingTimeInterval(-3 * 86_400), now: now) == "3 days ago")
        #expect(RealLibrary.day(nil, now: now) == "Unknown")
    }

    @Test func pathsUnderTheHomeFolderAreAbbreviated() {
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(RealLibrary.abbreviated("/Users/someone/.claude/skills/x", home: home) == "~/.claude/skills/x")
        #expect(RealLibrary.abbreviated("/opt/x", home: home) == "/opt/x")
    }
}
