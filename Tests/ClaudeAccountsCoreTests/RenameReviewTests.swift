import Foundation
import Testing
@testable import ClaudeAccountsCore

// What the review of the whole feature found, one test each.

private func noGit(_ arguments: [String], _ folder: URL) throws -> String { "" }

extension RenameBox {
    fileprivate var settingsFile: URL { home.appendingPathComponent(".claude.json") }

    fileprivate func run(_ request: RenameRequest, git: GitRunner = noGit) throws -> RenameOutcome {
        try performRename(try planRename(request, in: world, git: git), world: world, git: git)
    }
}

@Test func undoTurnsBackNestedPathsInAFileWrittenSince() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let files = [box.settingsFile, box.mainData.appendingPathComponent("git-worktrees.json"),
                 box.mainData.appendingPathComponent("claude_desktop_config.json")]
    let before = try files.map { try box.text($0) }
    let stamp = try box.run(try box.moveByHand(to: "new-name")).record.stamp
    // Claude and its app write these again.
    let since: [(String, String)] = [
        (#""numStartups": 3"#, #""numStartups": 4"#), (":7}", ":9}"), (#""trustedFolders":["#, #""trustedFolders":["/y","#),
    ]
    for (file, change) in zip(files, since) {
        try box.write(try box.text(file).replacingOccurrences(of: change.0, with: change.1), to: file)
    }
    _ = try box.undo(stamp)
    for ((file, change), original) in zip(zip(files, since), before) {
        #expect(try box.text(file) == original.replacingOccurrences(of: change.0, with: change.1))
    }
}

@Test func aFolderChosenThroughALinkIsReconnectedUnderItsRealPath() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    _ = try box.moveByHand(to: "new-name")
    let link = box.home.appendingPathComponent("Link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: box.home.appendingPathComponent("Projects"))
    let request = RenameRequest(kind: .reconnect, old: box.project, new: link.path + "/new-name")
    #expect(try planRename(request, in: box.world, git: noGit).request.new == box.path(named: "new-name"))
}

@Test func conversationFoldersMovedByHandAreStillReconnected() throws {
    // The new name starts like the old one, which a search by name alone would take for a folder inside it.
    let box = try RenameBox(name: "app"); defer { box.cleanup() }
    let request = try box.moveByHand(to: "app-2")
    let new = box.path(named: "app-2")
    for (old, moved) in [(box.project, new), (box.inside.api, new + "/api"), (box.inside.worktree, new + "/.claude/worktrees/w")] {
        try FileManager.default.moveItem(at: box.store(old), to: box.store(moved))
    }
    let plan = try planRename(request, in: box.world, git: noGit)
    #expect(plan.conversations == 3)
    #expect(plan.moves.isEmpty)
    _ = try performRename(plan, world: box.world, git: noGit)
    #expect(recordedFolder(of: box.transcript(new, RenameBox.main)) == new)
    #expect(recordedFolder(of: box.transcript(new + "/api", RenameBox.api)) == new + "/api")
}

@Test func aFolderWhoseOldNameIsTooLongIsRefused() throws {
    let box = try RenameBox(name: String(repeating: "a", count: 140)); defer { box.cleanup() }
    #expect(encodedFolderName(box.project).count > 200)
    #expect(throws: RenameRefusal.tooLong) { try planRename(box.rename(to: "short"), in: box.world, git: noGit) }
}

@Test func aRenameThatStoppedPartWayBlocksOthersOverIt() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let first = try box.run(box.rename(to: "new-name")).record
    let new = box.path(named: "new-name")
    var stopped = first
    stopped.stamp = "stopped"
    stopped.date = first.date.addingTimeInterval(5)
    stopped.request = RenameRequest(kind: .rename, old: new, new: box.path(named: "newer"))
    stopped.state = .running
    stopped.steps = []
    try FileManager.default.createDirectory(
        at: recordURL(box.support, "stopped").deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try writeJSONAtomically(stopped, to: recordURL(box.support, "stopped"))

    let again = RenameRequest(kind: .rename, old: new, new: box.path(named: "other"))
    #expect(throws: RenameRefusal.interrupted("new-name")) { try planRename(again, in: box.world, git: noGit) }
    #expect(throws: RenameRefusal.interrupted("new-name")) { try box.undo(first.stamp) }
}

@Test func undoGoesThroughWhenAFileItChangedIsGoneSince() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let stamp = try box.run(try box.moveByHand(to: "new-name")).record.stamp
    try FileManager.default.removeItem(at: box.recordsFolder.appendingPathComponent("local_a.json"))
    try FileManager.default.removeItem(at: box.transcript(box.path(named: "new-name"), RenameBox.main))
    #expect(try box.undo(stamp).record.state == .undone)
    #expect(recordedFolder(of: box.transcript(box.inside.api, RenameBox.api)) == box.inside.api)
}

@Test func undoFinishesWhenAFoldedEntryIsGoneSince() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let new = box.path(named: "new-name")
    try box.write(#"{"projects":{"\#(new)":{"allowedTools":["Stale"]},"\#(box.project)":{"allowedTools":["Bash(ls)"]}}}"#,
                  to: box.settingsFile)
    let stamp = try box.run(box.rename(to: "new-name")).record.stamp
    try box.write(#"{"projects":{}}"#, to: box.settingsFile)
    #expect(try box.undo(stamp).record.state == .undone)
    #expect(box.exists(box.project))
    #expect(renameRecords(in: box.support).map(\.state) == [.undone])
}

@Test func whatStillNeedsAHandStaysInTheRecord() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    try box.folder(box.project + "/.git")
    try box.write(#"{"folder":"\#(box.project)"}"#, to: box.config.appendingPathComponent("extra.json"))
    let project = box.project
    let failing: GitRunner = { arguments, _ in
        if arguments.contains("list") { return "worktree \(project)\n\nworktree /elsewhere/wt\n" }
        throw GitFailure(message: "no")
    }
    _ = try box.run(box.rename(to: "new-name"), git: failing)
    let record = try #require(renameRecords(in: box.support).first)
    #expect(record.gitProblem?.contains("worktree repair") == true)
    #expect(record.leftBehind == [box.config.appendingPathComponent("extra.json").path])
}

@Test func worktreesOfARepositoryInsideTheFolderAreRepaired() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let library = URL(fileURLWithPath: box.project + "/vendor/lib", isDirectory: true)
    try box.folder(library.path)
    let quiet = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
    _ = try systemGit(["init", "-q"], library)
    _ = try systemGit(quiet + ["commit", "--allow-empty", "-qm", "x"], library)
    _ = try systemGit(quiet + ["worktree", "add", "-q", library.path + "/wt"], library)
    _ = try systemGit(quiet + ["worktree", "add", "-q", box.home.path + "/outside"], library)

    let plan = try planRename(box.rename(to: "new-name"), in: box.world)
    // Sessions in a worktree kept elsewhere have to be closed too.
    #expect(plan.worktrees.contains(box.home.path + "/outside"))
    #expect(try performRename(plan, world: box.world).gitProblem == nil)

    let moved = box.path(named: "new-name") + "/vendor/lib"
    for worktree in [moved + "/wt", box.home.path + "/outside"] {
        #expect(throws: Never.self) { try systemGit(["status", "--porcelain"], URL(fileURLWithPath: worktree, isDirectory: true)) }
    }
}

@Test func aFolderInsideClaudesOwnFoldersIsRefused() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    for folder in [box.config.path + "/plugins/mine", box.mainData.path + "/mine"] {
        try box.folder(folder)
        let request = RenameRequest(kind: .rename, old: folder, new: (folder as NSString).deletingLastPathComponent + "/other")
        #expect(throws: RenameRefusal.protectedFolder(folder)) { try planRename(request, in: box.world, git: noGit) }
    }
}

@Test func anAccentedFolderIsRenamedOnlyWhenItsConversationsAreFound() throws {
    let box = try RenameBox(name: "Éditeur"); defer { box.cleanup() }
    #expect(try planRename(box.rename(to: "editor"), in: box.world, git: noGit).conversations == 3)
    for folder in [box.project, box.inside.api, box.inside.worktree] {
        try FileManager.default.removeItem(at: box.store(folder))
    }
    #expect(throws: RenameRefusal.unsupportedCharacters) { try planRename(box.rename(to: "editor"), in: box.world, git: noGit) }
}

@Test func aWorktreeFolderDeletedByHandIsNotAProblem() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let repository = URL(fileURLWithPath: box.project, isDirectory: true)
    let quiet = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
    _ = try systemGit(["init", "-q"], repository)
    _ = try systemGit(quiet + ["commit", "--allow-empty", "-qm", "x"], repository)
    _ = try systemGit(quiet + ["worktree", "add", "-q", box.project + "/gone"], repository)
    try FileManager.default.removeItem(atPath: box.project + "/gone")

    #expect(try performRename(try planRename(box.rename(to: "new-name"), in: box.world), world: box.world).gitProblem == nil)
}
