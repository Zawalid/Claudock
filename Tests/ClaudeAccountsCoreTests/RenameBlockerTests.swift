import Foundation
import Testing
@testable import ClaudeAccountsCore

private struct Listed: ProcessLister {
    var output: [String]?
    struct Unreadable: Error {}
    func lines() throws -> [String] {
        guard let output else { throw Unreadable() }
        return output
    }
}

private struct Alive: ProcessInspector {
    var pids: [Int32] = []
    func facts(of pid: Int32) -> ProcessFacts? {
        pids.contains(pid)
            ? ProcessFacts(pid: pid, parent: 1, executable: "/usr/local/bin/claude", arguments: ["claude"], started: Date(timeIntervalSince1970: 0))
            : nil
    }
    func children(of pid: Int32) -> [ProcessFacts] { [] }
}

private let claude = "/Applications/Claude.app/Contents/MacOS/Claude"

private func noGit(_ arguments: [String], _ folder: URL) throws -> String { "" }

extension RenameBox {
    /// A running Claude Code session's own file, as it writes it.
    fileprivate func running(_ pid: Int32, in folder: String) throws {
        try write(#"{"pid":\#(pid),"sessionId":"s\#(pid)","cwd":"\#(folder)","status":"busy","startedAt":1000,"entrypoint":"cli"}"#,
                  to: config.appendingPathComponent("sessions/\(pid).json"))
    }

    fileprivate func blockers(_ plan: RenamePlan, apps: [String]? = [], sessions: [Int32] = []) -> [RenameBlocker] {
        renameBlockers(plan, world: world, lister: Listed(output: apps), processes: Alive(pids: sessions))
    }

    fileprivate func plan(git: GitRunner = noGit) throws -> RenamePlan {
        try planRename(rename(to: "new-name"), in: world, git: git)
    }
}

@Test func anOpenAppThatHoldsTheProjectBlocks() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let found = box.blockers(try box.plan(), apps: ["900 \(claude) --user-data-dir=\(box.secondData.path)"])
    #expect(found == [.app(accountId: "second")])
}

@Test func anOpenAppThatDoesNotIsLeftAlone() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    try FileManager.default.removeItem(at: box.secondRecords.appendingPathComponent("local_b.json"))
    let plan = try box.plan()
    #expect(plan.holdingApps == ["main"])
    #expect(box.blockers(plan, apps: ["900 \(claude) --user-data-dir=\(box.secondData.path)"]) == [])
}

@Test func anUnreadableProcessListBlocks() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    #expect(box.blockers(try box.plan(), apps: nil) == [.app(accountId: "main"), .app(accountId: "second")])
}

@Test func aSessionInASubfolderBlocks() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    try box.running(50, in: box.inside.api)
    #expect(box.blockers(try box.plan(), sessions: [50]) == [.session(folder: box.inside.api, inTerminal: true)])
}

@Test func aSessionInAWorktreeElsewhereBlocks() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let away = box.home.appendingPathComponent("away").path
    try box.folder(box.project + "/.git")
    try box.running(51, in: away + "/src")
    let project = box.project
    let plan = try box.plan { _, _ in "worktree \(project)\n\nworktree \(away)\n" }
    #expect(plan.worktrees == [box.project, away])
    #expect(box.blockers(plan, sessions: [51]) == [.session(folder: away + "/src", inTerminal: true)])
}

@Test func aSessionInTheSiblingDoesNot() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    try box.running(52, in: box.sibling)
    #expect(box.blockers(try box.plan(), sessions: [52]) == [])
}

@Test func worktreesInsideAndOutsideAreListed() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let folder = URL(fileURLWithPath: box.project, isDirectory: true)
    let inner = box.project + "/.claude/worktrees/real", outer = box.path(named: "outer")
    for arguments in [["init", "-q"], ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "core.hooksPath=/dev/null", "commit", "-q", "--allow-empty", "-m", "start"],
                      ["worktree", "add", "-q", inner], ["worktree", "add", "-q", outer]] {
        _ = try systemGit(arguments, folder)
    }
    #expect(Set(worktreePaths(of: folder, git: systemGit)) == [box.project, inner, outer])
    #expect(worktreePaths(of: URL(fileURLWithPath: box.sibling), git: systemGit) == [])
}
