import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

@Suite @MainActor struct ReorganizeModelTests {
    private func move(_ f: RenameUIFixture, to name: String) throws -> String {
        let new = f.renamed(name)
        try FileManager.default.createDirectory(atPath: (new as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: f.path, toPath: new)
        return new
    }

    @Test func preparingNotesTheFoldersAndCopiesTheHistory() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let app = await f.app()
        let model = ReorganizeModel(app: app)
        await model.load()
        #expect(model.stage == .prepare && model.folderCount == 1 && model.copySize > 0)
        await model.prepare()
        #expect(model.stage == .noted)
        #expect(app.reorganizing?.folders.map(\.path) == [f.path])
        #expect(model.copy.map { f.exists($0.path) } == true)
        #expect(model.instructions.contains("Do not copy"))
    }

    @Test func checkingListsWhatMovedAndReconnectingFollowsIt() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let app = await f.app()
        let model = ReorganizeModel(app: app)
        await model.load()
        await model.prepare()
        let new = try move(f, to: "group/old-name")
        await model.check()
        #expect(model.stage == .review)
        #expect(model.moved.map(\.folder.path) == [f.path] && model.gone.isEmpty)
        #expect(model.plan?.conversations == 1 && model.canReconnect)
        await model.reconnect()
        #expect(f.recordCwd == new)
        #expect(app.reorganizing == nil && model.stage == .done)
    }

    @Test func undoBringsTheNotesBackSoThatItCanBeDoneAgain() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let app = await f.app()
        let model = ReorganizeModel(app: app)
        await model.load()
        await model.prepare()
        let new = try move(f, to: "new-name")
        await model.check()
        await model.reconnect()
        #expect(app.reorganizing == nil)
        let stamp = try #require(renameRecords(in: app.dependencies.context.supportDir).first?.stamp)
        await app.undoRename(stamp: stamp)
        #expect(f.recordCwd == f.path)
        let again = ReorganizeModel(app: app)
        await again.load()
        await again.check()
        #expect(again.moved.map(\.folder.path) == [f.path] && again.canReconnect)
        await again.reconnect()
        #expect(f.recordCwd == new)
    }

    @Test func whatIsUntickedStaysNoted() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let app = await f.app()
        let model = ReorganizeModel(app: app)
        await model.load()
        await model.prepare()
        _ = try move(f, to: "new-name")
        await model.check()
        await model.include(f.path, false)
        #expect(model.plan?.batch.isEmpty == true && !model.canReconnect)
        #expect(app.reorganizing != nil && f.recordCwd == f.path)
    }

    @Test func anOpenAppKeepsItFromRunning() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let lister = ProbeLister()
        let app = await f.app(lister: lister)
        let model = ReorganizeModel(app: app)
        await model.load()
        await model.prepare()
        _ = try move(f, to: "new-name")
        lister.set([f.box.processLine(for: f.box.alpha)])
        await model.check()
        #expect(!model.blockers.isEmpty && !model.canReconnect)
    }

    @Test func aDeletedFolderWithHistoryIsGone() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let model = ReorganizeModel(app: await f.app())
        await model.load()
        await model.prepare()
        try FileManager.default.removeItem(atPath: f.path)
        await model.check()
        #expect(model.gone.map(\.folder.path) == [f.path] && model.moved.isEmpty && !model.canReconnect)
    }

    @Test func doneForgetsTheNotesAndKeepsTheCopyUntilAsked() async throws {
        let f = try RenameUIFixture(); defer { f.box.cleanup() }
        let app = await f.app()
        var trashed: [URL] = []
        let model = ReorganizeModel(app: app, trash: { trashed.append($0) })
        await model.load()
        await model.prepare()
        model.finish()
        #expect(app.reorganizing == nil)
        #expect(model.copy.map { f.exists($0.path) } == true && trashed.isEmpty)
        model.deleteCopy()
        #expect(trashed.count == 1)
    }
}
