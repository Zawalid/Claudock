import Foundation
import Testing
@testable import ClaudeAccountsCore

private func noGit(_ arguments: [String], _ folder: URL) throws -> String { "" }

extension RenameBox {
    func perform(to name: String) throws -> RenameOutcome {
        try performRename(try planRename(rename(to: name), in: world, git: noGit), world: world, git: noGit)
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
}

/// The snapshot's name for a file under the home.
private func name(_ url: URL, in box: RenameBox) -> String { String(url.path.dropFirst(box.home.path.count + 1)) }

@Test func everyPlaceHoldsTheNewPathAfterwards() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let new = box.path(named: "new-name")
    let plan = try planRename(box.rename(to: "new-name"), in: box.world, git: noGit)
    let outcome = try performRename(plan, world: box.world, git: noGit)
    #expect(outcome.leftBehind == [])
    #expect(outcome.record.state == .done)
    #expect(!box.exists(box.project) && box.exists(new + "/.claude/worktrees/w"))
    #expect(!box.exists(box.store(box.project).path) && box.exists(box.store(new + "/api").path))
    for (file, data) in try box.snapshot() where file.hasSuffix(".json") {
        let left = try JSONText(data).rewriting(plan.mapping, collisions: .replaceExisting).changed
        #expect(left == 0, "\(file) still holds the old path")
    }
    let settings = try box.text(box.home.appendingPathComponent(".claude.json"))
    #expect(settings.contains(#""\#(new)": {"#) && settings.contains(#""lastCost": 1.50"#))
    let history = try box.text(box.config.appendingPathComponent("history.jsonl"))
    #expect(history.contains(#""display":"cd \#(box.project) && ls","project":"\#(new)""#))
    let record = try box.text(box.recordsFolder.appendingPathComponent("local_a.json"))
    #expect(record.contains(#""title":"Work on \#(box.project)","cwd":"\#(new)""#))
    #expect(record.contains(#""writtenBranches":["\#(new)\u0000main"]"#))
    let rules = try box.text(box.config.appendingPathComponent("settings.json"))
    #expect(rules.contains("Edit(/\(box.project)/src/**)") && rules.contains("cd \(box.project) && true"))
}

@Test func conversationsAndNotesAreTheSameBytes() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let before = try box.snapshot()
    let new = box.path(named: "new-name")
    _ = try box.perform(to: "new-name")
    let moved = box.transcript(new + "/api", RenameBox.api)
    let line = #"{"type":"relocated","relocatedCwd":"\#(new)/api","sessionId":"\#(RenameBox.api)"}"# + "\n"
    let original = try #require(before[name(box.transcript(box.inside.api, RenameBox.api), in: box)])
    #expect(try Data(contentsOf: moved) == original + Data(line.utf8))
    #expect(recordedFolder(of: moved) == new + "/api")
    for file in ["memory/fact.md", "memory/MEMORY.md", "\(RenameBox.main)/subagents/agent-1.jsonl"] {
        #expect(try Data(contentsOf: box.store(new).appendingPathComponent(file)) == before[name(box.store(box.project).appendingPathComponent(file), in: box)])
    }
}

@Test func theSiblingIsUntouched() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let files = [box.transcript(box.sibling, RenameBox.other), box.recordsFolder.appendingPathComponent("local_z.json")]
    let before = try files.map { try Data(contentsOf: $0) }
    _ = try box.perform(to: "new-name")
    #expect(try files.map { try Data(contentsOf: $0) } == before)
    #expect(try box.text(box.home.appendingPathComponent(".claude.json")).contains(#""\#(box.sibling)": {"allowedTools": ["Bash(pwd)"]}"#))
}

@Test func aFailureHalfwayLeavesEverythingAsItWas() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let before = try box.snapshot()
    let plan = try planRename(box.rename(to: "new-name"), in: box.world, git: noGit)
    try box.lock(box.recordsFolder)
    defer { try? box.unlock(box.recordsFolder) }
    #expect(throws: RenameFailure.self) { try performRename(plan, world: box.world, git: noGit) }
    #expect(try box.snapshot() == before)
    // Nothing is left to put back.
    #expect(renameRecords(in: box.support) == [])
}

@Test func theRecordSaysWhatWasDone() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let outcome = try box.perform(to: "new-name")
    #expect(renameRecords(in: box.support) == [outcome.record])
    #expect(outcome.record.steps.first == .moved(from: box.project, to: box.path(named: "new-name")))
    #expect(!box.exists(box.support.appendingPathComponent("renames/\(outcome.record.stamp)/manifest.json").path))
}

@Test func onlyTheCapitalsCanChange() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let outcome = try box.perform(to: "Old-Name")
    #expect(outcome.leftBehind == [])
    let parent = (box.project as NSString).deletingLastPathComponent
    #expect(try FileManager.default.contentsOfDirectory(atPath: parent).contains("Old-Name"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: box.projects.path).contains(encodedFolderName(box.path(named: "Old-Name"))))
    #expect(try box.text(box.recordsFolder.appendingPathComponent("local_a.json")).contains("/Old-Name\""))
}

@Test func aHistoryLineAddedMeanwhileSurvives() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let url = box.config.appendingPathComponent("history.jsonl")
    let mapping = PathMapping(pairs: [.init(old: box.project, new: box.path(named: "new-name"))], home: box.home.path)
    var appended = false
    try rewriteFile(url.path) { data in
        if !appended {
            appended = true
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(#"{"display":"late","project":"\#(box.project)"}"#.utf8 + [0x0A]))
            try handle.close()
        }
        return rewritingLines(data, mapping).data
    }
    #expect(try box.text(url).contains(#"{"display":"late","project":"\#(box.path(named: "new-name"))"}"#))
}

@Test func aRewrittenFileKeepsItsPermissionsAndALinkStaysALink() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let settings = box.home.appendingPathComponent(".claude.json")
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settings.path)
    let linked = box.config.appendingPathComponent("settings.json")
    let kept = box.home.appendingPathComponent("dotfiles/settings.json")
    try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: linked, to: kept)
    try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: kept)
    _ = try box.perform(to: "new-name")
    #expect(try FileManager.default.attributesOfItem(atPath: settings.path)[.posixPermissions] as? Int == 0o600)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: linked.path) == kept.path)
    #expect(try box.text(kept).contains(box.path(named: "new-name")))
}

extension RenameBox {
    func undo(_ stamp: String) throws -> RenameOutcome { try undoRename(stamp: stamp, world: world, git: noGit) }
}

@Test func undoRestoresEveryFileButTheAppendedLines() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let before = try box.snapshot()
    let stamp = try box.perform(to: "new-name").record.stamp
    let outcome = try box.undo(stamp)
    #expect(outcome.record.state == .undone && outcome.leftBehind == [])
    let after = try box.snapshot()
    #expect(Set(after.keys) == Set(before.keys))
    let transcripts = [(box.project, RenameBox.main), (box.inside.api, RenameBox.api), (box.inside.worktree, RenameBox.worktree)]
        .map { name(box.transcript($0.0, $0.1), in: box) }
    for (file, data) in before {
        if transcripts.contains(file) { #expect(after[file]?.starts(with: data) == true) } else { #expect(after[file] == data, "\(file) differs") }
    }
    #expect(recordedFolder(of: box.transcript(box.project, RenameBox.main)) == box.project)
    // Only the rename that was undone is listed.
    #expect(renameRecords(in: box.support).map(\.state) == [.undone])
}

@Test func aConversationMadeSinceGoesBackToo() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let stamp = try box.perform(to: "new-name").record.stamp
    let new = box.path(named: "new-name")
    try box.write(RenameBox.line(new, "since"), to: box.transcript(new, "since"))
    _ = try box.undo(stamp)
    #expect(recordedFolder(of: box.transcript(box.project, "since")) == box.project)
}

@Test func aFoldedSettingsEntryComesBackOnUndo() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let settings = box.home.appendingPathComponent(".claude.json")
    let new = box.path(named: "new-name")
    try box.write(#"{"projects":{"\#(new)":{"allowedTools":["Stale"]},"\#(box.project)":{"allowedTools":["Bash(ls)"]}}}"#, to: settings)
    let stamp = try box.perform(to: "new-name").record.stamp
    #expect(try box.text(settings) == #"{"projects":{"\#(new)":{"allowedTools":["Bash(ls)","Stale"]}}}"#)
    _ = try box.undo(stamp)
    #expect(try box.text(settings) == #"{"projects":{"\#(box.project)":{"allowedTools":["Bash(ls)"]},"\#(new)":{"allowedTools":["Stale"]}}}"#)
}

@Test func undoTwiceIsRefused() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let stamp = try box.perform(to: "new-name").record.stamp
    _ = try box.undo(stamp)
    #expect(throws: RenameRefusal.alreadyUndone) { try box.undo(stamp) }
}

@Test func undoAfterAnotherRenameIsRefused() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let first = try box.perform(to: "new-name").record.stamp
    let again = RenameRequest(kind: .rename, old: box.path(named: "new-name"), new: box.path(named: "newer"))
    let second = try performRename(try planRename(again, in: box.world, git: noGit), world: box.world,
                                   now: Date().addingTimeInterval(5), git: noGit).record.stamp
    #expect(throws: RenameRefusal.renamedSince(box.path(named: "new-name"))) { try box.undo(first) }
    _ = try box.undo(second)
    _ = try box.undo(first)
    #expect(box.exists(box.project))
}

@Test func undoIsRefusedWhenTheOldNameIsTakenAgain() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let stamp = try box.perform(to: "new-name").record.stamp
    try box.folder(box.project)
    #expect(throws: RenameRefusal.nameTaken) { try box.undo(stamp) }
}

@Test func anUnfinishedRenameCanBePutBack() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let before = try box.snapshot()
    let new = box.path(named: "new-name")
    let plan = try planRename(box.rename(to: "new-name"), in: box.world, git: noGit)
    let session = try BackupSession(root: renamesRoot(box.support), label: "rename")
    var run = RenameRun(session: session, mapping: plan.mapping, record: RenameRecord(
        stamp: session.stamp, date: Date(), request: plan.request, state: .running, steps: [], mapping: plan.mapping, worktrees: []
    ))
    try run.move(box.project, to: new)
    try run.rewrite(box.home.appendingPathComponent(".claude.json").path, collisions: .replaceExisting)
    #expect(renameRecords(in: box.support).map(\.state) == [.running])
    #expect(throws: RenameRefusal.unfinished) { try box.undo(session.stamp) }
    // Before putting it back, sessions under either name have to be closed.
    let asked = try putBackPlan(stamp: session.stamp, world: box.world)
    #expect(asked.request == RenameRequest(kind: .reconnect, old: new, new: box.project))

    try putBack(stamp: session.stamp, world: box.world, git: noGit)
    #expect(try box.snapshot() == before)
    #expect(renameRecords(in: box.support) == [])
}
