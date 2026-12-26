import Foundation
import Testing
@testable import ClaudeAccountsCore

private func noGit(_ arguments: [String], _ folder: URL) throws -> String { "" }

extension RenameBox {
    var new: String { path(named: "new-name") }
    var newStore: URL { store(new) }
    var oldStore: URL { store(project) }

    /// A project renamed by hand and worked in since, so both names have history and memory.
    static func reconnect() throws -> RenameBox {
        let box = try RenameBox()
        _ = try box.moveByHand(to: "new-name")
        try box.write("- [Here](here.md)\n- [Shared](shared.md)\n", to: box.oldStore.appendingPathComponent("memory/MEMORY.md"))
        try box.write("here", to: box.oldStore.appendingPathComponent("memory/here.md"))
        try box.write("the old folder's note", to: box.oldStore.appendingPathComponent("memory/shared.md"))
        try box.write(line(box.new, "later"), to: box.transcript(box.new, "later"))
        try box.write("- [There](there.md)\n- [Shared](shared.md)\n", to: box.newStore.appendingPathComponent("memory/MEMORY.md"))
        try box.write("there", to: box.newStore.appendingPathComponent("memory/there.md"))
        try box.write("the new folder's note", to: box.newStore.appendingPathComponent("memory/shared.md"))
        try box.write(#"{"entries":[]}"#, to: box.newStore.appendingPathComponent("sessions-index.json"))
        try box.write("""
        {"projects":{"\(box.project)":{"allowedTools":["Bash(ls)","Own"],"mcpServers":{"local":{"command":"\(box.project)/bin/serve"}}},\
        "\(box.new)":{"allowedTools":["Own"],"mcpServers":{"theirs":{"command":"x"}}}}}
        """, to: box.home.appendingPathComponent(".claude.json"))
        return box
    }

    func performReconnect() throws -> RenameOutcome {
        let request = RenameRequest(kind: .reconnect, old: project, new: new)
        return try performRename(try planRename(request, in: world, git: noGit), world: world, git: noGit)
    }

    func entry(_ folder: String) throws -> [String: Any]? {
        let data = try Data(contentsOf: home.appendingPathComponent(".claude.json"))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (object?["projects"] as? [String: Any])?[folder] as? [String: Any]
    }
}

@Test func bothSidesMemoryIsIndexed() throws {
    let box = try RenameBox.reconnect(); defer { box.cleanup() }
    let outcome = try box.performReconnect()
    let index = try box.text(box.newStore.appendingPathComponent("memory/MEMORY.md"))
    #expect(index == "- [There](there.md)\n- [Shared](shared.md)\n- [Here](here.md)\n- [Shared](shared-from-old-name.md)\n")
    #expect(try box.text(box.newStore.appendingPathComponent("memory/shared.md")) == "the new folder's note")
    #expect(try box.text(box.newStore.appendingPathComponent("memory/shared-from-old-name.md")) == "the old folder's note")
    #expect(try box.text(box.newStore.appendingPathComponent("memory/here.md")) == "here")
    #expect(outcome.keptBeside == ["shared-from-old-name.md"])
    #expect(outcome.leftBehind == [])
}

@Test func conversationsFromBothSidesAreInOneFolder() throws {
    let box = try RenameBox.reconnect(); defer { box.cleanup() }
    _ = try box.performReconnect()
    for id in [RenameBox.main, "later"] { #expect(box.exists(box.transcript(box.new, id).path)) }
    #expect(box.exists(box.newStore.appendingPathComponent("\(RenameBox.main)/subagents/agent-1.jsonl").path))
    #expect(recordedFolder(of: box.transcript(box.new, RenameBox.main)) == box.new)
    #expect(!box.exists(box.oldStore.path))
    #expect(try box.text(box.newStore.appendingPathComponent("sessions-index.json")) == #"{"entries":[]}"#)
    #expect(try box.text(box.recordsFolder.appendingPathComponent("local_a.json")).contains(#""cwd":"\#(box.new)""#))
}

@Test func theNewEntryGainsToolsItLackedAndKeepsItsOwn() throws {
    let box = try RenameBox.reconnect(); defer { box.cleanup() }
    _ = try box.performReconnect()
    let entry = try #require(try box.entry(box.new))
    #expect(entry["allowedTools"] as? [String] == ["Own", "Bash(ls)"])
    let servers = try #require(entry["mcpServers"] as? [String: [String: Any]])
    #expect(servers.keys.sorted() == ["local", "theirs"])
    #expect(servers["local"]?["command"] as? String == box.new + "/bin/serve")
    // The old entry is not touched.
    #expect(try box.entry(box.project)?["allowedTools"] as? [String] == ["Bash(ls)", "Own"])
}

@Test func undoLeavesWhatWasMadeSinceAndRestoresBothIndexes() throws {
    let box = try RenameBox.reconnect(); defer { box.cleanup() }
    let before = try box.snapshot()
    let stamp = try box.performReconnect().record.stamp

    // Work done in the reconnected folder afterwards.
    try box.write(RenameBox.line(box.new, "since"), to: box.transcript(box.new, "since"))
    let index = box.newStore.appendingPathComponent("memory/MEMORY.md")
    try box.write(try box.text(index) + "- [Since](since.md)\n", to: index)
    let history = box.config.appendingPathComponent("history.jsonl")
    let sinceLine = #"{"display":"since","project":"\#(box.new)"}"# + "\n"
    try box.write(try box.text(history) + sinceLine, to: history)
    let resumed = box.transcript(box.new, RenameBox.main)
    try box.write(try box.text(resumed) + RenameBox.line(box.new, RenameBox.main), to: resumed)

    let outcome = try undoRename(stamp: stamp, world: box.world, git: noGit)
    #expect(outcome.record.state == .undone)
    #expect(box.exists(box.transcript(box.new, "since").path) && box.exists(box.transcript(box.new, "later").path))
    #expect(try box.text(index) == "- [There](there.md)\n- [Shared](shared.md)\n- [Since](since.md)\n")
    #expect(recordedFolder(of: box.transcript(box.project, RenameBox.main)) == box.project)
    #expect(try box.text(history).hasSuffix(sinceLine))
    #expect(try box.text(history).contains(#""project":"\#(box.project)""#))
    let after = try box.snapshot()
    for file in before.keys where !file.hasSuffix("history.jsonl") && !file.hasSuffix(RenameBox.main + ".jsonl")
        && !file.hasSuffix(encodedFolderName(box.new) + "/memory/MEMORY.md") {
        #expect(after[file] == before[file], "\(file) differs")
    }
}

@Test func aLeftoverEntryIsFoldedIntoTheRenamedOne() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let new = box.path(named: "new-name")
    try box.write("""
    {"projects":{"\(new)":{"allowedTools":["Stale"],"mcpServers":{"old":{"command":"y"}}},"\(box.project)":{"allowedTools":["Bash(ls)"]}}}
    """, to: box.home.appendingPathComponent(".claude.json"))
    let request = box.rename(to: "new-name")
    _ = try performRename(try planRename(request, in: box.world, git: noGit), world: box.world, git: noGit)
    let entry = try #require(try box.entry(new))
    #expect(entry["allowedTools"] as? [String] == ["Bash(ls)", "Stale"])
    #expect((entry["mcpServers"] as? [String: Any])?.keys.sorted() == ["old"])
}

@Test func thePlanListsTheNotesThatWillBeKeptBeside() throws {
    let box = try RenameBox.reconnect(); defer { box.cleanup() }
    let request = RenameRequest(kind: .reconnect, old: box.project, new: box.new)
    #expect(try planRename(request, in: box.world, git: noGit).clashingNotes == ["shared.md"])
}
