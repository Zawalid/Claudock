import Foundation
import Testing
@testable import ClaudeAccountsCore

/// A temp sandbox: a main CLI folder, a second account's CLI folder, a backup root and a fake trash. Nothing here
/// touches the real home folder.
private struct LibraryBox {
    let base: URL
    var main: URL { base.appendingPathComponent("main-cli", isDirectory: true) }
    var cli: URL { base.appendingPathComponent("second-cli", isDirectory: true) }
    var backups: URL { base.appendingPathComponent("backups", isDirectory: true) }
    var home: URL { base.appendingPathComponent("home", isDirectory: true) }

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-tests-\(UUID().uuidString)", isDirectory: true)
        for dir in [main, cli, backups, home] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func cleanUp() { try? FileManager.default.removeItem(at: base) }

    var mainCopy: AccountCopy {
        AccountCopy(id: "main", label: "Main", badge: "M", isDefault: true, dataDir: "/x/main", cliConfigDir: main.path)
    }

    var second: AccountCopy {
        AccountCopy(id: "second", label: "Second", badge: "S", isDefault: false, dataDir: "/x/second", cliConfigDir: cli.path)
    }

    func put(_ folder: URL, _ path: String, _ text: String) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func link(_ folder: URL, _ path: String, to target: URL) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
    }

    func session(_ label: String = "test") throws -> BackupSession {
        try BackupSession(root: backups, label: label)
    }
}

@Suite struct FrontMatterTests {
    @Test func readsFieldsAndBody() {
        let parsed = parseFrontMatter("---\nname: review\ndescription: \"Reviews code\"\nmodel: opus\n---\n\nYou review.\n")
        #expect(parsed["name"] == "review")
        #expect(parsed["description"] == "Reviews code")
        #expect(parsed["model"] == "opus")
        #expect(parsed.body == "You review.\n")
    }

    @Test func foldedAndContinuedValuesAreJoined() {
        let parsed = parseFrontMatter("---\ndescription: >\n  Use when the\n  task fits.\ntools: Read, Grep\n---\nbody")
        #expect(parsed["description"] == "Use when the task fits.")
        #expect(parsed["tools"] == "Read, Grep")
    }

    @Test func noBlockMeansNoFieldsAndTheWholeTextIsTheBody() {
        let parsed = parseFrontMatter("# Just text\n---\nnot a block")
        #expect(parsed.fields.isEmpty)
        #expect(parsed.body == "# Just text\n---\nnot a block")
    }

    @Test func anUnclosedBlockIsNotABlock() {
        #expect(parseFrontMatter("---\nname: x\nno end").fields.isEmpty)
    }

    @Test func windowsLineEndingsAndABomAreHandled() {
        let parsed = parseFrontMatter("\u{FEFF}---\r\nname: x\r\ndescription: y\r\n---\r\nbody")
        #expect(parsed["description"] == "y")
        #expect(parsed.body == "body")
    }

    @Test func nameValidation() {
        for good in ["code-reviewer", "apply_job", "Skill 2", "v1.2"] { #expect(isValidLibraryName(good)) }
        for bad in ["", ".", "..", ".hidden", "a/b", "../x", "a\\b", "synced", "a\0b", "a:b", String(repeating: "x", count: 101)] {
            #expect(!isValidLibraryName(bad))
        }
    }
}

@Suite struct ReadLibraryTests {
    @Test func readsSkillsAgentsAndCommandsWithTheirDescriptions() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "skills/alpha/SKILL.md", "---\ndescription: First skill\n---\nbody")
        try box.put(box.main, "skills/beta/SKILL.md", "no front matter")
        try box.put(box.main, "skills/notes.txt", "a stray file")
        try box.put(box.main, "skills/.DS_Store", "x")
        try box.put(box.main, "agents/reviewer.md", "---\nname: reviewer\ndescription: Reviews\nmodel: opus\ntools: Read, Grep\n---\nYou review.")
        try box.put(box.main, "agents/readme.txt", "not an agent")
        try box.put(box.main, "commands/ship.md", "---\ndescription: Ship it\n---\nDo it")

        let library = readLibrary(for: box.mainCopy, main: box.mainCopy, home: box.home)

        #expect(library.cliFolder == box.main.path)
        #expect(library.skills.map(\.name) == ["alpha", "beta"])
        #expect(library.skills.first?.description == "First skill")
        #expect(library.skills.last?.description == "")
        #expect(library.agents.map(\.name) == ["reviewer"])
        #expect(library.agents.first?.model == "opus")
        #expect(library.agents.first?.tools == "Read, Grep")
        #expect(library.agents.first?.prompt == "You review.")
        #expect(library.commands.map(\.name) == ["ship"])
        #expect(library.commands.first?.description == "Ship it")
        #expect(library.skillStates.isEmpty)
    }

    @Test func aSecondAccountSeesWhatIsSharedAndWhatIsItsOwn() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "skills/alpha/SKILL.md", "---\ndescription: A\n---")
        try box.put(box.main, "skills/beta/SKILL.md", "---\ndescription: B\n---")
        try box.link(box.cli, "skills/alpha", to: box.main.appendingPathComponent("skills/alpha"))
        try box.put(box.cli, "skills/mine/SKILL.md", "---\ndescription: Mine\n---")
        try box.link(box.cli, "agents", to: box.main.appendingPathComponent("agents"))
        try box.put(box.main, "agents/reviewer.md", "---\ndescription: R\n---\nbody")

        let library = readLibrary(for: box.second, main: box.mainCopy, home: box.home)

        #expect(library.skills.map(\.name) == ["alpha", "mine"])
        #expect(library.skills.first?.isLink == true)
        #expect(library.skillStates["alpha"] == .shared)
        #expect(library.skillStates["mine"] == .fresh)
        #expect(library.skillStates["beta"] == .absent)
        #expect(library.agentsFolder == .sharedWithMain)
        #expect(library.agents.map(\.name) == ["reviewer"])
        #expect(library.commandsFolder == .absent)
    }

    @Test func aBrokenLinkIsReportedAsBroken() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.link(box.cli, "skills/gone", to: box.base.appendingPathComponent("nowhere"))

        let library = readLibrary(for: box.second, main: box.mainCopy, home: box.home)

        #expect(library.skills.map(\.name) == ["gone"])
        #expect(library.skills.first?.isBroken == true)
    }

    @Test func anAccountWithoutACLIFolderHasNoLibrary() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        var bare = box.second
        bare.cliConfigDir = nil

        let library = readLibrary(for: bare, main: box.mainCopy, home: box.home)

        #expect(library.cliFolder == nil)
        #expect(library.skills.isEmpty)
    }

    @Test func readingChangesNothing() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "skills/alpha/SKILL.md", "x")
        try box.put(box.main, "agents/a.md", "x")
        func snapshot() -> [String] {
            let walker = FileManager.default.enumerator(atPath: box.base.path)
            return (walker?.allObjects as? [String] ?? []).sorted()
        }
        let before = snapshot()
        _ = readLibrary(for: box.mainCopy, main: box.mainCopy, home: box.home)
        _ = readLibrary(for: box.second, main: box.mainCopy, home: box.home)
        #expect(snapshot() == before)
    }
}

@Suite struct LibraryWriteTests {
    @Test func creatingASkillWritesItAndRecordsItForUndo() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        let backup = try box.session()

        try createSkill(name: "release-notes", text: newSkillText(name: "release-notes", description: "Writes notes"), in: box.second, backup: backup, home: box.home)
        try backup.finish()

        let text = try String(contentsOf: box.cli.appendingPathComponent("skills/release-notes/SKILL.md"), encoding: .utf8)
        #expect(parseFrontMatter(text)["description"] == "Writes notes")
        let manifest = try JSONDecoder().decode(BackupManifest.self, from: Data(contentsOf: backup.directory.appendingPathComponent("manifest.json")))
        #expect(manifest.added == [box.cli.appendingPathComponent("skills/release-notes").path])
    }

    @Test func creatingRefusesATakenNameAndBadNames() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.cli, "skills/taken/SKILL.md", "keep me")
        let backup = try box.session()

        #expect(throws: LibraryError.alreadyThere("taken")) {
            try createSkill(name: "taken", text: "x", in: box.second, backup: backup, home: box.home)
        }
        for bad in ["../escape", ".hidden", "a/b", ""] {
            #expect(throws: LibraryError.invalidName(bad)) {
                try createSkill(name: bad, text: "x", in: box.second, backup: backup, home: box.home)
            }
        }
        #expect(try String(contentsOf: box.cli.appendingPathComponent("skills/taken/SKILL.md"), encoding: .utf8) == "keep me")
        #expect(!FileManager.default.fileExists(atPath: box.base.appendingPathComponent("escape").path))
    }

    @Test func creatingIntoALinkedFolderIsRefused() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "agents/x.md", "x")
        try box.link(box.cli, "agents", to: box.main.appendingPathComponent("agents"))
        let backup = try box.session()

        #expect(throws: LibraryError.folderIsLinked("agents")) {
            try createMarkdownEntry(folder: "agents", name: "new", text: "x", in: box.second, backup: backup, home: box.home)
        }
        #expect(!FileManager.default.fileExists(atPath: box.main.appendingPathComponent("agents/new.md").path))
    }

    @Test func savingAnAgentBacksTheOldFileUpFirst() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.cli, "agents/helper.md", "old text")
        let path = box.cli.appendingPathComponent("agents/helper.md").path
        let backup = try box.session()

        try saveMarkdownEntry(at: path, text: "new text", backup: backup)
        try backup.finish()

        #expect(try String(contentsOfFile: path, encoding: .utf8) == "new text")
        let manifest = try JSONDecoder().decode(BackupManifest.self, from: Data(contentsOf: backup.directory.appendingPathComponent("manifest.json")))
        let saved = try #require(manifest.refreshed.first)
        #expect(saved.path == path)
        #expect(try String(contentsOfFile: saved.backup, encoding: .utf8) == "old text")
    }

    @Test func savingAMissingFileOrAFolderIsRefusedAndChangesNothing() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.cli, "agents/dir/inner.md", "x")
        let backup = try box.session()

        #expect(throws: LibraryError.missing("gone.md")) {
            try saveMarkdownEntry(at: box.cli.appendingPathComponent("agents/gone.md").path, text: "x", backup: backup)
        }
        #expect(throws: LibraryError.self) {
            try saveMarkdownEntry(at: box.cli.appendingPathComponent("agents/dir").path, text: "x", backup: backup)
        }
        #expect(!FileManager.default.fileExists(atPath: box.cli.appendingPathComponent("agents/gone.md").path))
    }

    @Test func aSavedAgentCanBeUndoneWithTheEngineUndo() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.cli, "agents/helper.md", "old text")
        let path = box.cli.appendingPathComponent("agents/helper.md").path
        let backup = try box.session("library")
        try saveMarkdownEntry(at: path, text: "new text", backup: backup)
        try createMarkdownEntry(folder: "commands", name: "ship", text: "x", in: box.second, backup: backup, home: box.home)
        try backup.finish()
        let trash = box.base.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)

        let report = try undo(
            stamp: backup.stamp, root: box.backups, running: RunningCopies(lister: FixedLister(output: [])), copies: [box.second],
            remover: { url in try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent)) }
        )

        #expect(report.failed == 0)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "old text")
        #expect(!FileManager.default.fileExists(atPath: box.cli.appendingPathComponent("commands/ship.md").path))
    }

    @Test func copyingASkillLeavesTheSourceAndRefusesATakenName() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "skills/alpha/SKILL.md", "---\ndescription: A\n---")
        try box.put(box.main, "skills/alpha/notes/more.md", "more")
        try box.put(box.cli, "skills/beta/SKILL.md", "mine")
        try box.put(box.main, "skills/beta/SKILL.md", "main's")
        let backup = try box.session()

        try copySkill(named: "alpha", from: box.mainCopy, to: box.second, backup: backup, home: box.home)

        #expect(FileManager.default.fileExists(atPath: box.cli.appendingPathComponent("skills/alpha/notes/more.md").path))
        #expect(FileManager.default.fileExists(atPath: box.main.appendingPathComponent("skills/alpha/SKILL.md").path))
        #expect(throws: LibraryError.alreadyThere("beta")) {
            try copySkill(named: "beta", from: box.mainCopy, to: box.second, backup: backup, home: box.home)
        }
        #expect(try String(contentsOf: box.cli.appendingPathComponent("skills/beta/SKILL.md"), encoding: .utf8) == "mine")
    }

    @Test func copyingASharedSkillMakesARealFolder() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "skills/alpha/SKILL.md", "x")
        try box.link(box.cli, "skills/alpha-link", to: box.main.appendingPathComponent("skills/alpha"))
        // Copy from the second account's linked entry into a third folder: the copy is a real folder, not a link.
        let third = AccountCopy(id: "third", label: "Third", badge: "T", isDefault: false, dataDir: "/x/t", cliConfigDir: box.base.appendingPathComponent("third-cli").path)
        let backup = try box.session()

        try copySkill(named: "alpha-link", from: box.second, to: third, backup: backup, home: box.home)

        let copied = box.base.appendingPathComponent("third-cli/skills/alpha-link").path
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: copied)) == nil)
        #expect(FileManager.default.fileExists(atPath: copied + "/SKILL.md"))
    }

    @Test func trashingALinkRemovesTheLinkOnlyAndNeverTouchesTheTarget() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "skills/alpha/SKILL.md", "x")
        try box.link(box.cli, "skills/alpha", to: box.main.appendingPathComponent("skills/alpha"))
        var trashed: [URL] = []

        try trashLibraryEntry(kind: "skills", name: "alpha", in: box.second, remover: { trashed.append($0) }, home: box.home)

        #expect(trashed.map(\.path) == [box.cli.appendingPathComponent("skills/alpha").path])
        #expect(FileManager.default.fileExists(atPath: box.main.appendingPathComponent("skills/alpha/SKILL.md").path))
    }

    @Test func trashingRefusesBadNamesAndLinkedFolders() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "agents/x.md", "x")
        try box.link(box.cli, "agents", to: box.main.appendingPathComponent("agents"))
        var trashed: [URL] = []

        #expect(throws: LibraryError.invalidName("../x")) {
            try trashLibraryEntry(kind: "skills", name: "../x", in: box.second, remover: { trashed.append($0) }, home: box.home)
        }
        #expect(throws: LibraryError.folderIsLinked("agents")) {
            try trashLibraryEntry(kind: "agents", name: "x", in: box.second, remover: { trashed.append($0) }, home: box.home)
        }
        #expect(throws: LibraryError.missing("nothing")) {
            try trashLibraryEntry(kind: "skills", name: "nothing", in: box.second, remover: { trashed.append($0) }, home: box.home)
        }
        #expect(trashed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: box.main.appendingPathComponent("agents/x.md").path))
    }
}

@Suite struct RewriteFrontMatterTests {
    @Test func replacesAddsAndRemovesFieldsAndKeepsTheRest() {
        let original = "---\nname: review\ndescription: >\n  Old text\n  over two lines\ncolor: blue\nmodel: opus\n---\n\nYou review.\n"
        let result = rewriteFrontMatter(in: original, set: [("description", "New text"), ("model", nil), ("tools", "Read, Grep")])
        let parsed = parseFrontMatter(result)
        #expect(parsed["description"] == "New text")
        #expect(parsed["model"] == nil)
        #expect(parsed["tools"] == "Read, Grep")
        #expect(parsed["color"] == "blue")
        #expect(parsed["name"] == "review")
        #expect(parsed.body == "You review.\n")
        #expect(!result.contains("over two lines"))
    }

    @Test func leavesTheBodyUntouchedWhenNoBodyIsGiven() {
        let original = "---\nname: x\n---\nline one\n\nline two\n"
        let result = rewriteFrontMatter(in: original, set: [("name", "y")])
        #expect(result == "---\nname: y\n---\nline one\n\nline two\n")
    }

    @Test func aGivenBodyReplacesTheOldOneAndSurvivesAReread() {
        let result = rewriteFrontMatter(in: "---\nname: x\n---\nold", set: [], body: "\nstarts blank\nsecond")
        #expect(parseFrontMatter(result).body == "\nstarts blank\nsecond")
        #expect(parseFrontMatter(result)["name"] == "x")
    }

    @Test func aFileWithoutFrontMatterGetsABlock() {
        let result = rewriteFrontMatter(in: "Just the prompt.", set: [("description", "Helps")], body: "Just the prompt.")
        let parsed = parseFrontMatter(result)
        #expect(parsed["description"] == "Helps")
        #expect(parsed.body == "Just the prompt.")
    }

    @Test func awkwardValuesRoundTrip() {
        for value in ["Uses: a colon", "\"quoted\" start", "# hash", "- dash", "ends with:", "back\\slash \"q\"", "plain text", ""] {
            let result = rewriteFrontMatter(in: "---\nname: x\n---\nbody", set: [("description", value)])
            #expect(parseFrontMatter(result)["description"] == value, "value: \(value)")
        }
    }

    @Test func aMultiLineValueBecomesOneLine() {
        let result = rewriteFrontMatter(in: "---\nname: x\n---\nbody", set: [("description", "one\ntwo")])
        #expect(parseFrontMatter(result)["description"] == "one two")
    }
}

@Suite struct ImportSkillTests {
    @Test func copiesAFolderWithASkillFileAndLeavesTheSource() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        let source = box.base.appendingPathComponent("downloads/pdf-forms", isDirectory: true)
        try box.put(source, "SKILL.md", "---\ndescription: Forms\n---")
        try box.put(source, "scripts/fill.py", "print(1)")
        let backup = try box.session()

        try importSkillFolder(from: source, as: "pdf-forms", into: box.second, backup: backup, home: box.home)

        #expect(FileManager.default.fileExists(atPath: box.cli.appendingPathComponent("skills/pdf-forms/scripts/fill.py").path))
        #expect(FileManager.default.fileExists(atPath: source.appendingPathComponent("SKILL.md").path))
    }

    @Test func refusesAFolderWithoutASkillFileAndATakenName() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        let source = box.base.appendingPathComponent("plain", isDirectory: true)
        try box.put(source, "readme.txt", "x")
        try box.put(box.cli, "skills/taken/SKILL.md", "x")
        let good = box.base.appendingPathComponent("good", isDirectory: true)
        try box.put(good, "SKILL.md", "x")
        let backup = try box.session()

        #expect(throws: LibraryError.notASkill(source.path)) {
            try importSkillFolder(from: source, as: "plain", into: box.second, backup: backup, home: box.home)
        }
        #expect(throws: LibraryError.alreadyThere("taken")) {
            try importSkillFolder(from: good, as: "taken", into: box.second, backup: backup, home: box.home)
        }
        #expect(!FileManager.default.fileExists(atPath: box.cli.appendingPathComponent("skills/plain").path))
    }
}

@Suite struct InstructionFilesTests {
    @Test func readsOwnSharedAndMissingFiles() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "CLAUDE.md", "main rules\n")

        let main = readInstructions(for: box.mainCopy, main: box.mainCopy, home: box.home)
        #expect(main.state == .fresh)
        #expect(main.text == "main rules\n")
        #expect(main.path == box.main.appendingPathComponent("CLAUDE.md").path)

        #expect(readInstructions(for: box.second, main: box.mainCopy, home: box.home).state == .absent)

        try box.link(box.cli, "CLAUDE.md", to: box.main.appendingPathComponent("CLAUDE.md"))
        let shared = readInstructions(for: box.second, main: box.mainCopy, home: box.home)
        #expect(shared.state == .shared)
        #expect(shared.text == "main rules\n")
    }

    @Test func aBrokenLinkAndNoCLIFolder() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.link(box.cli, "CLAUDE.md", to: box.base.appendingPathComponent("nowhere"))
        #expect(readInstructions(for: box.second, main: box.mainCopy, home: box.home).state == .broken)
        var bare = box.second
        bare.cliConfigDir = nil
        let none = readInstructions(for: bare, main: box.mainCopy, home: box.home)
        #expect(none.path == nil)
    }

    @Test func savingBacksUpTheOldFileAndCreatesAMissingOne() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "CLAUDE.md", "old\n")
        let backup = try box.session()

        try saveInstructions(text: "new\n", in: box.mainCopy, backup: backup, home: box.home)
        try saveInstructions(text: "fresh\n", in: box.second, backup: backup, home: box.home)
        try backup.finish()

        #expect(try String(contentsOf: box.main.appendingPathComponent("CLAUDE.md"), encoding: .utf8) == "new\n")
        #expect(try String(contentsOf: box.cli.appendingPathComponent("CLAUDE.md"), encoding: .utf8) == "fresh\n")
        let manifest = try JSONDecoder().decode(BackupManifest.self, from: Data(contentsOf: backup.directory.appendingPathComponent("manifest.json")))
        #expect(manifest.added == [box.cli.appendingPathComponent("CLAUDE.md").path])
        #expect(try String(contentsOfFile: #require(manifest.refreshed.first).backup, encoding: .utf8) == "old\n")
    }

    @Test func savingThroughALinkIsRefusedAndMainIsUntouched() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "CLAUDE.md", "main rules\n")
        try box.link(box.cli, "CLAUDE.md", to: box.main.appendingPathComponent("CLAUDE.md"))
        let backup = try box.session()

        #expect(throws: LibraryError.readsMains("CLAUDE.md")) {
            try saveInstructions(text: "x", in: box.second, backup: backup, home: box.home)
        }
        #expect(try String(contentsOf: box.main.appendingPathComponent("CLAUDE.md"), encoding: .utf8) == "main rules\n")
    }
}

@Suite struct SessionFilesTests {
    private func record(_ id: String, cli: String, cwd: String, title: String? = "T", activity: Int, archived: Bool = false, env: String? = nil) -> String {
        var object: [String: Any] = ["sessionId": "local_\(id)", "cliSessionId": cli, "cwd": cwd, "lastActivityAt": activity, "isArchived": archived]
        if let title { object["title"] = title }
        if let env { object["envScopeId"] = env }
        return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private func transcript(_ box: LibraryBox, project: String, id: String, lines: [String]) throws {
        try box.put(box.main, "projects/\(project)/\(id).jsonl", lines.joined(separator: "\n") + "\n")
    }

    private func accounts(_ box: LibraryBox) -> (main: AccountCopy, second: AccountCopy) {
        var main = box.mainCopy
        main.dataDir = box.base.appendingPathComponent("Alpha").path
        var second = box.second
        second.dataDir = box.base.appendingPathComponent("Beta").path
        return (main, second)
    }

    @Test func joinsRecordsAcrossAccountsAndKeepsTheNewest() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        let (main, second) = accounts(box)
        let cwd = box.base.appendingPathComponent("work/app").path
        try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
        try box.put(box.base, "Alpha/claude-code-sessions/a/o/local_one.json", record("one", cli: "cli-new", cwd: cwd, activity: 2000))
        try box.put(box.base, "Alpha/claude-code-sessions/a/o/local_two.json", record("two", cli: "cli-two", cwd: cwd, activity: 900))
        try box.put(box.base, "Alpha/claude-code-sessions/a/o/local_gone.json", record("gone", cli: "cli-g", cwd: cwd, activity: 5, archived: true))
        try box.put(box.base, "Alpha/claude-code-sessions/a/o/local_remote.json", record("remote", cli: "cli-r", cwd: cwd, activity: 5, env: "cloud"))
        try box.put(box.base, "Beta/claude-code-sessions/b/o/local_one.json", record("one", cli: "cli-old", cwd: cwd, activity: 1000))
        try transcript(box, project: "-app", id: "cli-new", lines: [])
        let eligible = EligibilityContext(transcriptExists: { _ in true }, dirExists: { _ in true })

        let found = scanSessions(accounts: [main, second], home: box.home, eligibility: eligible, cache: TranscriptStatsCache())

        #expect(found.map(\.fileName) == ["local_one.json", "local_two.json"])
        let one = try #require(found.first)
        #expect(one.holders == ["main", "second"])
        #expect(one.cliSessionId == "cli-new")
        #expect(one.activity == ["main": 2000, "second": 1000])
        #expect(one.bringable)
        #expect(one.transcript == box.main.appendingPathComponent("projects/-app/cli-new.jsonl").resolvingSymlinksInPath().path)
        #expect(found[1].holders == ["main"])
    }

    @Test func aSessionWithoutATranscriptIsNotBringable() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        let (main, second) = accounts(box)
        let cwd = box.base.path
        try box.put(box.base, "Alpha/claude-code-sessions/a/o/local_x.json", record("x", cli: "cli-x", cwd: cwd, activity: 1))
        let eligible = EligibilityContext(transcriptExists: { _ in false }, dirExists: { _ in true })

        let found = scanSessions(accounts: [main, second], home: box.home, eligibility: eligible, cache: TranscriptStatsCache())

        #expect(found.count == 1)
        #expect(!found[0].bringable)
        #expect(found[0].transcript == nil)
    }

    @Test func statsCountMessagesTokensFilesAndCommits() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        let lines = [
            #"{"type":"user","timestamp":"2026-01-01T10:00:00.000Z","gitBranch":"feat/x","message":{"role":"user","content":"Fix the export"}}"#,
            #"{"type":"assistant","timestamp":"2026-01-01T10:05:00.000Z","message":{"model":"claude-opus-4-5-20251101","usage":{"input_tokens":100,"output_tokens":50},"content":[{"type":"text","text":"On it"},{"type":"tool_use","name":"Edit","input":{"file_path":"/p/a.swift"}},{"type":"tool_use","name":"Bash","input":{"command":"git commit -m x"}}]}}"#,
            #"{"type":"user","timestamp":"2026-01-01T10:06:00.000Z","message":{"role":"user","content":[{"type":"tool_result","content":"ok"}]}}"#,
            #"{"type":"assistant","timestamp":"2026-01-01T10:30:00.000Z","message":{"model":"claude-opus-4-5-20251101","usage":{"input_tokens":10,"output_tokens":5},"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/p/a.swift"}},{"type":"tool_use","name":"Write","input":{"file_path":"/p/b.swift"}}]}}"#,
            #"{"type":"user","isSidechain":true,"message":{"role":"user","content":"from a subagent"}}"#,
            #"{"type":"assistant","message":{"id":"m9","usage":{"input_tokens":1,"output_tokens":1},"content":[{"type":"thinking","thinking":"a"}]}}"#,
            #"{"type":"assistant","message":{"id":"m9","usage":{"input_tokens":1,"output_tokens":1},"content":[{"type":"text","text":"b"}]}}"#,
            "not json at all",
        ]
        try transcript(box, project: "-p", id: "c", lines: lines)

        let stats = readTranscriptStats(at: box.main.appendingPathComponent("projects/-p/c.jsonl"))

        #expect(stats.messages == 4)
        #expect(stats.tokens == 167)
        #expect(stats.prompt == "Fix the export")
        #expect(stats.branch == "feat/x")
        #expect(stats.model == "claude-opus-4-5-20251101")
        #expect(stats.changed == ["/p/a.swift", "/p/b.swift"])
        #expect(stats.commits == 1)
        #expect(stats.minutes == 30)
    }

    @Test func theCacheReusesNumbersUntilTheFileChanges() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try transcript(box, project: "-p", id: "c", lines: [#"{"type":"user","message":{"content":"one"}}"#])
        let url = box.main.appendingPathComponent("projects/-p/c.jsonl")
        let cache = TranscriptStatsCache()
        #expect(cache.stats(for: url).messages == 1)
        try transcript(box, project: "-p", id: "c", lines: [#"{"type":"user","message":{"content":"one"}}"#, #"{"type":"user","message":{"content":"two"}}"#])
        #expect(cache.stats(for: url).messages == 2)
    }

    @Test func theReadingViewFoldsToolsAndSkipsNoise() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        let lines = [
            #"{"type":"user","message":{"content":"<command-name>/clear</command-name>"}}"#,
            #"{"type":"user","message":{"content":"Hello"}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"/p/a.swift"}},{"type":"tool_use","name":"Grep","input":{"pattern":"foo"}}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"hmm"},{"type":"text","text":"Done."}]}}"#,
        ]
        try transcript(box, project: "-p", id: "c", lines: lines)

        let entries = readTranscript(at: box.main.appendingPathComponent("projects/-p/c.jsonl"))

        #expect(entries.map(\.role) == [.you, .tools, .claude])
        #expect(entries[1].text == "Read /p/a.swift, Grep foo")
        #expect(entries[2].text == "Done.")
    }

    @Test func modelNamesReadNicely() {
        #expect(prettyModelName("claude-opus-4-5-20251101") == "Opus 4.5")
        #expect(prettyModelName("claude-sonnet-4-20250514") == "Sonnet 4")
        #expect(prettyModelName("claude-3-5-sonnet-20241022") == "Sonnet 3.5")
        #expect(prettyModelName("claude-haiku-4-5") == "Haiku 4.5")
        #expect(prettyModelName("") == "Unknown")
    }

    @Test func projectsReportBranchLanguageAndInstructions() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        let folder = box.base.appendingPathComponent("proj")
        try box.put(folder, "Package.swift", "// swift")
        try box.put(folder, "CLAUDE.md", "# rules")
        try box.put(folder, ".git/HEAD", "ref: refs/heads/feat/thing\n")

        let info = scanProject(at: folder.path)
        #expect(info.exists && info.hasInstructions)
        #expect(info.language == "Swift")
        #expect(info.branch == "feat/thing")
        #expect(info.instructionsText == "# rules")
        #expect(info.servers.isEmpty)
        try box.put(folder, ".mcp.json", #"{"mcpServers":{"b":{"url":"https://x"},"a":{"command":"npx"},"c":{"type":"sse","url":"u"}}}"#)
        #expect(readProjectServers(at: folder.path) == [
            ProjectServerInfo(name: "a", transport: "stdio"), ProjectServerInfo(name: "b", transport: "http"), ProjectServerInfo(name: "c", transport: "sse"),
        ])
        #expect(scanProject(at: box.base.appendingPathComponent("missing").path).exists == false)

        try box.put(folder, ".git/HEAD", "0123456789abcdef\n")
        #expect(gitBranch(of: folder.path) == "0123456")
    }

    @Test func dirtyCountComesFromGit() throws {
        guard FileManager.default.fileExists(atPath: "/usr/bin/git") else { return }
        let box = try LibraryBox()
        defer { box.cleanUp() }
        let folder = box.base.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let init_ = Process()
        init_.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        init_.arguments = ["-C", folder.path, "init", "-q"]
        init_.environment = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null", "HOME": box.home.path, "PATH": "/usr/bin"]
        try init_.run()
        init_.waitUntilExit()
        try box.put(folder, "a.txt", "1")
        try box.put(folder, "b.txt", "2")

        #expect(gitDirtyCount(of: folder.path) == 2)
        #expect(gitDirtyCount(of: box.base.appendingPathComponent("not-a-repo").path) == 0)
    }

    @Test func projectInstructionsAreCreatedOnceAndNeverReplaced() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        let folder = box.base.appendingPathComponent("proj")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let backup = try box.session()

        try createProjectInstructions(in: folder.path, text: "# proj\n", backup: backup)
        #expect(try String(contentsOf: folder.appendingPathComponent("CLAUDE.md"), encoding: .utf8) == "# proj\n")
        #expect(throws: LibraryError.alreadyThere("CLAUDE.md")) {
            try createProjectInstructions(in: folder.path, text: "other", backup: backup)
        }
        #expect(throws: LibraryError.self) {
            try createProjectInstructions(in: box.base.appendingPathComponent("nope").path, text: "x", backup: backup)
        }
        #expect(try String(contentsOf: folder.appendingPathComponent("CLAUDE.md"), encoding: .utf8) == "# proj\n")
    }
}

@Suite struct PluginFilesTests {
    private func installed(_ box: LibraryBox, enabled: String = #"{"enabledPlugins":{"alpha@market":true,"beta@market":false},"theme":"dark"}"#) throws {
        try box.put(box.main, "settings.json", enabled)
        try box.put(box.main, "plugins/installed_plugins.json", #"""
        {"version":2,"plugins":{
          "alpha@market":[{"scope":"user","version":"1.2.0","installPath":"\#(box.main.path)/plugins/cache/market/alpha/1.2.0"}],
          "beta@market":[{"scope":"project","version":"0.1.0","installPath":"/x/beta"},{"scope":"user","version":"0.3.0","installPath":"/x/beta2"}],
          "old":{"version":"9","installPath":"/x/old"}}}
        """#)
        try box.put(box.main, "plugins/known_marketplaces.json", #"""
        {"market":{"source":{"source":"github","repo":"acme/plugins"},"installLocation":"\#(box.main.path)/plugins/marketplaces/market","lastUpdated":"2026-11-02T10:00:00.000Z"},
         "local":{"source":{"source":"directory","path":"/work/mine"}}}
        """#)
    }

    @Test func readsInstalledPluginsWithTheirSwitch() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try installed(box)

        let read = readAccountPlugins(for: box.mainCopy, home: box.home)

        #expect(read.installed.map(\.id) == ["alpha@market", "beta@market", "old"])
        #expect(read.installed.map(\.enabled) == [true, false, false])
        #expect(read.installed[0].name == "alpha" && read.installed[0].marketplace == "market" && read.installed[0].version == "1.2.0")
        // The user scope entry wins over the project one.
        #expect(read.installed[1].version == "0.3.0")
        #expect(read.installed[2].marketplace == "" && read.installed[2].version == "9")
        #expect(read.marketplaces.map(\.name) == ["local", "market"])
        #expect(read.marketplaces[1].source == "acme/plugins")
        #expect(read.marketplaces[1].lastUpdated != nil)
        #expect(read.marketplaces[0].source == "/work/mine")
        #expect(!read.settingsUnreadable)
    }

    @Test func anAccountWithNothingReadsAsEmpty() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        let read = readAccountPlugins(for: box.second, home: box.home)
        #expect(read.installed.isEmpty && read.marketplaces.isEmpty && read.servers.isEmpty)
    }

    @Test func serversKeepNamesOfVariablesNeverValues() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, ".claude.json", #"""
        {"oauthAccount":{"emailAddress":"x@y.z"},"mcpServers":{
          "notes":{"command":"npx","args":["-y","@acme/notes"],"env":{"API_KEY":"sk-secret","B":"2"}},
          "docs":{"type":"http","url":"https://mcp.example.com","headers":{"Authorization":"Bearer secret"}}}}
        """#)
        try box.put(box.home, ".claude.json", #"{"mcpServers":{"notes":{"command":"other"},"extra":{"url":"https://e"}}}"#)

        let servers = readUserMcpServers(for: box.mainCopy, home: box.home)

        #expect(servers.map(\.name) == ["docs", "extra", "notes"])
        let notes = try #require(servers.last)
        #expect(notes.command == "npx" && notes.args == ["-y", "@acme/notes"] && notes.envKeys == ["API_KEY", "B"])
        #expect(servers[0].transport == "http" && servers[0].url == "https://mcp.example.com")
        #expect(servers[1].transport == "http")
        #expect(servers[0].hasHeaders && !notes.hasHeaders)
        let dump = String(describing: servers)
        #expect(!dump.contains("sk-secret") && !dump.contains("Bearer"))
        #expect(readUserMcpServers(for: box.second, home: box.home).isEmpty)
    }

    @Test func marketplaceListingsAndPluginContents() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        let market = box.main.appendingPathComponent("plugins/marketplaces/market")
        try box.put(market, ".claude-plugin/marketplace.json", #"""
        {"name":"market","owner":{"name":"Acme"},"plugins":[
          {"name":"alpha","description":"Does alpha","version":"1.3.0","source":"./plugins/alpha","author":{"name":"Ann"}},
          {"name":"gamma","description":"Does gamma","source":{"source":"github","repo":"x/y"}}]}
        """#)
        try box.put(market, "plugins/alpha/.claude-plugin/plugin.json", #"{"name":"alpha","version":"1.3.0","description":"Does alpha","author":"Ann"}"#)
        try box.put(market, "plugins/alpha/skills/one/SKILL.md", "---\nname: one\n---\n")
        try box.put(market, "plugins/alpha/skills/notes.txt", "x")
        try box.put(market, "plugins/alpha/agents/helper.md", "x")
        try box.put(market, "plugins/alpha/commands/go.md", "x")
        try box.put(market, "plugins/alpha/.mcp.json", #"{"srv":{"command":"run"}}"#)

        let listing = readMarketplaceListing(KnownMarketplaceInfo(name: "market", source: "", location: market.path))

        #expect(listing.map(\.name) == ["alpha", "gamma"])
        #expect(listing[0].author == "Ann" && listing[0].version == "1.3.0")
        #expect(listing[1].author == "Acme" && listing[1].folder == nil)
        let contents = readPluginContents(at: try #require(listing[0].folder))
        #expect(contents.skills == ["one"] && contents.agents == ["helper"] && contents.commands == ["go"])
        #expect(contents.servers.map(\.name) == ["srv"])
        #expect(contents.version == "1.3.0" && !contents.isEmpty)
    }

    @Test func switchingAPluginChangesOnlyItsKeyAndCanBeUndone() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try installed(box)
        let session = try box.session()

        try setPluginEnabled("alpha@market", enabled: false, in: box.mainCopy, backup: session, home: box.home)
        try session.finish()

        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: box.main.appendingPathComponent("settings.json"))) as? [String: Any])
        #expect(object["theme"] as? String == "dark")
        let map = try #require(object["enabledPlugins"] as? [String: Bool])
        #expect(map == ["alpha@market": false, "beta@market": false])
        #expect(readAccountPlugins(for: box.mainCopy, home: box.home).installed.map(\.enabled) == [false, false, false])
        let report = try undo(
            stamp: session.stamp, root: box.backups, running: RunningCopies(lister: FixedLister(output: [])), copies: [box.mainCopy], remover: { _ in }
        )
        #expect(report.failed == 0)
        #expect(readAccountPlugins(for: box.mainCopy, home: box.home).installed.first?.enabled == true)
    }

    @Test func readsHowLongConversationsAreKept() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        #expect(readRetention(for: box.mainCopy, home: box.home) == .standard)
        for (text, expected) in [
            (#"{"theme":"dark"}"#, Retention.standard), (#"{"cleanupPeriodDays":90}"#, .days(90)), (#"{"cleanupPeriodDays":0}"#, .notValid),
            (#"{"cleanupPeriodDays":"30"}"#, .notValid), (#"{"cleanupPeriodDays":true}"#, .notValid), (#"{"cleanupPeriodDays":1.5}"#, .notValid),
            ("{ not json", .unreadable),
        ] {
            try box.put(box.main, "settings.json", text)
            #expect(readRetention(for: box.mainCopy, home: box.home) == expected, "\(text)")
        }
        let folderless = AccountCopy(id: "bare", label: "Bare", badge: "B", isDefault: false, dataDir: "/x/bare", cliConfigDir: nil)
        #expect(readRetention(for: folderless, home: box.home) == nil)
    }

    @Test func settingRetentionWritesOnlyThatKeyAndCanBeUndone() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "settings.json", #"{"theme":"dark"}"#)
        let file = box.main.appendingPathComponent("settings.json")
        let before = try Data(contentsOf: file)
        let session = try box.session()

        try setRetention(days: 365, in: box.mainCopy, backup: session, home: box.home)
        try session.finish()

        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(object["theme"] as? String == "dark")
        #expect(object["cleanupPeriodDays"] as? Int == 365)
        let report = try undo(
            stamp: session.stamp, root: box.backups, running: RunningCopies(lister: FixedLister(output: [])), copies: [box.mainCopy], remover: { _ in }
        )
        #expect(report.failed == 0)
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func goingBackToTheDefaultRemovesTheKeyAndWritesNothingWhenThereIsNone() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        let session = try box.session()

        #expect(try setRetention(days: nil, in: box.mainCopy, backup: session, home: box.home).changed.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: box.main.appendingPathComponent("settings.json").path))

        try box.put(box.main, "settings.json", #"{"cleanupPeriodDays":90,"theme":"dark"}"#)
        try setRetention(days: nil, in: box.mainCopy, backup: session, home: box.home)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: box.main.appendingPathComponent("settings.json"))) as? [String: Any])
        #expect(object.keys.sorted() == ["theme"])

        try box.put(box.main, "settings.json", "{ not json")
        #expect(throws: LibraryError.self) { try setRetention(days: 90, in: box.mainCopy, backup: session, home: box.home) }
        #expect(try String(contentsOf: box.main.appendingPathComponent("settings.json"), encoding: .utf8) == "{ not json")
    }

    @Test func switchingCreatesTheFileOnceAndRefusesBrokenOrLinkedFiles() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        let session = try box.session()

        try setPluginEnabled("p@m", enabled: true, in: box.second, backup: session, home: box.home)
        #expect(readAccountPlugins(for: box.second, home: box.home).settingsUnreadable == false)
        let created = try String(contentsOf: box.cli.appendingPathComponent("settings.json"), encoding: .utf8)
        #expect(created.contains(#""p@m" : true"#))

        try box.put(box.main, "settings.json", "{ not json")
        #expect(throws: LibraryError.self) { try setPluginEnabled("p@m", enabled: true, in: box.mainCopy, backup: session, home: box.home) }
        #expect(try String(contentsOf: box.main.appendingPathComponent("settings.json"), encoding: .utf8) == "{ not json")
        #expect(readAccountPlugins(for: box.mainCopy, home: box.home).settingsUnreadable)

        try FileManager.default.removeItem(at: box.cli.appendingPathComponent("settings.json"))
        try box.put(box.main, "settings.json", "{}")
        try box.link(box.cli, "settings.json", to: box.main.appendingPathComponent("settings.json"))
        #expect(throws: LibraryError.folderIsLinked("settings.json")) {
            try setPluginEnabled("p@m", enabled: true, in: box.second, backup: session, home: box.home)
        }
        #expect(try String(contentsOf: box.main.appendingPathComponent("settings.json"), encoding: .utf8) == "{}")
    }

    @Test func switchingASkillChangesOnlyItsKey() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "settings.json", #"{"theme":"dark","skillOverrides":{"other":"name-only"}}"#)
        let session = try box.session()
        func settings() throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: box.main.appendingPathComponent("settings.json"))) as? [String: Any])
        }

        try setSkillEnabled("notes", enabled: false, in: box.mainCopy, backup: session, home: box.home)
        #expect(try settings()["theme"] as? String == "dark")
        #expect(try settings()["skillOverrides"] as? [String: String] == ["other": "name-only", "notes": "off"])
        #expect(readSkillsOff(for: box.mainCopy, home: box.home) == ["notes"])

        // Back on removes the line, which is how Claude Code reads a skill as on.
        try setSkillEnabled("notes", enabled: true, in: box.mainCopy, backup: session, home: box.home)
        #expect(try settings()["skillOverrides"] as? [String: String] == ["other": "name-only"])
        #expect(readSkillsOff(for: box.mainCopy, home: box.home).isEmpty)

        // Switching on what was never off writes nothing.
        let result = try setSkillEnabled("new", enabled: true, in: box.mainCopy, backup: session, home: box.home)
        #expect(result.changed.isEmpty)
        #expect(throws: LibraryError.self) { try setSkillEnabled("../x", enabled: false, in: box.mainCopy, backup: session, home: box.home) }
    }
}

@Suite struct UsageFilesTests {
    private let now = Date()

    private func stamp(_ secondsAgo: Int) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: now.addingTimeInterval(-Double(secondsAgo)))
    }

    /// One transcript line of an answer.
    private func answer(_ id: String, input: Int = 10, output: Int = 20, cacheWrite: Int = 5, cacheRead: Int = 9_999, model: String = "claude-opus-4-5-20251101", ago: Int = 60, text: String = "hello") -> String {
        #"{"type":"assistant","timestamp":"\#(stamp(ago))","message":{"id":"\#(id)","model":"\#(model)","content":[{"type":"text","text":"\#(text)"}],"usage":{"input_tokens":\#(input),"output_tokens":\#(output),"cache_creation_input_tokens":\#(cacheWrite),"cache_read_input_tokens":\#(cacheRead)}}}"#
    }

    private func user(_ text: String) -> String {
        #"{"type":"user","timestamp":"\#(stamp(100))","message":{"role":"user","content":"\#(text)"}}"#
    }

    @Test func countsInputOutputAndCacheWritesOnceAnswerWithoutCacheReads() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        // The same answer written as three lines, one per block, and a person's message that is not an answer.
        try box.put(box.main, "projects/p/s1.jsonl", [user("q"), answer("m1"), answer("m1"), answer("m1"), answer("m2", output: 100)].joined(separator: "\n"))

        let records = scanUsage(accounts: [box.mainCopy], home: box.home, since: now.addingTimeInterval(-86_400), cache: UsageScanCache())

        #expect(records.count == 2)
        #expect(records.map(\.tokens).sorted() == [35, 115])
        #expect(records.allSatisfy { $0.account == "main" && $0.session == "s1" && $0.model == "claude-opus-4-5-20251101" })
    }

    @Test func keepsNoTextOfTheConversation() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "projects/p/s1.jsonl", answer("m1", text: "SECRET-PLAN-TEXT"))
        let records = scanUsage(accounts: [box.mainCopy], home: box.home, since: now.addingTimeInterval(-86_400), cache: UsageScanCache())
        #expect(!String(describing: records).contains("SECRET"))
        #expect(!String(describing: readUsageEntries(at: box.main.appendingPathComponent("projects/p/s1.jsonl"))).contains("SECRET"))
    }

    @Test func aCopyInAnotherAccountIsNotCountedTwiceAndMainKeepsWhatItMade() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        // Main made m1 and m2. Second got a copy, then continued it and made m3. Work-only answer m4 is Second's own.
        try box.put(box.main, "projects/p/s1.jsonl", [answer("m1"), answer("m2")].joined(separator: "\n"))
        try box.put(box.cli, "projects/p/s1.jsonl", [answer("m1"), answer("m2"), answer("m3")].joined(separator: "\n"))
        try box.put(box.cli, "projects/q/s2.jsonl", answer("m4"))

        // Second is listed first on purpose: the default account is still read first.
        let records = scanUsage(accounts: [box.second, box.mainCopy], home: box.home, since: now.addingTimeInterval(-86_400), cache: UsageScanCache())

        let byAccount = Dictionary(grouping: records, by: \.account).mapValues(\.count)
        #expect(byAccount == ["main": 2, "second": 2])
        #expect(Set(records.filter { $0.account == "second" }.map(\.session)) == ["s1", "s2"])
    }

    @Test func onlyTheWindowCountsAndOldFilesAreNotRead() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "projects/p/new.jsonl", [answer("a", ago: 60), answer("b", ago: 5 * 86_400)].joined(separator: "\n"))
        try box.put(box.main, "projects/p/old.jsonl", answer("c", ago: 40 * 86_400))
        let old = box.main.appendingPathComponent("projects/p/old.jsonl")
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-40 * 86_400)], ofItemAtPath: old.path)
        let cache = UsageScanCache()

        let records = scanUsage(accounts: [box.mainCopy], home: box.home, since: now.addingTimeInterval(-30 * 86_400), cache: cache)

        #expect(records.map(\.session).sorted() == ["new", "new"])
        #expect(cache.count == 1)
        let narrow = scanUsage(accounts: [box.mainCopy], home: box.home, since: now.addingTimeInterval(-86_400), cache: cache)
        #expect(narrow.count == 1)
    }

    @Test func subAgentFilesBelongToTheirConversationAndLinkedFoldersAreReadOnce() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "projects/p/s1.jsonl", answer("m1"))
        try box.put(box.main, "projects/p/s1/subagents/agent-1.jsonl", answer("m9"))
        // Second reads Main's project folder through a link.
        try box.link(box.cli, "projects/p", to: box.main.appendingPathComponent("projects/p"))

        let records = scanUsage(accounts: [box.mainCopy, box.second], home: box.home, since: now.addingTimeInterval(-86_400), cache: UsageScanCache())

        #expect(records.count == 2)
        #expect(Set(records.map(\.session)) == ["s1"])
        #expect(Set(records.map(\.account)) == ["main"])
    }

    @Test func anUnusedAccountAndBrokenLinesGiveNothing() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "projects/p/s1.jsonl", "not json \"output_tokens\"\n{\"type\":\"assistant\"}\n" + answer("z", input: 0, output: 0, cacheWrite: 0))
        #expect(scanUsage(accounts: [box.mainCopy, box.second], home: box.home, since: now.addingTimeInterval(-86_400), cache: UsageScanCache()).isEmpty)
    }

    @Test func theCSVQuotesWhatNeedsIt() {
        let text = usageCSV(rows: [("2026-12-20", "Main", 12), ("2026-12-20", "Work, Inc \"A\"", 3)])
        #expect(text == "date,account,tokens_thousands\n2026-12-20,Main,12\n2026-12-20,\"Work, Inc \"\"A\"\"\",3\n")
    }
}

@Suite struct TerminalSessionsTests {
    private func line(_ type: String, id: String = "", text: String, cwd: String = "/work/Mizzle", at: String = "2026-12-01T10:00:00.000Z") -> String {
        if type == "user" {
            return #"{"type":"user","timestamp":"\#(at)","cwd":"\#(cwd)","gitBranch":"main","message":{"role":"user","content":"\#(text)"}}"#
        }
        return #"{"type":"assistant","timestamp":"\#(at)","cwd":"\#(cwd)","message":{"id":"\#(id)","model":"claude-opus-4-5-20251101","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":1,"output_tokens":9}}}"#
    }

    private func scan(_ box: LibraryBox, _ accounts: [AccountCopy], recorded: [ScannedSession] = []) -> [ScannedSession] {
        scanTerminalSessions(accounts: accounts, home: box.home, recorded: recorded, cache: TranscriptStatsCache())
    }

    @Test func aTranscriptWithoutAnAppRecordIsListedWithItsFolderAndFirstPrompt() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "projects/-work-Mizzle/t1.jsonl", [line("user", text: "fix the blur"), line("assistant", id: "m1", text: "")].joined(separator: "\n"))

        let found = scan(box, [box.mainCopy, box.second])

        #expect(found.count == 1)
        let item = try #require(found.first)
        #expect(item.sessionId == "cli_t1" && item.cliSessionId == "t1" && item.cwd == "/work/Mizzle")
        #expect(item.holders == ["main"] && item.bringable == false && item.fileName.isEmpty)
        #expect(item.stats?.prompt == "fix the blur" && item.stats?.messages == 2)
    }

    @Test func aTranscriptTheAppAlreadyRecordsEmptyFilesAndSubAgentFilesAreLeftOut() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "projects/p/recorded.jsonl", line("user", text: "hello"))
        try box.put(box.main, "projects/p/empty.jsonl", #"{"type":"summary","summary":"x"}"#)
        try box.put(box.main, "projects/p/real.jsonl", line("user", text: "hello"))
        try box.put(box.main, "projects/p/real/subagents/agent-1.jsonl", line("user", text: "inner"))
        let record = ScannedSession(sessionId: "local_a", fileName: "local_a.json", title: nil, cwd: "/x", cliSessionId: "recorded", lastActivityAt: 1, holders: ["main"], activity: ["main": 1], cliIds: ["main": "recorded"])

        let found = scan(box, [box.mainCopy], recorded: [record])

        #expect(found.map(\.cliSessionId) == ["real"])
    }

    @Test func aFolderTwoAccountsShareCountsForBoth() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        try box.put(box.main, "projects/p/shared.jsonl", line("user", text: "hello"))
        try box.link(box.cli, "projects/p", to: box.main.appendingPathComponent("projects/p"))

        let found = scan(box, [box.mainCopy, box.second])

        #expect(found.count == 1)
        #expect(found.first?.holders == ["main", "second"])
    }
}

@Suite struct LimitHitsTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC") ?? .current
        return c
    }

    /// 2026-12-20 10:00 in Europe/Paris is 09:00 UTC.
    private var morning: Date { Date(timeIntervalSince1970: 1_797_757_200) }

    @Test func readsTheWindowAndTheResetOfEachWording() throws {
        let session = parseLimitHit(text: "You've hit your session limit · resets 3:45pm (UTC)", at: morning)
        #expect(session?.kind == .five)
        let at = try #require(session?.resetsAt)
        #expect(calendar.component(.hour, from: at) == 15 && calendar.component(.minute, from: at) == 45)
        #expect(at > morning && at.timeIntervalSince(morning) < 86_400)

        let week = try #require(parseLimitHit(text: "You've hit your weekly limit · resets Mon 12:00am (UTC)", at: morning))
        #expect(week.kind == .week)
        let monday = try #require(week.resetsAt)
        #expect(calendar.component(.weekday, from: monday) == 2 && calendar.component(.hour, from: monday) == 0)

        #expect(parseLimitHit(text: "You've hit your Opus limit · resets 6pm", at: morning)?.kind == .opus)
        #expect(parseLimitHit(text: "5-hour limit reached ∙ resets 8pm", at: morning)?.kind == .five)
        let old = parseLimitHit(text: "Claude AI usage limit reached|1797800000", at: morning)
        #expect(old?.kind == .five && old?.resetsAt == Date(timeIntervalSince1970: 1_797_800_000))
        #expect(parseLimitHit(text: "You've hit your limit · resets 6pm", at: morning)?.kind == .other)
    }

    @Test func aPlainRateLimitErrorOrOtherTextIsNotAHit() {
        #expect(parseLimitHit(text: "API Error: Rate limit reached", at: morning) == nil)
        #expect(parseLimitHit(text: "Here is how limits work", at: morning) == nil)
        #expect(parseLimitHit(text: "resets at noon, hit the road", at: morning) == nil)
    }

    @Test func aTranscriptGivesItsHitsOnceAndAnswersStayAnswers() throws {
        let box = try LibraryBox()
        defer { box.cleanUp() }
        let now = Date()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func stamp(_ ago: Int) -> String { formatter.string(from: now.addingTimeInterval(-Double(ago))) }
        let hit = #"{"type":"assistant","timestamp":"\#(stamp(600))","error":"rate_limit","isApiErrorMessage":true,"message":{"id":"e1","model":"<synthetic>","content":[{"type":"text","text":"You've hit your session limit · resets 11pm (UTC)"}],"usage":{"input_tokens":0,"output_tokens":0}}}"#
        let answer = #"{"type":"assistant","timestamp":"\#(stamp(900))","message":{"id":"m1","model":"claude-opus-4-5-20251101","usage":{"input_tokens":5,"output_tokens":10,"cache_creation_input_tokens":0}}}"#
        let junk = #"{"type":"assistant","timestamp":"\#(stamp(300))","isApiErrorMessage":true,"message":{"id":"e2","content":[{"type":"text","text":"API Error: Rate limit reached"}]}}"#
        try box.put(box.main, "projects/p/s1.jsonl", [answer, hit, junk].joined(separator: "\n"))
        // Second holds a copy of the same conversation.
        try box.put(box.cli, "projects/p/s1.jsonl", [answer, hit].joined(separator: "\n"))

        let scan = scanUsageAndLimits(accounts: [box.mainCopy, box.second], home: box.home, since: now.addingTimeInterval(-86_400), cache: UsageScanCache())

        #expect(scan.records.count == 1 && scan.records.first?.tokens == 15)
        #expect(scan.hits.count == 1)
        #expect(scan.hits.first?.account == "main" && scan.hits.first?.kind == .five)
        #expect(scan.hits.first?.resetsAt != nil)
    }
}


@Suite("The change journal")
struct ChangeJournalTests {
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("journal-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func listsChangesNewestFirstWithLabelAndFiles() throws {
        let dir = try root()
        let now = Date()
        let older = try BackupSession(root: dir, label: "library", now: now.addingTimeInterval(-7200))
        older.recordAdded(URL(fileURLWithPath: "/tmp/x/skills/a/SKILL.md"))
        try older.finish()
        let newer = try BackupSession(root: dir, label: nil, now: now.addingTimeInterval(-60))
        newer.recordAdded(URL(fileURLWithPath: "/tmp/x/claude-code-sessions/a/b/local_1.json"))
        try newer.finish()

        let journal = readChangeJournal(root: dir, since: now.addingTimeInterval(-86_400))
        #expect(journal.map(\.stamp) == [newer.stamp, older.stamp])
        #expect(journal[1].label == "library")
        #expect(journal[0].label == nil)
        #expect(journal[1].added == ["/tmp/x/skills/a/SKILL.md"])
        #expect(journal[0].undone == false)
    }

    @Test func leavesOutOldChangesAndFoldersWithoutAManifest() throws {
        let dir = try root()
        let now = Date()
        let old = try BackupSession(root: dir, label: nil, now: now.addingTimeInterval(-40 * 86_400))
        try old.finish()
        let crashed = try BackupSession(root: dir, label: "plugins", now: now.addingTimeInterval(-30))
        // never finished: no manifest
        _ = crashed
        let journal = readChangeJournal(root: dir, since: now.addingTimeInterval(-30 * 86_400))
        #expect(journal.isEmpty)
    }

    @Test func marksAnUndoneChangeAndAnUndoCopy() throws {
        let dir = try root()
        let now = Date()
        let done = try BackupSession(root: dir, label: nil, now: now.addingTimeInterval(-600))
        try done.finish()
        try Data("{}".utf8).write(to: dir.appendingPathComponent(done.stamp).appendingPathComponent(undoneMarkerName))
        let copy = try BackupSession(root: dir, label: undoSafetyLabel(for: done.stamp), now: now.addingTimeInterval(-300))
        try copy.finish()
        let journal = readChangeJournal(root: dir, since: now.addingTimeInterval(-86_400))
        #expect(journal.first { $0.stamp == done.stamp }?.undone == true)
        #expect(journal.first { $0.stamp == copy.stamp }?.isUndoCopy == true)
    }
}
