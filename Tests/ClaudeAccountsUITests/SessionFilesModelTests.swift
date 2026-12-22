import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// Conversations and projects against temp folders only: records in both accounts' session folders, transcripts in
/// the main CLI folder, and project folders under the box's home.
@MainActor
@Suite struct SessionFilesModelTests {
    private struct Setup {
        let box: UIBox
        let cli: (alpha: AccountCopy, beta: AccountCopy, main: URL, copy: URL)
        let model: AppModel
        let lister: ProbeLister
        let project: URL
        let defaults: UserDefaults
    }

    private func record(_ id: String, cli: String, cwd: String, activity: Int, title: String = "Title") throws -> [String: Any] {
        ["sessionId": "local_\(id)", "cliSessionId": cli, "cwd": cwd, "title": title, "isArchived": false, "lastActivityAt": activity]
    }

    private func write(_ box: UIBox, _ object: [String: Any], to dir: URL, id: String) throws {
        try UIBox.writeJSON(object, to: dir.appendingPathComponent("local_\(id).json"))
    }

    private func make() async throws -> Setup {
        let box = try UIBox()
        let cli = try box.writeCLIFolders()
        let project = box.home.appendingPathComponent("code/shop", isDirectory: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try Data("ref: refs/heads/feat/cart\n".utf8).write(to: project.appendingPathComponent(".git/HEAD"))
        try Data("{}".utf8).write(to: project.appendingPathComponent("tsconfig.json"))
        // s1: in both accounts, Alpha's is newer and points at another conversation. s2: only Alpha has it.
        try write(box, record("s1", cli: "cli-new", cwd: project.path, activity: 1_799_999_000_000, title: "Fix the cart"), to: box.alphaSessions, id: "s1")
        try write(box, record("s1", cli: "cli-old", cwd: project.path, activity: 1_799_990_000_000, title: "Fix the cart"), to: box.betaSessions, id: "s1")
        try write(box, record("s2", cli: "cli-s2", cwd: project.path, activity: 1_799_900_000_000, title: "Add tests"), to: box.alphaSessions, id: "s2")
        let lines = [
            #"{"type":"user","timestamp":"2027-01-15T07:00:00.000Z","gitBranch":"feat/cart","message":{"content":"Fix the cart total"}}"#,
            #"{"type":"assistant","timestamp":"2027-01-15T07:20:00.000Z","message":{"model":"claude-opus-4-5-20251101","usage":{"input_tokens":2000,"output_tokens":1000},"content":[{"type":"text","text":"Fixed."},{"type":"tool_use","name":"Edit","input":{"file_path":"\#(project.path)/src/cart.ts"}}]}}"#,
        ]
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: cli.main.appendingPathComponent("projects/p/cli-new.jsonl"))
        let lister = ProbeLister()
        let model = AppModel(dependencies: box.dependencies(lister: lister))
        let defaults = UserDefaults(suiteName: "session-files-\(UUID().uuidString)") ?? .standard
        model.sessionFiles.defaults = defaults
        await model.refresh()
        await model.sessionFiles.reload()
        return Setup(box: box, cli: cli, model: model, lister: lister, project: project, defaults: defaults)
    }

    @Test func readsConversationsAndProjectsFromTheFiles() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let store = s.model.workspace.sessions

        #expect(store.sessions.count == 2)
        let one = try #require(store.session(id: "local_s1"))
        #expect(one.title == "Fix the cart")
        #expect(one.project == "shop")
        #expect(one.account == "alpha")
        #expect(one.holders == ["alpha", "beta"])
        #expect(one.newerIn == "beta" && one.newerBy == "alpha")
        #expect(one.cliId == "cli-new")
        #expect(one.model == "Opus 4.5")
        #expect(one.messages == 2)
        #expect(one.tokensK == 3)
        #expect(one.minutes == 20)
        #expect(one.branch == "feat/cart")
        #expect(one.prompt == "Fix the cart total")
        #expect(one.changed == ["src/cart.ts"])
        #expect(store.mainId == "alpha")
        // Beta lacks the second conversation and holds an older copy of the first.
        #expect(store.session(id: "local_s2")?.holders == ["alpha"])
        #expect(store.sessions.filter { $0.isStale(in: "beta") }.map(\.id) == ["local_s1"])

        let project = try #require(store.projects.first)
        #expect(store.projects.count == 1)
        #expect(project.id == "shop")
        #expect(project.full == s.project.path)
        #expect(project.path == "~/code/shop")
        #expect(project.branch == "feat/cart")
        #expect(project.language == "TypeScript")
        #expect(!project.hasInstructions)
        // Only what the session files hold is listed.
        #expect(store.sessions.allSatisfy { $0.id.hasPrefix("local_") })
    }

    @Test func resumeUsesTheRealConversationAndFolder() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let one = try #require(s.model.workspace.sessions.session(id: "local_s1"))

        #expect(s.model.resumeLine(for: one, in: "alpha") == "claude --resume cli-new")
        // Another account is resumed with its own command, never with plain `claude`, which is Alpha.
        #expect(s.model.resumeLine(for: one, in: "beta") != "claude --resume cli-new")
        // An account that is not there has no command, so there is nothing to run.
        #expect(s.model.resumeLine(for: one, in: "gone") == nil)
        #expect(s.model.folder(of: one) == s.project.path)
    }

    @Test func pinsAndDefaultAccountsSurviveAReload() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let store = s.model.workspace.sessions

        store.togglePin("local_s2")
        store.setDefaultAccount("beta", for: "shop")
        await s.model.sessionFiles.reload()

        #expect(store.session(id: "local_s2")?.pinned == true)
        #expect(store.session(id: "local_s1")?.pinned == false)
        #expect(store.project(id: "shop")?.defaultAccount == "beta")
        #expect(s.defaults.stringArray(forKey: SessionFilesModel.pinsKey) == ["local_s2"])
    }

    @Test func theTranscriptIsReadFromTheCliFolder() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let one = try #require(s.model.workspace.sessions.session(id: "local_s1"))

        let messages = await s.model.sessionFiles.transcript(of: one)

        #expect(messages.map(\.speaker) == [.you, .claude, .tools])
        #expect(messages[0].pieces.first?.text == "Fix the cart total")
        let missing = try #require(s.model.workspace.sessions.session(id: "local_s2"))
        #expect(await s.model.sessionFiles.transcript(of: missing).isEmpty)
    }

    @Test func bringingInCopiesTheRecordAndUndoRemovesIt() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let target = s.box.betaSessions.appendingPathComponent("local_s2.json")
        #expect(!FileManager.default.fileExists(atPath: target.path))

        await s.model.sessionFiles.bringIn(["local_s2"], into: "beta")

        #expect(FileManager.default.fileExists(atPath: target.path))
        #expect(s.model.workspace.sessions.session(id: "local_s2")?.holders == ["alpha", "beta"])
        #expect(s.model.toast?.contains("Brought 1 conversation into Beta") == true)
        let stamps = (try? FileManager.default.contentsOfDirectory(atPath: s.box.backups.path)) ?? []
        #expect(stamps.count == 1)

        s.model.runToastAction()
        await waitUntil { FileManager.default.fileExists(atPath: target.path) == false }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(s.box.trashedNames().contains("local_s2.json"))
    }

    @Test func bringingInRefreshesAnOlderCopy() async throws {
        let s = try await make()
        defer { s.box.cleanup() }

        await s.model.sessionFiles.bringIn(["local_s1"], into: "beta")

        let data = try Data(contentsOf: s.box.betaSessions.appendingPathComponent("local_s1.json"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["cliSessionId"] as? String == "cli-new")
        #expect(s.model.workspace.sessions.session(id: "local_s1")?.newerIn == nil)
    }

    @Test func aRunningClaudeRefusesTheBringIn() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        s.lister.set([s.box.processLine(for: s.cli.beta)])

        await s.model.sessionFiles.bringIn(["local_s2"], into: "beta")

        #expect(!FileManager.default.fileExists(atPath: s.box.betaSessions.appendingPathComponent("local_s2.json").path))
        #expect(s.model.toast?.contains("Quit Beta first") == true)
    }

    @Test func aConversationMainDoesNotHoldIsNotBroughtIn() async throws {
        let s = try await make()
        defer { s.box.cleanup() }

        await s.model.sessionFiles.bringIn(["local_missing"], into: "beta")

        #expect(s.box.records(in: s.box.betaSessions) == ["local_s1.json"])
        #expect(s.model.toast == "Nothing to bring in.")
    }

    @Test func createsAProjectInstructionsFileOnceAndUndoRemovesIt() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let project = try #require(s.model.workspace.sessions.project(id: "shop"))
        let file = s.project.appendingPathComponent("CLAUDE.md")

        await s.model.sessionFiles.createInstructions(in: project, fromMain: true)

        #expect(try String(contentsOf: file, encoding: .utf8) == "main rules\n")
        #expect(s.model.workspace.sessions.project(id: "shop")?.hasInstructions == true)
        #expect(s.model.workspace.sessions.project(id: "shop")?.instructionsText == "main rules\n")

        // A second time is refused and leaves the file as it is.
        try Data("mine\n".utf8).write(to: file)
        await s.model.sessionFiles.createInstructions(in: project, fromMain: false)
        #expect(try String(contentsOf: file, encoding: .utf8) == "mine\n")
    }

    @Test func undoOfTheCreatedInstructionsSendsThemToTheTrash() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let project = try #require(s.model.workspace.sessions.project(id: "shop"))
        let file = s.project.appendingPathComponent("CLAUDE.md")

        await s.model.sessionFiles.createInstructions(in: project, fromMain: false)
        #expect(try String(contentsOf: file, encoding: .utf8) == "# shop\n")
        s.model.runToastAction()
        await waitUntil { FileManager.default.fileExists(atPath: file.path) == false }

        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(s.box.trashedNames().contains("CLAUDE.md"))
    }

    private func waitUntil(_ what: () -> Bool) async {
        for _ in 0..<100 where !what() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// At launch the menu bar asks for the conversations while the accounts are still being read.
    @Test func aReadBeforeTheAccountsAreKnownDoesNotCountAsOne() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        let model = AppModel(dependencies: box.dependencies())

        await model.sessionFiles.reload(maxAge: 30)
        #expect(!model.sessionFiles.loaded)

        await model.refresh()
        // The same moment on the clock: an earlier empty read must not make this one be skipped.
        await model.sessionFiles.reload(maxAge: 30)
        #expect(model.sessionFiles.loaded)
        #expect(model.workspace.sessions.sessions.count == 1)
    }
}

@Suite struct RealSessionsTests {
    @Test func foldersWithTheSameNameGetTheirParentAdded() {
        let names = RealSessions.projectNames(for: ["/a/web/app", "/b/mobile/app", "/c/tool", "/c/tool/", "/tmp/x/scratch-workspaces/y"])

        #expect(names["/a/web/app"] == "app (web)")
        #expect(names["/b/mobile/app"] == "app (mobile)")
        #expect(names["/c/tool"] == "tool")
        #expect(names["/tmp/x/scratch-workspaces/y"] == nil)
    }

    @Test func pathsAreShortenedUnderTheHomeFolder() {
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(RealSessions.abbreviated("/Users/someone/code/x", home: home) == "~/code/x")
        #expect(RealSessions.abbreviated("/Users/someone", home: home) == "~")
        #expect(RealSessions.abbreviated("/Users/someone2/x", home: home) == "/Users/someone2/x")
    }

    @Test func aConversationWithoutATitleUsesItsFirstLine() {
        var stats = TranscriptStats()
        stats.prompt = "Write the release notes\nfrom the commits"
        let item = ScannedSession(sessionId: "local_a", fileName: "local_a.json", title: nil, cwd: "", cliSessionId: "c", lastActivityAt: 1, holders: ["main"], activity: ["main": 1], cliIds: ["main": "c"], stats: stats)
        let accounts = [AccountCopy(id: "main", label: "Main", badge: "M", isDefault: true, dataDir: "/x")]

        let built = RealSessions.build(scanned: [item], infos: [:], accounts: accounts, home: URL(fileURLWithPath: "/h"), now: Date(), pinned: [], defaultAccounts: [:])

        #expect(built.sessions.first?.title == "Write the release notes")
        #expect(built.sessions.first?.project == "")
    }
}
