import Foundation
import Testing
@testable import ClaudeAccountsCore

@Test func everythingButLettersAndDigitsBecomesADash() {
    #expect(encodedFolderName("/Users/me/My App.v2_x") == "-Users-me-My-App-v2-x")
}

@Test func subfoldersAndWorktreesBelongAndASiblingDoesNot() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let found = try conversationFolders(for: box.project, in: box.projects)
    #expect(Set(found.map(\.folder)) == [box.project, box.inside.api, box.inside.worktree])
    #expect(found.flatMap(\.transcripts).map(\.lastPathComponent).sorted() == [
        RenameBox.main + ".jsonl", RenameBox.api + ".jsonl", RenameBox.worktree + ".jsonl",
    ])
}

@Test func aFolderSharedWithALookAlikeProjectIsRefused() throws {
    let box = try RenameBox(name: "my.app"); defer { box.cleanup() }
    let alike = box.home.appendingPathComponent("Projects/my-app").path
    try box.write(RenameBox.line(alike, "alike"), to: box.store(box.project).appendingPathComponent("alike.jsonl"))
    #expect(throws: RenameRefusal.sharedFolder(alike)) { try conversationFolders(for: box.project, in: box.projects) }
}

@Test func aSubfolderAndASiblingThatEncodeAlikeAreRefused() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    // `old-name/web` and `old-name-web` are one folder to Claude.
    try box.write(RenameBox.line(box.project + "/web", "inner"), to: box.store(box.sibling).appendingPathComponent("inner.jsonl"))
    #expect(throws: RenameRefusal.sharedFolder(box.sibling)) { try conversationFolders(for: box.project, in: box.projects) }
}

@Test func anEmptyFolderComesAlongOnlyUnderItsExactName() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    try box.folder(box.store(box.project + "/empty").path)
    try box.write("- note\n", to: box.store(box.project).appendingPathComponent("memory/MEMORY.md"))
    try FileManager.default.removeItem(at: box.transcript(box.project, RenameBox.main))
    let found = try conversationFolders(for: box.project, in: box.projects)
    #expect(found.map(\.url.lastPathComponent).contains(encodedFolderName(box.project)))
    #expect(!found.map(\.url.lastPathComponent).contains(encodedFolderName(box.project + "/empty")))
}

@Test func theLinkedProjectsFolderIsReadOnce() throws {
    let box = try RenameBox(); defer { box.cleanup() }
    let first = try conversationFolders(for: box.project, in: box.projects)
    let linked = try conversationFolders(for: box.project, in: box.second.appendingPathComponent("projects"))
    #expect(first == linked)
    #expect(first.count == 3)
}

private func transcript(_ lines: [String]) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("t-\(UUID().uuidString).jsonl")
    try Data(lines.joined().utf8).write(to: url)
    return url
}

private func moved(to folder: String) -> String { #"{"type":"relocated","relocatedCwd":"\#(folder)","sessionId":"s"}"# + "\n" }

@Test func theLastRelocatedLineWins() throws {
    let url = try transcript([RenameBox.line("/t/a", "s"), moved(to: "/t/b"), moved(to: "/t/c"), RenameBox.line("/t/a", "s")])
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(recordedFolder(of: url) == "/t/c")
}

@Test func theStatsUseTheRelocatedFolder() throws {
    let url = try transcript([RenameBox.line("/t/a", "s"), moved(to: "/t/b"), moved(to: "/t/c"), RenameBox.line("/t/a", "s")])
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(readTranscriptStats(at: url).cwd == "/t/c")
}

@Test func theQuickReadingSeesARelocationAtTheEnd() throws {
    let filler = RenameBox.line("/t/a", "s", text: String(repeating: "x", count: 1000))
    let url = try transcript(Array(repeating: filler, count: 400) + [moved(to: "/t/b")])
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(peekTranscript(at: url).cwd == "/t/b")
}

@Test func aMissingFolderIsTheHighestOne() {
    let there: Set<String> = ["/", "/t", "/t/p", "/t/p/.claude", "/t/p/.claude/worktrees"]
    func missing(_ path: String) -> String? { missingFolder(above: path) { there.contains($0) } }
    #expect(missing("/t/gone/web") == "/t/gone")
    #expect(missing("/t/p/.claude/worktrees/w") == nil)
    #expect(missing("/t/p") == nil)
    #expect(missing("/t/q/.claude/worktrees/w") == "/t/q")
}
