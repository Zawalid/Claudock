import Foundation
import Testing
@testable import ClaudeAccountsCore

// Whoever moves the folders may move Claude's history along with them.

private func noGit(_ arguments: [String], _ folder: URL) throws -> String { "" }

private let fresh = "88888888-8888-4888-8888-888888888888"

private extension RenameBox {
    func moveAlong(_ old: String, to new: String) throws {
        try FileManager.default.moveItem(at: store(old), to: store(new))
    }

    func date(_ folder: String, _ id: String) throws -> Date? {
        try FileManager.default.attributesOfItem(atPath: transcript(folder, id).path)[.modificationDate] as? Date
    }
}

@Test func historyMovedBeforeReconnectStillLearnsItsNewFolder() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    try box.write("note\n", to: box.store(box.project).appendingPathComponent("memory/early.md"))
    let notes = try box.note()
    let new = box.path(named: "new-name")
    try box.shift(box.project, to: new)
    try box.moveAlong(box.project, to: new)
    try box.moveAlong(box.inside.api, to: new + "/api")
    try box.moveAlong(box.inside.worktree, to: new + "/.claude/worktrees/w")
    let plan = try planReorganize(notes, in: box.world, git: noGit)
    #expect(plan.conversations == 3 && plan.memoryNotes >= 1, "\(plan.conversations) \(plan.memoryNotes)")
    _ = try performRename(plan, world: box.world, git: noGit)
    #expect(box.at(new, RenameBox.main) == new)
    #expect(box.at(new + "/api", RenameBox.api) == new + "/api")
    #expect(box.at(new + "/.claude/worktrees/w", RenameBox.worktree) == new + "/.claude/worktrees/w")
}

@Test func aNewConversationAtTheOldPathIsLeftAlone() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let new = box.path(named: "new-name")
    try box.shift(box.project, to: new)
    try box.moveAlong(box.project, to: new)
    try box.folder(box.project)
    try box.said(box.project, fresh)
    let outcome = try box.reconnectAll(notes)
    #expect(box.at(box.project, fresh) == box.project)
    #expect(box.at(new, RenameBox.main) == new)
    _ = try undoRename(stamp: outcome.record.stamp, world: box.world, git: noGit)
    #expect(box.at(new, RenameBox.main) == box.project)
}

@Test func reconnectingKeepsEachConversationsDate() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let then = Date(timeIntervalSince1970: 1_790_000_000)
    let notes = try box.note()
    try FileManager.default.setAttributes([.modificationDate: then], ofItemAtPath: box.transcript(box.project, RenameBox.main).path)
    let new = box.path(named: "new-name")
    try box.shift(box.project, to: new)
    let outcome = try box.reconnectAll(notes)
    #expect(box.at(new, RenameBox.main) == new)
    #expect(try box.date(new, RenameBox.main) == then)
    _ = try undoRename(stamp: outcome.record.stamp, world: box.world, git: noGit)
    #expect(try box.date(box.project, RenameBox.main) == then)
}
