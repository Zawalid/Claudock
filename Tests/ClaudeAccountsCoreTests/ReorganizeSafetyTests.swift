import Foundation
import Testing
@testable import ClaudeAccountsCore

// What a fresh review found could hide, swap or misfile history.

private func noGit(_ arguments: [String], _ folder: URL) throws -> String { "" }

private let fresh = "66666666-6666-4666-8666-666666666666"
private let deeper = "77777777-7777-4777-8777-777777777777"

private extension RenameBox {
    func swapByHand() throws {
        try shift(project, to: path(named: "held"))
        try shift(sibling, to: project)
        try shift(path(named: "held"), to: sibling)
    }

    var settingsFile: URL { home.appendingPathComponent(".claude.json") }

    func addSettings(_ key: String, _ tool: String, to file: URL) throws {
        let data = try JSONText(Data(contentsOf: file)).adding(#"{"allowedTools":["\#(tool)"]}"#, key: key, at: ["projects"])
        try data.write(to: file)
    }

    func asides() throws -> [String] { try snapshot().keys.filter { $0.contains(".reorganizing-") } }
}

private func expectAsBefore(_ before: [String: Data], _ box: RenameBox) throws {
    let after = try box.snapshot()
    #expect(Set(after.keys) == Set(before.keys))
    for (file, data) in before {
        guard let now = after[file] else { continue }
        // A conversation keeps what was added to it, so only its start is compared.
        if file.hasSuffix(".jsonl"), file.contains("/projects/") { #expect(now.starts(with: data), "\(file)") }
        else { #expect(now == data, "\(file)") }
    }
}

@Test func anUndoThatStoppedPartWayIsFinishedWithoutSwappingAnything() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    try box.swapByHand()
    let before = try box.snapshot()
    let outcome = try box.reconnectAll(notes)
    try box.lock(box.recordsFolder)
    #expect(throws: (any Error).self) { try undoRename(stamp: outcome.record.stamp, world: box.world, git: noGit) }
    try box.unlock(box.recordsFolder)
    #expect(renameRecords(in: box.support).map(\.state) == [.running])
    try putBack(stamp: outcome.record.stamp, world: box.world, git: noGit)
    try expectAsBefore(before, box)
}

@Test func undoIsRefusedWholeWhenAnOldNameHasHistoryAgain() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    try box.shift(box.project, to: box.path(named: "new-name"))
    let outcome = try box.reconnectAll(notes)
    try box.folder(box.project)
    try box.said(box.project, fresh)
    let before = try box.snapshot()
    #expect(throws: (any Error).self) { try undoRename(stamp: outcome.record.stamp, world: box.world, git: noGit) }
    try expectAsBefore(before, box)
    #expect(renameRecords(in: box.support).map(\.state) == [.done])
}

@Test func aFolderMovedWhereAGoneOneWasStillFollows() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let new = box.path(named: "new-name")
    try box.said(new, fresh)
    try box.addSettings(new, "Read", to: box.settingsFile)
    let notes = try box.note()
    try box.shift(box.project, to: new)
    try box.reconnectAll(notes)
    #expect(box.at(new, RenameBox.main) == new && box.at(new, fresh) == new)
    #expect(box.at(new + "/api", RenameBox.api) == new + "/api")
}

@Test func aSessionMadeInAWorktreeOfAReusedPathStays() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let third = box.path(named: "third")
    try box.shift(box.sibling, to: third)
    try box.shift(box.project, to: box.sibling)
    let tree = box.sibling + "/.claude/worktrees/fresh"
    try box.folder(tree)
    try box.said(tree, fresh)
    let record = box.recordsFolder.appendingPathComponent("local_n.json")
    try box.write(#"{"sessionId":"local_n","cliSessionId":"\#(fresh)","cwd":"\#(tree)","createdAt":9}"#, to: record)
    try box.reconnectAll(notes)
    #expect(box.at(tree, fresh) == tree)
    #expect(try box.text(record).contains(#""cwd":"\#(tree)""#))
}

@Test func aChainOntoAnOccupiedNameWritesNoNameTwice() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let third = box.path(named: "third")
    try box.addSettings(third, "Read", to: box.settingsFile)
    let notes = try box.note()
    try box.shift(box.sibling, to: third)
    try box.shift(box.project, to: box.sibling)
    try box.reconnectAll(notes)
    let keys = try box.settingsKeys()
    #expect(Set(keys).count == keys.count, "\(keys)")
    #expect(try box.allowed(box.sibling)?.contains("Bash(pwd)") == true)
}

@Test func aSafetyCopyThatFailedIsNotTakenForWholeAfterwards() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let unreadable = box.transcript(box.sibling, RenameBox.other).path
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable)
    #expect(throws: (any Error).self) { try makeSafetyCopy(notes, in: box.world) }
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable)
    let copy = try makeSafetyCopy(notes, in: box.world)
    for file in [unreadable, box.transcript(box.project, RenameBox.main).path, box.settingsFile.path] {
        #expect(FileManager.default.fileExists(atPath: copy.path + file), "\(file)")
    }
}

@Test func twoNewNamesThatClaudeFilesAlikeAreRefused() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let one = box.path(named: "web/my-app"), two = box.path(named: "web/my.app")
    try box.shift(box.project, to: one)
    try box.shift(box.sibling, to: two)
    #expect(box.fate(box.project, in: notes) == .refused(.sharedFolder(two)))
    #expect(box.fate(box.sibling, in: notes) == .refused(.sharedFolder(one)))
}

@Test func aNewNameFiledLikeAFolderThatStayedIsRefused() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    try box.shift(box.project, to: box.path(named: "old-name.web"))
    #expect(box.fate(box.project, in: notes) == .refused(.sharedFolder(box.sibling)))
}

@Test func settingsAreGainedEvenWhenNothingElseInTheFileChanges() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let new = box.path(named: "new-name")
    let file = box.second.appendingPathComponent(".claude.json")
    try box.addSettings(new, "Read", to: file)
    let notes = try box.note()
    try box.shift(box.project, to: new)
    try box.reconnectAll(notes)
    let tools = try JSONText(Data(contentsOf: file)).value(at: ["projects", new, "allowedTools"])
    #expect(tools?.contains("Edit") == true && tools?.contains("Read") == true, "\(tools ?? "none")")
}

@Test func aConversationLeftBecauseTheNewPlaceHasItIsSaid() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let new = box.path(named: "new-name")
    try box.shift(box.project, to: new)
    try box.said(new, RenameBox.main)
    let outcome = try box.reconnectAll(notes)
    #expect(outcome.leftBehind.contains { $0.hasSuffix(RenameBox.main + ".jsonl") }, "\(outcome.leftBehind)")
    for path in outcome.leftBehind { #expect(FileManager.default.fileExists(atPath: path)) }
}

@Test func aToolResultThatIsNotJSONDoesNotStopTheBatch() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    try box.write("not json, \(box.project)", to: box.store(box.project).appendingPathComponent("\(RenameBox.main)/tool-results/a.json"))
    let notes = try box.note()
    let new = box.path(named: "new-name")
    try box.shift(box.project, to: new)
    try box.reconnectAll(notes)
    #expect(box.at(new, RenameBox.main) == new)
}

@Test func leavingAParentLeavesEverythingThatMovedWithIt() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let deep = box.inside.api + "/deep"
    try box.folder(deep)
    try box.said(deep, deeper)
    let notes = try box.note()
    try box.shift(box.project, to: box.path(named: "new-name"))
    #expect(try planReorganize(notes, leaving: [box.project], in: box.world, git: noGit).batch == [])
}

@Test func aWorktreeMovedWithItsRepositoryKeepsWorking() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let repo = URL(fileURLWithPath: box.project)
    _ = try systemGit(["init", "-q", "-b", "main"], repo)
    _ = try systemGit(["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "one"], repo)
    let tree = box.path(named: "tree")
    _ = try systemGit(["worktree", "add", "-q", "-b", "side", tree], repo)
    // Claude never ran in the worktree: it is noted because the repository lists it.
    let notes = try box.note()
    #expect(notes.folders.contains { $0.path == tree })
    let new = box.path(named: "group/repo"), newTree = box.path(named: "group/tree")
    try box.shift(box.project, to: new)
    try box.shift(tree, to: newTree)
    let outcome = try performRename(try planReorganize(notes, in: box.world), world: box.world)
    #expect(outcome.record.gitProblem == nil)
    _ = try systemGit(["status"], URL(fileURLWithPath: newTree))
    #expect(try systemGit(["worktree", "list"], URL(fileURLWithPath: new)).contains(newTree))
}

@Test func aFolderOutsideTheHomeIsNotedToo() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let outside = box.root.path + "/elsewhere/repo"
    try box.folder(outside)
    try box.said(outside, fresh)
    #expect(try box.note().folders.contains { $0.path == outside })
}

@Test func aFolderRecordedThroughALinkHasNotMoved() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    try FileManager.default.createSymbolicLink(atPath: box.home.path + "/link", withDestinationPath: box.projectsRoot)
    let through = box.home.path + "/link/old-name-web"
    try box.said(through, fresh)
    let notes = try box.note()
    #expect(box.fate(through, in: notes) == .unchanged)
    try box.shift(box.sibling, to: box.path(named: "site"))
    #expect(box.fate(through, in: notes) == .moved(to: box.path(named: "site"), with: nil))
}

@Test func aDiskGivenAnotherNumberByARestartIsStillFollowed() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    var notes = try box.note()
    for index in notes.folders.indices { notes.folders[index].number?.device = 987_654 }
    let new = box.path(named: "new-name")
    try box.shift(box.project, to: new)
    #expect(box.fate(box.project, in: notes) == .moved(to: new, with: nil))
    #expect(box.fate(box.sibling, in: notes) == .unchanged)
}

@Test func nothingPutAsideIsLeftAfterAnUndo() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    try box.shift(box.project, to: box.path(named: "new-name"))
    try box.folder(box.project)
    try box.said(box.project, fresh)
    let outcome = try box.reconnectAll(notes)
    _ = try undoRename(stamp: outcome.record.stamp, world: box.world, git: noGit)
    #expect(try box.asides() == [])
}
