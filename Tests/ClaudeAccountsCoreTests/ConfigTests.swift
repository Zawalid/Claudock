import Foundation
import Testing
@testable import ClaudeAccountsCore

/// Creates a fresh temporary directory and removes it when `cleanup` is called.
private struct TempDir {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-accounts-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: url)
    }
}

private struct FailingValue: Encodable {
    struct Failure: Error {}
    func encode(to encoder: Encoder) throws { throw Failure() }
}

@Suite struct ConfigTests {
    @Test func roundTripsConfig() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let file = tmp.url.appendingPathComponent("config.json")
        let original = AppConfig(accounts: [
            AccountCopy(
                id: "main", label: "Main", badge: "M", isDefault: true,
                dataDir: "/x/Claude", cliConfigDir: "/x/.claude",
                layoutFrom: nil, layoutAuto: false
            ),
            AccountCopy(
                id: "second", label: "Second", badge: "S", isDefault: false,
                dataDir: "/x/Claude-Second", cliConfigDir: nil,
                layoutFrom: "Main", layoutAuto: true
            ),
        ], enginePath: "/Applications/Claude Accounts.app/Contents/Helpers/claude-accounts")

        try saveConfig(original, to: file)
        let loaded = try loadConfig(at: file)

        #expect(loaded == original)
    }

    @Test func decodesConfigWithoutEnginePath() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let file = tmp.url.appendingPathComponent("config.json")
        let json = """
        {"accounts":[{"id":"main","label":"Main","badge":"M","isDefault":true,"dataDir":"/x","layoutAuto":false}]}
        """
        try Data(json.utf8).write(to: file)

        let loaded = try loadConfig(at: file)

        #expect(loaded.enginePath == nil)
        #expect(loaded.accounts.count == 1)
        #expect(loaded.accounts[0].cliConfigDir == nil)
    }

    @Test func importsLegacyCopiesJSON() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let home = tmp.url.appendingPathComponent("home", isDirectory: true)
        let file = tmp.url.appendingPathComponent("copies.json")
        let json = """
        {"copies":[
          {"name":"Main","default":true,
           "data":"~/Library/Application Support/Claude",
           "sessionsDir":"~/Library/Application Support/Claude/claude-code-sessions/ACC/ORG"},
          {"name":"Second","default":false,
           "data":"~/Library/Application Support/Claude-Second",
           "sessionsDir":"~/Library/Application Support/Claude-Second/claude-code-sessions/ACC/ORG",
           "layoutFrom":"Main","layoutAuto":true}
        ]}
        """
        try Data(json.utf8).write(to: file)

        let config = try importLegacyCopies(from: file, home: home)

        #expect(config.accounts.count == 2)
        let main = config.accounts[0]
        let second = config.accounts[1]
        #expect(main.id == "main")
        #expect(main.label == "Main")
        #expect(main.isDefault)
        #expect(main.layoutFrom == nil)
        #expect(main.layoutAuto == false)
        #expect(main.dataDir == home.path + "/Library/Application Support/Claude")
        #expect(second.id == "second")
        #expect(second.label == "Second")
        #expect(second.isDefault == false)
        #expect(second.layoutFrom == "Main")
        #expect(second.layoutAuto == true)
        #expect(second.dataDir == home.path + "/Library/Application Support/Claude-Second")
        #expect(!second.dataDir.contains("~"))
        #expect(config.enginePath == nil)
    }

    /// The old list has no command line folder. It is filled in only when both the folder of the old scripts and a
    /// hand-written alias of the same number exist, so the command shown is one that really is in the terminal.
    @Test func importLinksTheExistingTerminalCommandOfAnExtraAccount() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let home = tmp.url.appendingPathComponent("home", isDirectory: true)
        let folder = home.appendingPathComponent(".claude-account2", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("alias claude2='CLAUDE_CONFIG_DIR=~/.claude-account2 claude'\n".utf8)
            .write(to: home.appendingPathComponent(".zshrc"))
        let file = tmp.url.appendingPathComponent("copies.json")
        try Data("""
        {"copies":[{"name":"Main","default":true,"data":"~/A"},{"name":"Second","data":"~/B"},{"name":"Third","data":"~/C"}]}
        """.utf8).write(to: file)

        let accounts = try importLegacyCopies(from: file, home: home).accounts

        #expect(accounts[0].cliConfigDir == nil)
        #expect(accounts[1].cliConfigDir == folder.path)
        #expect(aliasName(for: accounts[1]) == "claude2")
        #expect(accounts[2].cliConfigDir == nil)
    }

    @Test func importLeavesTheCommandLineFolderEmptyWithoutBothTheFolderAndTheAlias() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let home = tmp.url.appendingPathComponent("home", isDirectory: true)
        let folder = home.appendingPathComponent(".claude-account2", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = tmp.url.appendingPathComponent("copies.json")
        try Data(#"{"copies":[{"name":"Main","default":true,"data":"~/A"},{"name":"Second","data":"~/B"}]}"#.utf8).write(to: file)

        #expect(try importLegacyCopies(from: file, home: home).accounts[1].cliConfigDir == nil)

        try FileManager.default.removeItem(at: folder)
        try Data("alias claude2='claude'\n".utf8).write(to: home.appendingPathComponent(".zshrc"))
        #expect(try importLegacyCopies(from: file, home: home).accounts[1].cliConfigDir == nil)
    }

    @Test func saveIsAtomic() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let file = tmp.url.appendingPathComponent("config.json")
        let original = AppConfig(accounts: [
            AccountCopy(
                id: "main", label: "Main", badge: "M", isDefault: true,
                dataDir: "/x/Claude", cliConfigDir: nil,
                layoutFrom: nil, layoutAuto: false
            ),
        ])
        try saveConfig(original, to: file)
        let before = try Data(contentsOf: file)

        #expect(throws: FailingValue.Failure.self) {
            try writeJSONAtomically(FailingValue(), to: file)
        }

        let after = try Data(contentsOf: file)
        #expect(after == before)
        #expect(try loadConfig(at: file) == original)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: tmp.url.path)
        #expect(leftovers == ["config.json"])
    }

    @Test func saveCreatesMissingParentDirectory() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let file = tmp.url.appendingPathComponent("nested/dir/config.json")

        try saveConfig(AppConfig(accounts: []), to: file)

        #expect(try loadConfig(at: file).accounts.isEmpty)
    }
}

@Suite struct SessionsDirTests {
    private func makeCopy(_ dataDir: URL, sessionsDir: String? = nil) -> AccountCopy {
        AccountCopy(
            id: "x", label: "X", badge: "X", isDefault: false,
            dataDir: dataDir.path, sessionsDir: sessionsDir
        )
    }

    @discardableResult
    private func makeOrg(
        _ dataDir: URL, account: String, org: String, records: [(name: String, modified: Date)] = []
    ) throws -> URL {
        let dir = dataDir.appendingPathComponent("claude-code-sessions/\(account)/\(org)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for record in records {
            let file = dir.appendingPathComponent(record.name)
            try Data("{}".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: record.modified], ofItemAtPath: file.path)
        }
        return dir
    }

    @Test func decodesWithoutSessionsDir() throws {
        let json = """
        {"id":"main","label":"Main","badge":"M","isDefault":true,"dataDir":"/x","layoutAuto":false}
        """
        let copy = try JSONDecoder().decode(AccountCopy.self, from: Data(json.utf8))
        #expect(copy.sessionsDir == nil)
    }

    @Test func roundTripsSessionsDir() throws {
        let copy = AccountCopy(
            id: "main", label: "Main", badge: "M", isDefault: true,
            dataDir: "/x", sessionsDir: "/x/claude-code-sessions/A/O"
        )
        let data = try JSONEncoder().encode(copy)
        #expect(try JSONDecoder().decode(AccountCopy.self, from: data) == copy)
    }

    @Test func legacyImportKeepsSessionsDir() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let home = tmp.url.appendingPathComponent("home", isDirectory: true)
        let file = tmp.url.appendingPathComponent("copies.json")
        let json = """
        {"copies":[
          {"name":"Main","default":true,"data":"~/Library/Application Support/Claude",
           "sessionsDir":"~/Library/Application Support/Claude/claude-code-sessions/ACC/ORG"},
          {"name":"Second","data":"~/Library/Application Support/Claude-Second"}
        ]}
        """
        try Data(json.utf8).write(to: file)

        let config = try importLegacyCopies(from: file, home: home)

        #expect(
            config.accounts[0].sessionsDir
                == home.path + "/Library/Application Support/Claude/claude-code-sessions/ACC/ORG"
        )
        #expect(config.accounts[1].sessionsDir == nil)
    }

    @Test func explicitSessionsDirWins() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try makeOrg(data, account: "A", org: "O")
        let explicit = tmp.url.appendingPathComponent("elsewhere", isDirectory: true)

        let resolved = resolveSessionsDir(for: makeCopy(data, sessionsDir: explicit.path), home: tmp.url)

        #expect(resolved?.path == explicit.path)
    }

    @Test func explicitSessionsDirExpandsTilde() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let copy = makeCopy(tmp.url, sessionsDir: "~/sessions/A/O")

        let resolved = resolveSessionsDir(for: copy, home: tmp.url)

        #expect(resolved?.path == tmp.url.path + "/sessions/A/O")
    }

    @Test func discoversTheOnlyOrgFolder() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        let org = try makeOrg(data, account: "A", org: "O")

        #expect(resolveSessionsDir(for: makeCopy(data), home: tmp.url)?.path == org.path)
    }

    @Test func picksFolderWithNewestRecordWhenSeveral() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try makeOrg(data, account: "A", org: "old", records: [("local_1.json", Date(timeIntervalSince1970: 1_000))])
        let newest = try makeOrg(
            data, account: "B", org: "new",
            records: [("local_2.json", Date(timeIntervalSince1970: 9_000)), ("local_3.json", Date(timeIntervalSince1970: 500))]
        )
        try makeOrg(data, account: "C", org: "empty")

        #expect(resolveSessionsDir(for: makeCopy(data), home: tmp.url)?.path == newest.path)
    }

    @Test func returnsNilWhenNotSignedIn() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        #expect(resolveSessionsDir(for: makeCopy(data), home: tmp.url) == nil)

        // An account folder with no org folder inside is still not signed in.
        try FileManager.default.createDirectory(
            at: data.appendingPathComponent("claude-code-sessions/A", isDirectory: true),
            withIntermediateDirectories: true
        )
        #expect(resolveSessionsDir(for: makeCopy(data), home: tmp.url) == nil)
    }
}

@Suite struct PathsTests {
    @Test func homeHonoursOverride() {
        let env = ["CLAUDE_ACCOUNTS_HOME_OVERRIDE": "/tmp/fake-home"]
        #expect(Paths.resolveHome(environment: env).path == "/tmp/fake-home")
    }

    @Test func homeFallsBackToRealHomeWhenOverrideEmptyOrAbsent() {
        let real = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(Paths.resolveHome(environment: [:]).path == real)
        #expect(Paths.resolveHome(environment: ["CLAUDE_ACCOUNTS_HOME_OVERRIDE": ""]).path == real)
    }

    @Test func supportDirDefaultsUnderHome() {
        let env = ["CLAUDE_ACCOUNTS_HOME_OVERRIDE": "/tmp/fake-home"]
        #expect(
            Paths.resolveSupportDir(environment: env).path
                == "/tmp/fake-home/Library/Application Support/ClaudeAccounts"
        )
    }

    @Test func supportDirHonoursExplicitOverride() {
        let env = [
            "CLAUDE_ACCOUNTS_HOME_OVERRIDE": "/tmp/fake-home",
            "CLAUDE_ACCOUNTS_HOME": "/tmp/support-here",
        ]
        #expect(Paths.resolveSupportDir(environment: env).path == "/tmp/support-here")
    }

    @Test func expandTildeUsesGivenHome() {
        let home = URL(fileURLWithPath: "/tmp/fake-home", isDirectory: true)
        #expect(Paths.expandTilde("~", home: home) == "/tmp/fake-home")
        #expect(Paths.expandTilde("~/a/b", home: home) == "/tmp/fake-home/a/b")
        #expect(Paths.expandTilde("/abs/~/x", home: home) == "/abs/~/x")
        #expect(Paths.expandTilde("~other/x", home: home) == "~other/x")
    }
}
