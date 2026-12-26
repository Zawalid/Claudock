import Foundation
import Testing
@testable import ClaudeAccountsCore

private func relative(_ paths: [String], in box: RenameBox) -> [String] {
    paths.map { String($0.dropFirst(box.home.path.count + 1)) }.sorted()
}

@Test func theyNameEveryPlaceThatWouldChange() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let plan = try planRename(box.rename(to: "new-name"), in: box.world)
    let store = ".claude/projects/" + encodedFolderName(box.project)
    let records = "Library/Application Support/Claude/claude-code-sessions/org/user/"
    #expect(relative(plan.files, in: box) == [
        ".claude-second/.claude.json",
        ".claude.json",
        ".claude/plugins/installed_plugins.json",
        store + "/sessions-index.json",
        ".claude/settings.json",
        "Library/Application Support/Claude-Second/claude-code-sessions/org/user/local_b.json",
        records + "backlog/tasks.json",
        records + "local_a.json",
        records + "scheduled-tasks.json",
        "Library/Application Support/Claude/claude_desktop_config.json",
        "Library/Application Support/Claude/git-worktrees.json",
        "Projects/old-name/.claude/settings.local.json",
        "Projects/old-name/.mcp.json",
    ].sorted())
    #expect(relative(plan.histories, in: box) == [".claude/history.jsonl"])
    #expect(plan.transcripts.count == 3)
    #expect(plan.moves.count == 3)
    #expect(plan.moves.allSatisfy { !$0.merges })
    #expect(plan.conversations == 3)
    #expect(plan.memoryNotes == 1)
    #expect(plan.holdingApps == ["main", "second"])
    #expect(plan.mapping.map(box.project + "/api/x") == box.path(named: "new-name") + "/api/x")
    let linked = box.second.path + "/projects/" + encodedFolderName(box.project) + "/a.jsonl"
    #expect(plan.mapping.map(linked) == box.second.path + "/projects/" + encodedFolderName(box.path(named: "new-name")) + "/a.jsonl")
}

@Test func planningWritesNothing() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    func dates() throws -> [String: Date] {
        try box.snapshot().keys.reduce(into: [:]) { out, name in
            out[name] = try FileManager.default.attributesOfItem(atPath: box.home.path + "/" + name)[.modificationDate] as? Date
        }
    }
    let before = try box.snapshot(), when = try dates()
    _ = try planRename(box.rename(to: "new-name"), in: box.world)
    #expect(try box.snapshot() == before)
    #expect(try dates() == when)
}

@Test(arguments: [
    ("", RenameRefusal.badName), ("a/b", .badName), (".", .badName), ("..", .badName), ("a:b", .badName),
    ("café", .unsupportedCharacters), (String(repeating: "a", count: 220), .tooLong),
])
func aBadNewNameIsRefused(name: String, refusal: RenameRefusal) throws {
    let box = try RenameBox(); defer { box.cleanup() }
    #expect(throws: refusal) { try planRename(box.rename(to: name), in: box.world) }
}

@Test func aNameInUseIsRefusedButACapitalIsNot() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    try box.folder(box.path(named: "taken"))
    #expect(throws: RenameRefusal.nameTaken) { try planRename(box.rename(to: "taken"), in: box.world) }
    let plan = try planRename(box.rename(to: "Old-Name"), in: box.world)
    #expect(plan.moves.allSatisfy { !$0.merges })
}

@Test func theHomeFolderAClaudeFolderAndALinkAreRefused() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    func request(_ old: String) -> RenameRequest {
        RenameRequest(kind: .rename, old: old, new: (old as NSString).deletingLastPathComponent + "/other")
    }
    for folder in [box.home.path, box.config.path, box.home.path + "/Library/Application Support"] {
        #expect(throws: RenameRefusal.protectedFolder(folder)) { try planRename(request(folder), in: box.world) }
    }
    let link = box.path(named: "linked")
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: box.project)
    #expect(throws: RenameRefusal.link(link)) { try planRename(request(link), in: box.world) }
    let gone = box.path(named: "gone")
    #expect(throws: RenameRefusal.missing(gone)) { try planRename(request(gone), in: box.world) }
}

@Test func historyUnderTheNewNameRefusesARenameButNotAReconnect() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let new = box.path(named: "new-name")
    try box.write(RenameBox.line(new, "later"), to: box.transcript(new, "later"))
    #expect(throws: RenameRefusal.historyExists(new)) { try planRename(box.rename(to: "new-name"), in: box.world) }

    let request = try box.moveByHand(to: "new-name")
    let plan = try planRename(request, in: box.world)
    #expect(plan.moves.filter(\.merges).count == 1)
}

@Test func reconnectingAFolderThatIsStillThereIsRefused() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    try box.folder(box.path(named: "new-name"))
    let request = RenameRequest(kind: .reconnect, old: box.project, new: box.path(named: "new-name"))
    #expect(throws: RenameRefusal.stillThere(box.project)) { try planRename(request, in: box.world) }
}

@Test func aConversationThatIsNowhereRefuses() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    // One that no longer exists at all is nobody's problem.
    try box.write(#"{"sessionId":"local_d","cliSessionId":"deleted","cwd":"\#(box.project)"}"#,
                  to: box.recordsFolder.appendingPathComponent("local_d.json"))
    _ = try planRename(box.rename(to: "new-name"), in: box.world)
    // One that sits where Claudock would not look means the folder's name is not what it computes.
    try box.write(RenameBox.line(box.path(named: "elsewhere"), "astray"),
                  to: box.projects.appendingPathComponent("-another-name/astray.jsonl"))
    try box.write(#"{"sessionId":"local_c","cliSessionId":"astray","cwd":"\#(box.project)","title":"Astray"}"#,
                  to: box.recordsFolder.appendingPathComponent("local_c.json"))
    #expect(throws: RenameRefusal.conversationNotFound("Astray")) { try planRename(box.rename(to: "new-name"), in: box.world) }
}

@Test func anUnreadableFileRefuses() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let bad = box.recordsFolder.appendingPathComponent("local_bad.json")
    try box.write(#"{"cwd":"\#(box.project)""#, to: bad)
    #expect(throws: RenameRefusal.unreadable(bad.path)) { try planRename(box.rename(to: "new-name"), in: box.world) }
}

@Test func permissionRulesAreListed() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    try box.write(#"{"permissions":{"allow":["Read(/\#(box.sibling)/**)"],"deny":["Bash(cat \#(box.project)/.env)"]}}"#,
                  to: box.second.appendingPathComponent("settings.json"))
    let plan = try planRename(box.rename(to: "new-name"), in: box.world)
    #expect(plan.rulesLeft.sorted() == [
        "Bash(cat \(box.project)/.env)", "Edit(/\(box.project)/src/**)", "Read(/\(box.project)/**)",
    ])
}
