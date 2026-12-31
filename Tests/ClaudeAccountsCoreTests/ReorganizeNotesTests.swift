import Foundation
import Testing
@testable import ClaudeAccountsCore

extension RenameBox {
    var projectsRoot: String { (project as NSString).deletingLastPathComponent }

    /// Moves a folder by hand, as Finder would, making the folders on the way.
    func shift(_ from: String, to: String) throws {
        try FileManager.default.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: from, toPath: to)
    }

    func note() throws -> Preparation { try noteFolders(in: world, now: Date(timeIntervalSince1970: 1_800_000_000)) }

    func fate(_ path: String, in notes: Preparation) -> FolderFate? {
        followFolders(notes, in: world).first { $0.folder.path == path }?.fate
    }
}

@Test func everyFolderClaudeKnowsIsNotedWithItsConversations() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let byPath = Dictionary(uniqueKeysWithValues: notes.folders.map { ($0.path, $0) })
    #expect(Set(byPath.keys) == [box.project, box.sibling, box.inside.api, box.inside.worktree])
    #expect(byPath[box.project]?.conversations == [RenameBox.main])
    #expect(byPath[box.project]?.memory == ["MEMORY.md", "fact.md"])
    #expect(byPath[box.inside.api]?.conversations == [RenameBox.api])
    #expect(notes.folders.allSatisfy { $0.number != nil })
}

@Test func theNotesAreKeptUntilDiscarded() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    try saveNotes(notes, in: box.support)
    #expect(savedNotes(in: box.support) == notes)
    discardNotes(in: box.support)
    #expect(savedNotes(in: box.support) == nil)
}

@Test func aMovedFolderIsFollowedAndWhatIsInItGoesWithIt() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let new = box.projectsRoot + "/mac-apps/renamed"
    try box.shift(box.project, to: new)
    #expect(box.fate(box.project, in: notes) == .moved(to: new, with: nil))
    #expect(box.fate(box.inside.api, in: notes) == .moved(to: new + "/api", with: box.project))
    #expect(box.fate(box.sibling, in: notes) == .unchanged)
}

@Test func aFolderTakenOutOfItsParentFollowsItself() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    try box.shift(box.inside.api, to: box.projectsRoot + "/api-alone")
    #expect(box.fate(box.inside.api, in: notes) == .moved(to: box.projectsRoot + "/api-alone", with: nil))
    #expect(box.fate(box.project, in: notes) == .unchanged)
}

@Test func deletedTrashedAndRecreatedFoldersAreGone() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    try box.shift(box.sibling, to: box.home.path + "/.Trash/sibling")
    #expect(box.fate(box.sibling, in: notes) == .gone)
    try FileManager.default.removeItem(atPath: box.project)
    try box.folder(box.project)
    #expect(box.fate(box.project, in: notes) == .gone)
}

@Test func aRemovedSubfolderGoesWithItsParent() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    try FileManager.default.removeItem(atPath: box.inside.worktree)
    let notes = try box.note()
    let new = box.path(named: "new-name")
    try box.shift(box.project, to: new)
    #expect(box.fate(box.inside.worktree, in: notes) == .moved(to: new + "/.claude/worktrees/w", with: box.project))
}

@Test func twoFoldersThatShareOneHistoryFolderAreRefused() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let other = box.projectsRoot + "/old/name"
    try box.folder(other)
    try box.write(RenameBox.line(other, "55555555-5555-4555-8555-555555555555"),
                  to: box.transcript(other, "55555555-5555-4555-8555-555555555555"))
    let notes = try box.note()
    try box.shift(box.project, to: box.path(named: "new-name"))
    #expect(box.fate(box.project, in: notes) == .refused(.sharedFolder(other)))
}
