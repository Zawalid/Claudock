import Foundation
import Testing
@testable import ClaudeAccountsCore

@Test func worktreesStillWorkAfterTheirRepositoryIsMoved() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let folder = URL(fileURLWithPath: box.project)
    _ = try systemGit(["init", "-q", "-b", "main"], folder)
    _ = try systemGit(["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "one"], folder)
    let outside = box.path(named: "tree-outside")
    _ = try systemGit(["worktree", "add", "-q", "-b", "side", outside], folder)
    let notes = try box.note()
    let new = box.path(named: "group/repo")
    try box.shift(box.project, to: new)
    let outcome = try performRename(try planReorganize(notes, in: box.world), world: box.world)
    #expect(outcome.record.gitProblem == nil)
    _ = try systemGit(["status"], URL(fileURLWithPath: outside))
    #expect(try systemGit(["worktree", "list"], URL(fileURLWithPath: new)).contains(outside))
}

@Test func theSafetyCopyHoldsEveryFileThatMayChange() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    #expect(safetyCopySize(notes, in: box.world) > 0)
    let copy = try makeSafetyCopy(notes, in: box.world)
    let before = try box.snapshot()
    try box.shift(box.project, to: box.path(named: "new-name"))
    let plan = try planReorganize(notes, in: box.world)
    let touched = plan.files + plan.histories + plan.transcripts
    for path in touched where path.hasPrefix(box.home.path) && !path.hasPrefix(box.path(named: "new-name")) {
        let name = String(path.dropFirst(box.home.path.count + 1))
        #expect(try Data(contentsOf: URL(fileURLWithPath: copy.path + path)) == before[name], "\(name)")
    }
    #expect(FileManager.default.fileExists(atPath: copy.path + box.project + "/.claude/settings.local.json"))
}

@Test func filesAndLinksThatStillNameAnOldPathAreListed() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let skill = box.config.appendingPathComponent("skills/ship/SKILL.md")
    try box.write("Run it from \(box.project)/api.\n", to: skill)
    try box.write("Only \(box.project)-web here.\n", to: box.config.appendingPathComponent("agents/a.md"))
    try FileManager.default.createSymbolicLink(atPath: box.path(named: "shortcut"), withDestinationPath: box.project + "/api")
    let new = box.path(named: "new-name")
    let found = mentions(of: [RenameRequest(kind: .reconnect, old: box.project, new: new)], in: box.world)
    #expect(Set(found) == [skill.path, box.path(named: "shortcut"), box.store(box.project).path + "/memory/fact.md"])
}

@Test func theInstructionsNameTheFolderAndForbidCopying() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let text = moveInstructions(try box.note(), home: box.home)
    #expect(text.contains("Leave ~/.claude") && text.contains("Claudock moves it"))
    #expect(text.contains("~/Projects") && text.contains("mv") && text.contains("Do not copy"))
    #expect(!text.contains("—") && !text.contains("–"))
}
