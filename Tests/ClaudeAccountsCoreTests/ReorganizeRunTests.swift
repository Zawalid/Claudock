import Foundation
import Testing
@testable import ClaudeAccountsCore

private func noGit(_ arguments: [String], _ folder: URL) throws -> String { "" }

extension RenameBox {
    @discardableResult
    func reconnectAll(_ notes: Preparation, leaving: Set<String> = []) throws -> RenameOutcome {
        try performRename(try planReorganize(notes, leaving: leaving, in: world, git: noGit), world: world, git: noGit)
    }

    /// The folder a conversation says it is in, looked for in the history that folder would have.
    func at(_ folder: String, _ id: String) -> String? { recordedFolder(of: transcript(folder, id)) }

    func settingsKeys() throws -> [String] {
        try JSONText(Data(contentsOf: home.appendingPathComponent(".claude.json"))).members(at: ["projects"])?.map(\.key) ?? []
    }

    func allowed(_ folder: String) throws -> String? {
        try JSONText(Data(contentsOf: home.appendingPathComponent(".claude.json"))).value(at: ["projects", folder, "allowedTools"])
    }

    func said(_ cwd: String, _ id: String) throws { try write(Self.line(cwd, id), to: transcript(cwd, id)) }
}

private let fresh = "66666666-6666-4666-8666-666666666666"

@Test func manyMovedFoldersAreReconnectedAtOnce() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let app = box.projectsRoot + "/mac-apps/old-name"
    let web = box.projectsRoot + "/websites/site"
    try box.shift(box.project, to: app)
    try box.shift(box.sibling, to: web)
    let plan = try planReorganize(notes, in: box.world, git: noGit)
    #expect(plan.conversations == 4 && plan.memoryNotes == 1)
    let outcome = try performRename(plan, world: box.world, git: noGit)
    #expect(outcome.leftBehind == [])
    #expect(outcome.record.batch?.map(\.new).sorted() == [app, app + "/.claude/worktrees/w", app + "/api", web].sorted())
    #expect(box.at(app, RenameBox.main) == app && box.at(app + "/api", RenameBox.api) == app + "/api")
    #expect(box.at(web, RenameBox.other) == web)
    #expect(box.exists(box.store(app).path + "/memory/fact.md"))
    for (file, data) in try box.snapshot() where file.hasSuffix(".json") {
        #expect(try JSONText(data).rewriting(plan.mapping, collisions: .keepExisting).changed == 0, "\(file) still holds an old path")
    }
    let record = try box.text(box.recordsFolder.appendingPathComponent("local_z.json"))
    #expect(record.contains(#""cwd":"\#(web)""#))
}

@Test func twoFoldersThatTradePlacesKeepTheirOwnHistory() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    try box.shift(box.project, to: box.path(named: "held"))
    try box.shift(box.sibling, to: box.project)
    try box.shift(box.path(named: "held"), to: box.sibling)
    let outcome = try box.reconnectAll(notes)
    #expect(outcome.leftBehind == [])
    #expect(box.at(box.sibling, RenameBox.main) == box.sibling && box.at(box.project, RenameBox.other) == box.project)
    #expect(box.at(box.sibling + "/api", RenameBox.api) == box.sibling + "/api")
    #expect(box.exists(box.store(box.sibling).path + "/memory/fact.md"))
    #expect(try box.allowed(box.sibling)?.contains("Bash(ls)") == true)
    #expect(try box.allowed(box.project)?.contains("Bash(pwd)") == true)
    #expect(try box.allowed(box.project)?.contains("Bash(ls)") == false)
    #expect(try box.text(box.recordsFolder.appendingPathComponent("local_z.json")).contains(#""cwd":"\#(box.project)""#))
}

@Test func aFolderCanTakeTheNameAnotherGaveUp() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let third = box.path(named: "third")
    try box.shift(box.sibling, to: third)
    try box.shift(box.project, to: box.sibling)
    try box.reconnectAll(notes)
    #expect(box.at(third, RenameBox.other) == third && box.at(box.sibling, RenameBox.main) == box.sibling)
    #expect(!box.exists(box.transcript(box.project, RenameBox.main).path))
}

@Test func aFolderPutInsideANewOneWithItsOldNameFollows() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let inner = box.project + "/old-name"
    try box.shift(box.project, to: box.path(named: "held"))
    try box.folder(box.project)
    try box.shift(box.path(named: "held"), to: inner)
    let outcome = try box.reconnectAll(notes)
    #expect(outcome.leftBehind == [])
    #expect(box.at(inner, RenameBox.main) == inner && box.at(inner + "/api", RenameBox.api) == inner + "/api")
    #expect(try box.settingsKeys().contains(inner))
}

@Test func whatWasSaidAtTheNewPlaceMeanwhileIsKept() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let new = box.path(named: "new-name")
    try box.shift(box.project, to: new)
    try box.said(new, fresh)
    try box.reconnectAll(notes)
    #expect(box.at(new, RenameBox.main) == new && box.at(new, fresh) == new)
}

@Test func aConversationMadeAtAReusedPathStaysThere() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let new = box.path(named: "new-name")
    try box.shift(box.project, to: new)
    try box.folder(box.project)
    try box.said(box.project, fresh)
    try box.write(#"{"sessionId":"local_n","cliSessionId":"\#(fresh)","cwd":"\#(box.project)","createdAt":9}"#,
                  to: box.recordsFolder.appendingPathComponent("local_n.json"))
    try box.reconnectAll(notes)
    #expect(box.at(new, RenameBox.main) == new)
    #expect(box.at(box.project, fresh) == box.project)
    #expect(try box.text(box.recordsFolder.appendingPathComponent("local_n.json")).contains(#""cwd":"\#(box.project)""#))
}

@Test func whatIsLeftOutStaysAsItWas() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    let new = box.path(named: "new-name")
    try box.shift(box.project, to: new)
    try box.shift(box.sibling, to: box.path(named: "site"))
    try box.reconnectAll(notes, leaving: [box.project])
    #expect(box.at(box.project, RenameBox.main) == box.project)
    #expect(box.at(box.inside.api, RenameBox.api) == box.inside.api)
    #expect(box.at(box.path(named: "site"), RenameBox.other) == box.path(named: "site"))
}

@Test func aReorganizationThatFailsLeavesEverythingAsItWas() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    try box.shift(box.project, to: box.path(named: "new-name"))
    let before = try box.snapshot()
    let plan = try planReorganize(notes, in: box.world, git: noGit)
    try box.lock(box.recordsFolder)
    #expect(throws: RenameFailure.self) { try performRename(plan, world: box.world, git: noGit) }
    try box.unlock(box.recordsFolder)
    let after = try box.snapshot()
    let changed = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
    #expect(changed == [])
}

@Test func oneUndoPutsAllOfClaudesRecordsBack() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let notes = try box.note()
    try box.shift(box.project, to: box.path(named: "held"))
    try box.shift(box.sibling, to: box.project)
    try box.shift(box.path(named: "held"), to: box.sibling)
    let before = try box.snapshot()
    let outcome = try box.reconnectAll(notes)
    _ = try undoRename(stamp: outcome.record.stamp, world: box.world, git: noGit)
    let after = try box.snapshot()
    for (file, data) in before {
        let now = try #require(after[file], "\(file) is missing")
        // A conversation keeps what was added to it, so only its start is compared.
        if file.hasSuffix(".jsonl"), file.contains("/projects/"), !file.hasSuffix("history.jsonl") {
            #expect(now.starts(with: data), "\(file)")
        } else {
            #expect(now == data, "\(file)")
        }
    }
    #expect(Set(after.keys) == Set(before.keys))
}
