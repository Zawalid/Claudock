import Foundation
import Testing
@testable import ClaudeAccountsCore

// Stopping part way, and lookalike names.

private func noGit(_ arguments: [String], _ folder: URL) throws -> String { "" }

private let fresh = "66666666-6666-4666-8666-666666666666"

private struct Crash: Error {}

private extension RenameBox {
    func swapByHand() throws {
        try shift(project, to: path(named: "held"))
        try shift(sibling, to: project)
        try shift(path(named: "held"), to: sibling)
    }
}

private func expectAsBefore(_ before: [String: Data], _ box: RenameBox, _ note: String) throws {
    let after = try box.snapshot()
    #expect(Set(after.keys) == Set(before.keys), "\(note)")
    for (file, data) in before {
        guard let now = after[file] else { continue }
        if file.hasSuffix(".jsonl"), file.contains("/projects/") { #expect(now.starts(with: data), "\(note) \(file)") }
        else { #expect(now == data, "\(note) \(file)") }
    }
}

@Test(arguments: [false, true])
func anUndoThatDiesAtAnyStepIsFinishedByPutItBack(continued: Bool) throws {
    var step = 0
    var finished = false
    while !finished {
        step += 1
        let box = try RenameBox(); defer { box.cleanup() }
        let notes = try box.note()
        try box.swapByHand()
        let before = try box.snapshot()
        let outcome = try box.reconnectAll(notes)
        // A conversation carried on since has lines after the ones the reconnect added.
        if continued {
            for (folder, id) in [(box.sibling, RenameBox.main), (box.project, RenameBox.other)] {
                let handle = try FileHandle(forWritingTo: box.transcript(folder, id))
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(RenameBox.line(folder, id, text: "more").utf8))
                try handle.close()
            }
        }
        var count = 0
        do {
            // Dies after a step is taken back and before that is written down.
            _ = try undoRename(stamp: outcome.record.stamp, world: box.world, git: noGit) { _ in
                count += 1
                if count == step { throw Crash() }
            }
            finished = true
        } catch is Crash {
            #expect(renameRecords(in: box.support).map(\.state) == [.running], "step \(step)")
            _ = try putBack(stamp: outcome.record.stamp, world: box.world, git: noGit)
        }
        try expectAsBefore(before, box, "step \(step)")
        for (folder, id) in [(box.project, RenameBox.main), (box.sibling, RenameBox.other), (box.inside.api, RenameBox.api), (box.inside.worktree, RenameBox.worktree)] {
            #expect(box.at(folder, id) == folder, "step \(step)")
        }
    }
    #expect(step > 5)
}

@Test func puttingBackWhenClaudeHasWrittenAgainHidesNothing() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    try box.shift(box.project, to: box.path(named: "new-name"))
    try box.shift(box.sibling, to: box.path(named: "site"))
    let outcome = try box.reconnectAll(notes)
    try box.lock(box.recordsFolder)
    #expect(throws: (any Error).self) { try undoRename(stamp: outcome.record.stamp, world: box.world, git: noGit) }
    try box.unlock(box.recordsFolder)
    try box.folder(box.project)
    try box.said(box.project, fresh)
    try box.write("new note\n", to: box.store(box.project).appendingPathComponent("memory/fact.md"))
    let kept = try putBack(stamp: outcome.record.stamp, world: box.world, git: noGit)
    #expect(kept == [])
    #expect(box.at(box.project, RenameBox.main) == box.project && box.at(box.project, fresh) == box.project)
    #expect(box.at(box.sibling, RenameBox.other) == box.sibling)
    #expect(box.at(box.inside.api, RenameBox.api) == box.inside.api)
    let memory = box.store(box.project).appendingPathComponent("memory")
    let notesThere = try FileManager.default.contentsOfDirectory(atPath: memory.path).filter { $0.hasPrefix("fact") }
    #expect(notesThere.count == 2, "\(notesThere)")
    #expect(try box.snapshot().keys.filter { $0.contains(".reorganizing-") } == [])
    #expect(renameRecords(in: box.support) == [])
}

@Test func whatCannotGoBackStaysListedInActivity() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    try box.shift(box.project, to: box.path(named: "new-name"))
    let outcome = try box.reconnectAll(notes)
    try box.lock(box.recordsFolder)
    #expect(throws: (any Error).self) { try undoRename(stamp: outcome.record.stamp, world: box.world, git: noGit) }
    try box.unlock(box.recordsFolder)
    try box.folder(box.project)
    try box.said(box.project, RenameBox.main)
    let kept = try putBack(stamp: outcome.record.stamp, world: box.world, git: noGit)
    #expect(kept.count == 1 && FileManager.default.fileExists(atPath: kept.first ?? ""))
    let record = renameRecords(in: box.support).first
    #expect(record?.state == .undone && record?.leftBehind == kept)
}

@Test func undoingHidesNothingMadeSinceWhenTheOldPathIsUsedAgain() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let new = box.path(named: "new-name")
    try box.shift(box.project, to: new)
    try box.folder(box.project)
    try box.said(box.project, fresh)
    let outcome = try box.reconnectAll(notes)
    let later = "77777777-7777-4777-8777-777777777777"
    try box.said(new, later)
    try box.write("later note\n", to: box.store(new).appendingPathComponent("memory/later.md"))
    _ = try undoRename(stamp: outcome.record.stamp, world: box.world, git: noGit)
    // Made in the folder's new place, so it stays there and never joins the project now at the old path.
    #expect(FileManager.default.fileExists(atPath: box.transcript(new, later).path))
    #expect(FileManager.default.fileExists(atPath: box.store(new).path + "/memory/later.md"))
    #expect(!FileManager.default.fileExists(atPath: box.transcript(box.project, later).path))
    #expect(!FileManager.default.fileExists(atPath: box.store(box.project).path + "/memory/later.md"))
    #expect(box.at(box.project, fresh) == box.project && box.at(box.project, RenameBox.main) == box.project)
    #expect(try box.snapshot().keys.filter { $0.contains(".reorganizing-") } == [])
}

@Test func whatStayedInAnEarlierTryIsStillSaid() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    try box.shift(box.project, to: box.path(named: "new-name"))
    try box.shift(box.sibling, to: box.path(named: "site"))
    let outcome = try box.reconnectAll(notes)
    try box.lock(box.recordsFolder)
    #expect(throws: (any Error).self) { try undoRename(stamp: outcome.record.stamp, world: box.world, git: noGit) }
    try box.unlock(box.recordsFolder)
    // One old name has the same conversation again, and another cannot be written into for now.
    try box.folder(box.sibling)
    try box.said(box.sibling, RenameBox.other)
    try box.folder(box.project)
    try box.said(box.project, fresh)
    try box.lock(box.store(box.project))
    #expect(throws: (any Error).self) { try putBack(stamp: outcome.record.stamp, world: box.world, git: noGit) }
    try box.unlock(box.store(box.project))
    let kept = try putBack(stamp: outcome.record.stamp, world: box.world, git: noGit)
    #expect(kept.contains { $0.hasSuffix(RenameBox.other + ".jsonl") }, "\(kept)")
    #expect(renameRecords(in: box.support).first?.leftBehind == kept)
}

@Test func nothingIsBroughtUnderANameAStayingFolderIsFiledBy() throws {
    let box = try RenameBox(name: "my app"); defer { box.cleanup() }
    let notes = try box.note()
    try box.shift(box.project, to: box.path(named: "elsewhere"))
    try box.shift(box.sibling, to: box.path(named: "my-app"))
    let plan = try planReorganize(notes, leaving: [box.project], in: box.world, git: noGit)
    #expect(plan.batch == [] && plan.held == [box.sibling])
}

@Test func aFolderThatWentMissingSinceIsNotMergedInto() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    try FileManager.default.removeItem(atPath: box.sibling)
    try box.shift(box.project, to: box.sibling)
    let plan = try planReorganize(notes, in: box.world, git: noGit)
    #expect(plan.batch == [] && plan.held.contains(box.project))
}

@Test func aWorktreeTakingAnotherMovedFoldersPlaceRaisesNoFalseWarning() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let repo = URL(fileURLWithPath: box.project)
    _ = try systemGit(["init", "-q", "-b", "main"], repo)
    _ = try systemGit(["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "one"], repo)
    let tree = box.path(named: "tree")
    _ = try systemGit(["worktree", "add", "-q", "-b", "side", tree], repo)
    let notes = try box.note()
    try box.shift(box.sibling, to: box.path(named: "site"))
    try box.shift(tree, to: box.sibling)
    try box.shift(box.project, to: box.path(named: "new-name"))
    let outcome = try performRename(try planReorganize(notes, in: box.world), world: box.world)
    #expect(outcome.record.gitProblem == nil, "\(outcome.record.gitProblem ?? "")")
    _ = try systemGit(["status"], URL(fileURLWithPath: box.sibling))
}
