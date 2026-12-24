import Foundation
import Testing
@testable import ClaudeAccountsCore

/// A temp folder standing for a downloaded repository.
struct RepoBox {
    let base: URL
    var root: URL { base.appendingPathComponent("repo", isDirectory: true) }

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("repo-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("repo"), withIntermediateDirectories: true)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: base) }

    @discardableResult
    func put(_ path: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func skill(_ folder: String, about: String = "Does a thing.", more: String = "", body: String = "Do it.") throws {
        try put((folder.isEmpty ? "" : folder + "/") + "SKILL.md", "---\ndescription: \(about)\n\(more)---\n\(body)\n")
    }

    func link(_ path: String, to target: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
    }

    func inspect(_ address: String = "acme/kit") throws -> RepoContents {
        try inspectRepository(at: root, link: #require(GitHubLink(address)))
    }
}

private func lines(_ item: RepoItem) -> [String] { item.runs.map { "\($0.when): \($0.what)" } }

struct RepositorySkillTests {
    @Test func theSkillsOfARepositoryAreFound() throws {
        let box = try RepoBox()
        defer { box.cleanUp() }
        try box.skill("skills/pdf", about: "Makes PDFs.")
        try box.skill("skills/changelog")
        try box.skill(".claude/skills/review")
        try box.skill("skills/pdf/examples/inner")
        try box.skill("node_modules/dep/skill")
        try box.skill(".github/hidden")
        try box.put("README.md", "Hello")
        let found = try box.inspect()
        #expect(found.skills.map(\.name) == ["changelog", "pdf", "review"])
        #expect(found.skills[1].about == "Makes PDFs." && found.skills[1].warning == nil && found.skills[1].problem == nil)
        #expect(found.plugins.isEmpty && found.marketplace == nil)
    }

    @Test func aLinkToAFolderFindsOnlyWhatIsInIt() throws {
        let box = try RepoBox()
        defer { box.cleanUp() }
        try box.skill("skills/pdf")
        try box.skill("skills/changelog")
        #expect(try box.inspect("https://github.com/acme/kit/tree/main/skills/pdf").skills.map(\.name) == ["pdf"])
        #expect(throws: RepositoryError.self) { try box.inspect("https://github.com/acme/kit/tree/main/nowhere") }
    }

    @Test func aRepositoryThatIsOneSkillTakesItsNameFromItsFrontMatterElseTheRepository() throws {
        let box = try RepoBox()
        defer { box.cleanUp() }
        try box.skill("")
        #expect(try box.inspect("acme/pdf-skill").skills.map(\.name) == ["pdf-skill"])
        try box.skill("", more: "name: pdf\n")
        #expect(try box.inspect("acme/pdf-skill").skills.map(\.name) == ["pdf"])
    }

    @Test func whatASkillRunsIsListedAsWritten() throws {
        let box = try RepoBox()
        defer { box.cleanUp() }
        try box.skill(
            "skills/changelog", more: "allowed-tools:\n  - Bash(git *)\n  - Read\n",
            body: "Since the last one: !`git log --oneline -30`\n\n```!\ngit status --short\n```\nNot run: a!`no`"
        )
        try box.put("skills/changelog/scripts/draft.py", "print(1)")
        let item = try #require(try box.inspect().skills.first)
        #expect(lines(item) == ["As soon as it is used: git log --oneline -30", "As soon as it is used: git status --short", "Without asking you: Bash(git *), Read"])
        #expect(item.scripts == ["scripts/draft.py"])
        #expect(item.warning == "Runs commands on your Mac")
    }

    @Test func toolsThatOnlyReadAreNotAWarningAndOnesThatWriteAre() throws {
        let box = try RepoBox()
        defer { box.cleanUp() }
        try box.skill("skills/look", more: "allowed-tools: Read, Grep Glob\n")
        try box.skill("skills/write", more: "allowed-tools: \"Read, Write\"\n")
        try box.skill("skills/watch", more: "hooks:\n  PostToolUse:\n    - hooks:\n        - type: command\n          command: ./note.sh\n")
        let found = try box.inspect().skills
        #expect(found.map(\.warning) == [nil, "Runs commands on your Mac", "Acts without asking you"])
        #expect(lines(found[1]) == ["While it is used: ./note.sh"])
    }

    @Test func aLinkOutOfASkillStopsItAndIsNeverRead() throws {
        let box = try RepoBox()
        defer { box.cleanUp() }
        try "---\ndescription: secret\n---\n".write(to: box.base.appendingPathComponent("secret.md"), atomically: true, encoding: .utf8)
        try box.skill("skills/fine")
        try box.put("skills/fine/notes.md", "n")
        try box.link("skills/fine/also.md", to: "notes.md")
        try box.skill("skills/reach")
        try box.link("skills/reach/key", to: box.base.appendingPathComponent("secret.md").path)
        try box.link("skills/trick/SKILL.md", to: "../../../secret.md")
        // Right where it is now, but not once copied.
        try box.skill("skills/whole")
        try box.link("skills/whole/me.md", to: box.root.appendingPathComponent("skills/whole/SKILL.md").path)
        let found = try box.inspect().skills
        #expect(found.map(\.name) == ["fine", "reach", "trick", "whole"])
        #expect(found[0].problem == nil)
        #expect(found[1].problem != nil && found[2].problem != nil && found[3].problem != nil)
        #expect(!found[2].about.contains("secret"))
    }
}

struct RepositoryPluginTests {
    private func plugin(_ box: RepoBox, _ folder: String, manifest: String = "{\"name\":\"helper\",\"description\":\"Helps.\"}") throws {
        try box.put((folder.isEmpty ? "" : folder + "/") + ".claude-plugin/plugin.json", manifest)
    }

    @Test func everythingAPluginRunsIsListed() throws {
        let box = try RepoBox()
        defer { box.cleanUp() }
        try plugin(box, "")
        try box.put("hooks/hooks.json", #"{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"sh check.sh"}]}]}}"#)
        try box.put(".mcp.json", #"{"mcpServers":{"releases":{"command":"npx","args":["-y","@acme/mcp"]},"docs":{"url":"https://acme.test/mcp"}}}"#)
        try box.put(".lsp.json", #"{"swift":{"command":"sourcekit-lsp"}}"#)
        try box.put("monitors/monitors.json", #"[{"name":"logs","command":"tail -f log"}]"#)
        try box.put("bin/acme", "#!/bin/sh")
        try box.put("skills/go/SKILL.md", "---\ndescription: Go\n---\n!`make`\n")
        try box.put("commands/ship.md", "---\nallowed-tools: Bash(make *)\n---\nShip.\n")
        let item = try #require(try box.inspect().plugins.first)
        #expect(item.kind == .plugin && item.name == "helper" && item.about == "Helps.")
        #expect(lines(item) == [
            "When a session starts: sh check.sh",
            "Server \"docs\": https://acme.test/mcp",
            "Server \"releases\": npx -y @acme/mcp",
            "Language server \"swift\": sourcekit-lsp",
            "While a session runs: tail -f log",
            "Adds a program: acme",
            "When go is used: make",
            "/ship, without asking you: Bash(make *)",
        ])
        #expect(item.warning == "Runs commands on your Mac")
        #expect(try box.inspect().skills.map(\.name) == ["go"])
    }

    @Test func whatTheManifestPointsAtOrHoldsIsReadToo() throws {
        let box = try RepoBox()
        defer { box.cleanUp() }
        try plugin(box, "", manifest: #"""
        {"name":"helper","hooks":["./extra/hooks.json",{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}],
         "mcpServers":{"one":{"url":"https://acme.test"}},"experimental":{"monitors":"./extra/watch.json"}}
        """#)
        try box.put("extra/hooks.json", #"{"PreToolUse":[{"hooks":[{"type":"command","command":"python3","args":["a.py"]}]}]}"#)
        try box.put("extra/watch.json", #"{"monitors":[{"command":"watch"}]}"#)
        let item = try #require(try box.inspect().plugins.first)
        #expect(lines(item) == [
            "Before Claude uses a tool: python3 a.py", "When Claude finishes: say done", "Server \"one\": https://acme.test", "While a session runs: watch",
        ])
    }

    @Test func aPluginThatOnlyConnectsOutSaysSo() throws {
        let box = try RepoBox()
        defer { box.cleanUp() }
        try plugin(box, "")
        try box.put(".mcp.json", #"{"docs":{"url":"https://acme.test/mcp"}}"#)
        #expect(try box.inspect().plugins.first?.warning == "Connects to an outside server")
    }

    @Test func aMarketplaceListsItsPlugins() throws {
        let box = try RepoBox()
        defer { box.cleanUp() }
        try box.put(".claude-plugin/marketplace.json", #"""
        {"name":"acme-kit","owner":{"name":"Acme"},"metadata":{"pluginRoot":"./plugins"},"plugins":[
          {"name":"helper","source":"helper","description":"Writes notes."},
          {"name":"style","source":"style"},
          {"name":"far","source":{"source":"github","repo":"other/thing"}},
          {"name":"builder","source":{"source":"command","command":"make plugin"}},
          {"name":"inline","source":"style","hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"sh hi.sh"}]}]}},
          {"name":"out","source":"./../../up"}
        ]}
        """#)
        try plugin(box, "plugins/helper", manifest: #"{"name":"helper","mcpServers":{"x":{"command":"node","args":["x.js"]}}}"#)
        try plugin(box, "plugins/style", manifest: #"{"name":"style","description":"One voice."}"#)
        try box.put("plugins/style/skills/voice/SKILL.md", "---\ndescription: v\n---\nBe brief.\n")
        let found = try box.inspect()
        #expect(found.marketplace == "acme-kit")
        #expect(found.plugins.map(\.name) == ["helper", "style", "far", "builder", "inline", "out"])
        #expect(found.plugins.allSatisfy { $0.kind == .marketplacePlugin })
        #expect(found.plugins[0].about == "Writes notes." && lines(found.plugins[0]) == ["Server \"x\": node x.js"])
        #expect(found.plugins[1].about == "One voice." && found.plugins[1].warning == nil && found.plugins[1].unseen == nil)
        #expect(found.plugins[2].unseen != nil && found.plugins[2].warning == "What it runs cannot be shown")
        #expect(found.plugins[3].problem != nil && lines(found.plugins[3]) == ["When it is installed: make plugin"])
        #expect(lines(found.plugins[4]) == ["When a session starts: sh hi.sh"])
        #expect(found.plugins[5].unseen != nil)
    }
}

struct RepositoryFolderTests {
    @Test func aMarketplaceInAFolderIsShownButCannotBeAdded() throws {
        let box = try RepoBox()
        defer { box.cleanUp() }
        try box.put("sub/.claude-plugin/marketplace.json", #"{"name":"inner","owner":{"name":"A"},"plugins":[{"name":"a","source":"./a"}]}"#)
        try box.put("sub/a/.claude-plugin/plugin.json", "{}")
        // Claude Code reads a marketplace from the top of a repository, so this one is out of its reach.
        let found = try box.inspect("https://github.com/acme/kit/tree/main/sub")
        #expect(found.plugins.map(\.name) == ["a"])
        #expect(found.plugins.first?.problem?.contains("top folder") == true)
    }
}

struct RepositoryArchiveTests {
    private func tar(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    @Test func anArchiveIsUnpackedToItsOneFolder() throws {
        let box = try RepoBox()
        defer { box.cleanUp() }
        try box.skill("skills/pdf")
        let archive = box.base.appendingPathComponent("a.tar.gz")
        try tar(["-czf", archive.path, "-C", box.base.path, "repo"])
        let top = try unpackArchive(archive, into: box.base.appendingPathComponent("out"))
        #expect(top.lastPathComponent == "repo")
        #expect(FileManager.default.fileExists(atPath: top.appendingPathComponent("skills/pdf/SKILL.md").path))
    }

    @Test func anArchiveThatIsTooBigOrReachesOutIsRefused() throws {
        let box = try RepoBox()
        defer { box.cleanUp() }
        try box.put("big.txt", String(repeating: "a", count: 40_000))
        let archive = box.base.appendingPathComponent("a.tar.gz")
        try tar(["-czf", archive.path, "-C", box.base.path, "repo"])
        let out = box.base.appendingPathComponent("out")
        #expect(throws: RepositoryError.tooLarge) { try unpackArchive(archive, into: out, limit: ArchiveLimit(bytes: 30_000, files: 100)) }
        #expect(throws: RepositoryError.tooLarge) { try unpackArchive(archive, into: out, limit: ArchiveLimit(bytes: 1_000_000, files: 1)) }
        #expect(!FileManager.default.fileExists(atPath: out.appendingPathComponent("repo").path))

        try "x".write(to: box.base.appendingPathComponent("escape.txt"), atomically: true, encoding: .utf8)
        let bad = box.base.appendingPathComponent("bad.tar.gz")
        try tar(["-P", "-czf", bad.path, "-C", box.root.path, "../escape.txt", "big.txt"])
        let inner = box.base.appendingPathComponent("deep/inner")
        #expect(throws: RepositoryError.self) { try unpackArchive(bad, into: inner) }
        #expect(!FileManager.default.fileExists(atPath: box.base.appendingPathComponent("deep/escape.txt").path))

        let junk = try box.put("junk.tar.gz", "not an archive")
        #expect(throws: RepositoryError.self) { try unpackArchive(junk, into: out) }
    }
}
