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

private let second = "99999999-9999-4999-8999-999999999999"

@Test func historyAlreadyUnderAGivenUpNameIsNotMovedAgain() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let third = box.path(named: "third")
    try box.shift(box.sibling, to: third)
    try box.moveAlong(box.sibling, to: third)
    try box.shift(box.project, to: box.sibling)
    try box.moveAlong(box.project, to: box.sibling)
    _ = try box.reconnectAll(notes)
    #expect(box.at(box.sibling, RenameBox.main) == box.sibling)
    #expect(box.at(third, RenameBox.other) == third)
    #expect(!FileManager.default.fileExists(atPath: box.transcript(third, RenameBox.main).path))
}

@Test func historiesSwappedByHandStaySwapped() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let held = box.path(named: "held")
    try box.shift(box.project, to: held)
    try box.shift(box.sibling, to: box.project)
    try box.shift(held, to: box.sibling)
    try box.moveAlong(box.project, to: held)
    try box.moveAlong(box.sibling, to: box.project)
    try box.moveAlong(held, to: box.sibling)
    _ = try box.reconnectAll(notes)
    #expect(box.at(box.sibling, RenameBox.main) == box.sibling)
    #expect(box.at(box.project, RenameBox.other) == box.project)
}

@Test func aNewProjectAtTheOldPathKeepsItsMemory() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let new = box.path(named: "new-name")
    try box.shift(box.project, to: new)
    try box.moveAlong(box.project, to: new)
    try box.folder(box.project)
    try box.said(box.project, second)
    let index = box.store(box.project).appendingPathComponent("memory/MEMORY.md")
    try box.write("- [Other](other.md) - belongs to the new project\n", to: index)
    _ = try box.reconnectAll(notes)
    #expect(try box.text(index).contains("belongs to the new project"))
    #expect(!(try box.text(box.store(new).appendingPathComponent("memory/MEMORY.md"))).contains("new project"))
    #expect(box.at(new, RenameBox.main) == new)
}

@Test func aConversationFiledUnderAFolderThatStayedIsNotWrittenTo() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let id = "55555555-5555-4555-8555-555555555555"
    try box.write(RenameBox.line(box.project, id), to: box.transcript(box.sibling, id))
    let notes = try box.note()
    try box.shift(box.project, to: box.path(named: "new-name"))
    let before = try box.text(box.transcript(box.sibling, id))
    _ = try box.reconnectAll(notes)
    #expect(try box.text(box.transcript(box.sibling, id)) == before)
}

@Test func whatStayedUnderTheOldNameStillFollowsTheFolder() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    try box.write("note\n", to: box.store(box.project).appendingPathComponent("memory/early.md"))
    let notes = try box.note()
    // Made after the notes, then only the noted conversation was moved to the new name by hand.
    try box.said(box.project, second)
    let new = box.path(named: "new-name")
    try box.shift(box.project, to: new)
    try FileManager.default.createDirectory(at: box.store(new), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: box.transcript(box.project, RenameBox.main), to: box.transcript(new, RenameBox.main))
    _ = try box.reconnectAll(notes)
    #expect(FileManager.default.fileExists(atPath: box.store(new).path + "/memory/early.md"))
    #expect(box.at(new, second) == new)
    #expect(box.at(new, RenameBox.main) == new)
}
