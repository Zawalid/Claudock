import Foundation
import Testing
@testable import ClaudeAccountsCore

/// Putting what was found into an account.
struct RepositoryInstallTests {
    private struct Setup {
        let box: RepoBox
        var home: URL { box.base.appendingPathComponent("home", isDirectory: true) }
        var cli: URL { box.base.appendingPathComponent("second-cli", isDirectory: true) }
        var second: AccountCopy { AccountCopy(id: "second", label: "Second", badge: "S", isDefault: false, dataDir: "/x", cliConfigDir: cli.path) }
        var main: AccountCopy { AccountCopy(id: "main", label: "Main", badge: "M", isDefault: true, dataDir: "/x") }

        init() throws {
            box = try RepoBox()
            try FileManager.default.createDirectory(at: box.base.appendingPathComponent("second-cli"), withIntermediateDirectories: true)
        }

        func backup() throws -> BackupSession { try BackupSession(root: box.base.appendingPathComponent("backups"), label: "library") }
    }

    @Test func aSkillIsCopiedWithWhereItCameFromAndNeverOverAnother() throws {
        let setup = try Setup()
        defer { setup.box.cleanUp() }
        try setup.box.skill("skills/pdf")
        try setup.box.put("skills/pdf/scripts/a.py", "print(1)")
        let item = try #require(try setup.box.inspect().skills.first)
        let backup = try setup.backup()
        try addRepositoryItem(item, from: "github.com/acme/kit", into: setup.second, backup: backup, home: setup.home)
        let copied = setup.cli.appendingPathComponent("skills/pdf")
        #expect(FileManager.default.fileExists(atPath: copied.appendingPathComponent("SKILL.md").path))
        #expect(FileManager.default.fileExists(atPath: copied.appendingPathComponent("scripts/a.py").path))
        #expect(skillSource(at: copied.path) == "github.com/acme/kit")
        #expect(readLibrary(for: setup.second, main: setup.main, home: setup.home).skills.map(\.addedFrom) == ["github.com/acme/kit"])
        #expect(throws: LibraryError.alreadyThere("pdf")) {
            try addRepositoryItem(item, from: "github.com/other/kit", into: setup.second, backup: backup, home: setup.home)
        }
        #expect(skillSource(at: copied.path) == "github.com/acme/kit")
    }

    @Test func aPluginWithoutAMarketplaceGoesIntoSkillsAndOneWithAProblemGoesNowhere() throws {
        let setup = try Setup()
        defer { setup.box.cleanUp() }
        try setup.box.put(".claude-plugin/plugin.json", "{\"name\":\"helper\"}")
        let item = try #require(try setup.box.inspect().plugins.first)
        try addRepositoryItem(item, from: "github.com/acme/kit", into: setup.second, backup: try setup.backup(), home: setup.home)
        #expect(FileManager.default.fileExists(atPath: setup.cli.appendingPathComponent("skills/helper/.claude-plugin/plugin.json").path))

        var bad = item
        bad.name = "other"
        bad.problem = "No."
        #expect(throws: RepositoryError.self) {
            try addRepositoryItem(bad, from: "x", into: setup.second, backup: try setup.backup(), home: setup.home)
        }
        #expect(!FileManager.default.fileExists(atPath: setup.cli.appendingPathComponent("skills/other").path))
    }

    @Test func aLinkThatAppearedSinceItWasLookedAtStillStopsIt() throws {
        let setup = try Setup()
        defer { setup.box.cleanUp() }
        try setup.box.skill("skills/pdf")
        let item = try #require(try setup.box.inspect().skills.first)
        try setup.box.link("skills/pdf/out", to: setup.box.base.path)
        #expect(throws: RepositoryError.self) {
            try addRepositoryItem(item, from: "x", into: setup.second, backup: try setup.backup(), home: setup.home)
        }
        #expect(!FileManager.default.fileExists(atPath: setup.cli.appendingPathComponent("skills/pdf").path))
    }

    @Test func aFolderSwappedForALinkIsNotCopied() throws {
        let setup = try Setup()
        defer { setup.box.cleanUp() }
        try setup.box.skill("skills/pdf")
        let item = try #require(try setup.box.inspect().skills.first)
        let folder = URL(fileURLWithPath: try #require(item.folder))
        let elsewhere = setup.box.base.appendingPathComponent("elsewhere")
        try FileManager.default.moveItem(at: folder, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)
        #expect(throws: RepositoryError.self) {
            try addRepositoryItem(item, from: "x", into: setup.second, backup: try setup.backup(), home: setup.home)
        }
        #expect(!FileManager.default.fileExists(atPath: setup.cli.appendingPathComponent("skills/pdf").path))
    }

    @Test func claudeIsRunForTheRightAccountWithNothingItCouldAskYou() throws {
        let setup = try Setup()
        defer { setup.box.cleanUp() }
        let base = ["PATH": "/usr/bin", "CLAUDE_CONFIG_DIR": "/elsewhere", "LANG": "en"]
        let second = try #require(claudeEnvironment(program: "/opt/c/bin/claude", account: setup.second, home: setup.home, base: base))
        #expect(second["CLAUDE_CONFIG_DIR"] == setup.cli.path && second["HOME"] == setup.home.path && second["LANG"] == "en")
        #expect(second["GIT_TERMINAL_PROMPT"] == "0" && second["DISABLE_AUTOUPDATER"] == "1")
        #expect(second["PATH"]?.hasPrefix("/opt/c/bin:") == true && second["PATH"]?.contains("/usr/bin") == true)
        // The main account is the one Claude Code uses when nothing is set.
        let main = try #require(claudeEnvironment(program: "/c", account: setup.main, home: setup.home, base: base))
        #expect(main["CLAUDE_CONFIG_DIR"] == nil)
        // An account with no folder of its own would fall back to the main one, so it gets nothing to run with.
        let bare = AccountCopy(id: "bare", label: "Bare", badge: "B", isDefault: false, dataDir: "/x")
        #expect(claudeEnvironment(program: "/c", account: bare, home: setup.home, base: base) == nil)
    }

    @Test func claudeIsLookedForWhereItIsInstalled() {
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(findClaude(home: home, isProgram: { $0 == "/Users/someone/.local/bin/claude" || $0 == "/usr/local/bin/claude" }) == "/Users/someone/.local/bin/claude")
        #expect(findClaude(home: home, isProgram: { $0 == "/opt/homebrew/bin/claude" }) == "/opt/homebrew/bin/claude")
        #expect(findClaude(home: home, isProgram: { _ in false }) == nil)
        #expect(findClaude(home: home, isProgram: { $0 == "/Users/someone/.nvm/versions/node/v22.1.0/bin/claude" },
                           list: { $0 == "/Users/someone/.nvm/versions/node" ? ["v9.0.0", "v22.1.0"] : [] })
            == "/Users/someone/.nvm/versions/node/v22.1.0/bin/claude")
    }

    @Test func whatClaudeAnswersIsRead() {
        let ok = ClaudeAnswer(status: 0, output: "noise\n{\"outcome\":\"ok\",\"message\":\"Installed helper\"}\n")
        #expect(ok.ok && ok.message == "Installed helper")
        let refused = ClaudeAnswer(status: 1, output: "{\"outcome\":\"error\",\"message\":\"No such plugin\"}")
        #expect(!refused.ok && refused.message == "No such plugin")
        let broken = ClaudeAnswer(status: 1, output: "Cloning...\nfatal: repository not found\n")
        #expect(!broken.ok && broken.message == "fatal: repository not found")
        #expect(!ClaudeAnswer(status: 0, output: "{\"outcome\":\"refused\",\"message\":\"Needs a yes\"}").ok)
    }

    @Test func aMarketplaceNameAlreadyUsedForSomethingElseIsNotTakenOver() throws {
        let setup = try Setup()
        defer { setup.box.cleanUp() }
        let link = try #require(GitHubLink("acme/kit"))
        #expect(marketplaceState("acme-kit", from: link, account: setup.second, home: setup.home) == .absent)
        try FileManager.default.createDirectory(at: setup.cli.appendingPathComponent("plugins"), withIntermediateDirectories: true)
        try #"{"acme-kit":{"source":{"source":"github","repo":"Acme/Kit"}},"tools":{"source":{"source":"git","url":"https://github.com/other/tools.git"}}}"#
            .write(to: setup.cli.appendingPathComponent("plugins/known_marketplaces.json"), atomically: true, encoding: .utf8)
        #expect(marketplaceState("acme-kit", from: link, account: setup.second, home: setup.home) == .same)
        #expect(marketplaceState("tools", from: link, account: setup.second, home: setup.home) == .taken("https://github.com/other/tools.git"))

        try #"{"dev-kit":{"source":{"source":"github","repo":"acme/kit","ref":"dev"}},"acme-kit":{"source":{"source":"github","repo":"acme/kit"}}}"#
            .write(to: setup.cli.appendingPathComponent("plugins/known_marketplaces.json"), atomically: true, encoding: .utf8)
        let dev = try #require(GitHubLink("acme/kit#dev"))
        #expect(marketplaceState("dev-kit", from: link, account: setup.second, home: setup.home) == .otherBranch("dev"))
        #expect(marketplaceState("dev-kit", from: dev, account: setup.second, home: setup.home) == .same)
        #expect(marketplaceState("acme-kit", from: dev, account: setup.second, home: setup.home) == .otherBranch(nil))
    }

    @Test func whatClaudeDownloadedIsHeldAgainstWhatWasShown() throws {
        let setup = try Setup()
        defer { setup.box.cleanUp() }
        try setup.box.put(".claude-plugin/marketplace.json", #"{"name":"m","owner":{"name":"A"},"plugins":[{"name":"a","source":"./a"},{"name":"b","source":"./b"}]}"#)
        try setup.box.put("a/.claude-plugin/plugin.json", "{}")
        try setup.box.put("b/.claude-plugin/plugin.json", "{}")
        let link = try #require(GitHubLink("acme/kit"))
        let shown = try setup.box.inspect().plugins
        #expect(changedSinceShown(shown, in: "m", copy: setup.box.root, link: link) == [])
        // Left out of the download GitHub makes, but there in a clone.
        try setup.box.put("b/hooks/hooks.json", #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"x"}]}]}}"#)
        #expect(changedSinceShown(shown, in: "m", copy: setup.box.root, link: link) == ["b"])
        #expect(changedSinceShown(shown, in: "other", copy: setup.box.root, link: link) == ["a", "b"])
        #expect(changedSinceShown(shown, in: "m", copy: setup.box.base.appendingPathComponent("nothing"), link: link) == ["a", "b"])
    }
}
