import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// A project under the box's home with one conversation: Alpha's app knows it and the main CLI folder holds it.
struct RenameUIFixture {
    let box: UIBox
    /// The folder as Claude would record it: with no link left in it.
    let path: String
    let store: URL
    static let id = "11111111-1111-4111-8111-111111111111"

    init() throws {
        box = try UIBox()
        let cli = try box.writeCLIFolders()
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(box.home.path, &buffer) != nil else { throw CocoaError(.fileNoSuchFile) }
        path = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self) + "/Projects/old-name"
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        store = cli.main.appendingPathComponent("projects")
        let folder = store.appendingPathComponent(encodedFolderName(path))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let line = #"{"type":"user","cwd":"\#(path)","sessionId":"\#(Self.id)","timestamp":"2026-12-20T10:00:00.000Z","message":{"role":"user","content":"hello"}}"#
        try Data((line + "\n").utf8).write(to: folder.appendingPathComponent(Self.id + ".jsonl"))
        try UIBox.writeJSON([
            "sessionId": "local_a", "cliSessionId": Self.id, "cwd": path, "originCwd": path,
            "title": "Hello", "isArchived": false, "lastActivityAt": 1_000,
        ], to: box.alphaSessions.appendingPathComponent("local_a.json"))
    }

    func renamed(_ name: String) -> String { (path as NSString).deletingLastPathComponent + "/" + name }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    var recordCwd: String? {
        let data = try? Data(contentsOf: box.alphaSessions.appendingPathComponent("local_a.json"))
        let object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return object?["cwd"] as? String
    }

    @MainActor
    func app(lister: ProbeLister = ProbeLister()) async -> AppModel {
        let model = AppModel(dependencies: box.dependencies(lister: lister))
        model.sessionFiles.defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)") ?? .standard
        await model.refresh()
        await model.sessionFiles.reload()
        return model
    }
}

@Suite @MainActor struct RenameModelTests {
    @Test func aNewNameShowsWhatWouldChange() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let model = RenameModel(app: await f.app(), kind: .rename, old: f.path, new: nil)
        await model.refresh()
        #expect(model.name == "old-name" && model.plan == nil && model.problem == nil && !model.canRun)

        model.name = "new-name"
        await model.refresh()
        #expect(model.plan?.request.new == f.renamed("new-name"))
        #expect(model.plan?.conversations == 1)
        #expect(model.blockers.isEmpty && model.canRun)
    }

    @Test func aBadNameShowsTheReason() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let model = RenameModel(app: await f.app(), kind: .rename, old: f.path, new: nil)
        model.name = "a/b"
        await model.refresh()
        #expect(model.problem == RenameRefusal.badName.errorDescription)
        #expect(model.plan == nil && !model.canRun)
    }

    @Test func aBlockerKeepsRenameOff() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let lister = ProbeLister()
        let app = await f.app(lister: lister)
        lister.set([f.box.processLine(for: f.box.alpha)])
        let model = RenameModel(app: app, kind: .rename, old: f.path, new: nil)
        model.name = "new-name"
        await model.refresh()
        #expect(model.blockers == [.app(accountId: "alpha")])
        #expect(!model.canRun)
        #expect(await model.run() == false)
        #expect(f.exists(f.path))
    }

    @Test func somethingStartedSinceTheSheetLookedStopsTheRun() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let lister = ProbeLister()
        let app = await f.app(lister: lister)
        let model = RenameModel(app: app, kind: .rename, old: f.path, new: nil)
        model.name = "new-name"
        await model.refresh()
        #expect(model.canRun)
        lister.set([f.box.processLine(for: f.box.alpha)])
        #expect(await model.run() == false)
        #expect(model.blockers == [.app(accountId: "alpha")])
        #expect(f.exists(f.path) && !f.exists(f.renamed("new-name")))
    }

    @Test func readOnlyModeRefusesAndWritesNothing() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let app = await f.app()
        app.writeGate.pausedByUser = true
        let model = RenameModel(app: app, kind: .rename, old: f.path, new: nil)
        model.name = "new-name"
        await model.refresh()
        #expect(await model.run() == false)
        #expect(model.problem?.contains("Read only mode") == true)
        #expect(f.exists(f.path) && f.recordCwd == f.path)
        #expect(!f.exists(f.box.support.appendingPathComponent("renames").path))
    }

    @Test func thePreferredAccountFollowsTheFolder() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let app = await f.app()
        app.sessionFiles.defaults.set([f.path: "beta"], forKey: SessionFilesModel.defaultAccountsKey)
        let model = RenameModel(app: app, kind: .rename, old: f.path, new: nil)
        model.name = "new-name"
        await model.refresh()
        #expect(await model.run())
        let kept = app.sessionFiles.defaults.dictionary(forKey: SessionFilesModel.defaultAccountsKey) as? [String: String]
        #expect(kept == [f.renamed("new-name"): "beta"])

        let stamp = try #require(renameRecords(in: f.box.support).first?.stamp)
        await app.undoRename(stamp: stamp)
        let back = app.sessionFiles.defaults.dictionary(forKey: SessionFilesModel.defaultAccountsKey) as? [String: String]
        #expect(back == [f.path: "beta"])
        #expect(f.exists(f.path) && f.recordCwd == f.path)
    }

    @Test func theListShowsTheNewNameAfterwards() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let app = await f.app()
        app.selection = .project("old-name")
        let model = RenameModel(app: app, kind: .rename, old: f.path, new: nil)
        model.name = "new-name"
        await model.refresh()
        #expect(await model.run())
        #expect(app.workspace.sessions.projects.map(\.full) == [f.renamed("new-name")])
        #expect(app.workspace.sessions.sessions.map(\.project) == ["new-name"])
        #expect(app.selection == .project("new-name"))
        #expect(app.toast == "Renamed to new-name")
    }

    @Test func theSheetSaysWhatComesAlong() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        try FileManager.default.createDirectory(atPath: f.path + "/node_modules", withIntermediateDirectories: true)
        let model = RenameModel(app: await f.app(), kind: .rename, old: f.path, new: nil)
        model.name = "new-name"
        await model.refresh()
        #expect(model.comingAlong == "1 conversation, settings in 1 account")
        #expect(model.staying == "words inside conversations; installed packages may need rebuilding")
    }

    @Test func activityListsTheRenameAndUndoesIt() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let app = await f.app()
        let model = RenameModel(app: app, kind: .rename, old: f.path, new: nil)
        model.name = "new-name"
        await model.refresh()
        #expect(await model.run())

        let entry = try #require(app.workspace.safety.entries.first { $0.rename != nil })
        #expect(entry.what == "Renamed old-name to new-name")
        #expect(entry.kind == .project && entry.canUndo && !entry.interrupted)

        await app.undoRename(stamp: try #require(entry.rename))
        #expect(f.exists(f.path) && !f.exists(f.renamed("new-name")))
        let after = try #require(app.workspace.safety.entries.first { $0.rename != nil })
        #expect(after.undone && !after.canUndo)
    }

    @Test func anUnfinishedRenameIsOfferedBack() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let app = await f.app()
        let model = RenameModel(app: app, kind: .rename, old: f.path, new: nil)
        model.name = "new-name"
        await model.refresh()
        #expect(await model.run())
        // As a crash would leave it: every step taken, never marked finished.
        let stamp = try #require(renameRecords(in: f.box.support).first?.stamp)
        let file = f.box.support.appendingPathComponent("renames/\(stamp)/record.json")
        var record = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        record["state"] = "running"
        try JSONSerialization.data(withJSONObject: record).write(to: file)

        await app.safetyFiles.reload()
        let entry = try #require(app.workspace.safety.entries.first { $0.rename != nil })
        #expect(entry.interrupted && entry.canUndo)

        await app.putBackRename(stamp: stamp)
        #expect(f.exists(f.path) && f.recordCwd == f.path)
        #expect(app.workspace.safety.entries.allSatisfy { $0.rename == nil })
        #expect(app.toast == "Put back")
    }

    @Test func aGoneSessionOffersTheHighestMissingFolder() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        try UIBox.writeJSON([
            "sessionId": "local_b", "cliSessionId": "22222222-2222-4222-8222-222222222222", "cwd": f.path + "/api",
            "title": "In a subfolder", "isArchived": false, "lastActivityAt": 900,
        ], to: f.box.alphaSessions.appendingPathComponent("local_b.json"))
        try FileManager.default.createDirectory(atPath: f.path + "/api", withIntermediateDirectories: true)
        let app = await f.app()
        #expect(app.workspace.sessions.sessions.allSatisfy { app.missingProjectFolder(of: $0) == nil })

        try FileManager.default.moveItem(atPath: f.path, toPath: f.renamed("moved"))
        #expect(app.workspace.sessions.sessions.count == 2)
        #expect(app.workspace.sessions.sessions.allSatisfy { app.missingProjectFolder(of: $0) == f.path })
    }

    @Test func spacesAroundTheNameAreNotPartOfIt() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let model = RenameModel(app: await f.app(), kind: .rename, old: f.path, new: nil)
        model.name = " new-name "
        await model.refresh()
        #expect(model.plan?.request.new == f.renamed("new-name"))
    }

    @Test func activityKeepsWhatStillNeedsAHand() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        try UIBox.writeJSON(["folder": f.path], to: f.box.home.appendingPathComponent(".claude/extra.json"))
        let app = await f.app()
        let model = RenameModel(app: app, kind: .rename, old: f.path, new: nil)
        model.name = "new-name"
        await model.refresh()
        #expect(await model.run())
        #expect(app.toast == "Renamed to new-name. Activity lists what still needs a hand.")
        let entry = try #require(app.workspace.safety.entries.first { $0.rename != nil })
        #expect(entry.detail.contains("Still holds the old path") && entry.detail.contains("extra.json"))
    }
}
