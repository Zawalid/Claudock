import Foundation
import Testing
@testable import ClaudeAccountsCore

/// Creates a fresh temporary directory and removes it when `cleanup` is called.
private struct TempDir {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-accounts-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: url)
    }
}

private func writeRecord(_ object: [String: Any], named name: String, in dir: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    try data.write(to: dir.appendingPathComponent(name))
}

/// A record dictionary that is eligible under the always-true context below.
private func recordDict(
    id: String,
    cwd: String = "/work/project",
    overrides: [String: Any] = [:]
) -> [String: Any] {
    var dict: [String: Any] = [
        "sessionId": "local_\(id)",
        "cliSessionId": "cli-\(id)",
        "cwd": cwd,
        "title": "Title \(id)",
        "isArchived": false,
        "lastActivityAt": 1_700_000_000_000,
        "model": "kept-untouched",
    ]
    for (key, value) in overrides { dict[key] = value }
    return dict
}

private let allExist = EligibilityContext(transcriptExists: { _ in true }, dirExists: { _ in true })

/// Writes the given dictionaries as `local_<id>.json` files and reads them back.
private func load(_ dicts: [(id: String, dict: [String: Any])]) throws -> [SessionRecord] {
    let temp = try TempDir()
    defer { temp.cleanup() }
    for entry in dicts {
        try writeRecord(entry.dict, named: "local_\(entry.id).json", in: temp.url)
    }
    let result = readRecords(in: temp.url)
    #expect(result.skipped.isEmpty)
    return result.records
}

private func single(_ overrides: [String: Any]) throws -> SessionRecord {
    let records = try load([("a", recordDict(id: "a", overrides: overrides))])
    return try #require(records.first)
}

@Suite struct RecordsTests {
    @Test func readsFieldsAndKeepsRaw() throws {
        let temp = try TempDir()
        defer { temp.cleanup() }
        let dict = recordDict(id: "a", overrides: [
            "envScopeId": "builtin_local",
            "worktreePath": "/wt",
            "spawnedFrom": ["sessionId": "local_p", "taskId": "t1"],
            "extra": ["nested": [1, 2, 3]],
        ])
        try writeRecord(dict, named: "local_a.json", in: temp.url)

        let result = readRecords(in: temp.url)
        #expect(result.skipped.isEmpty)
        let record = try #require(result.records.first)
        #expect(record.fileName == "local_a.json")
        #expect(record.sessionId == "local_a")
        #expect(record.cliSessionId == "cli-a")
        #expect(record.cwd == "/work/project")
        #expect(record.title == "Title a")
        #expect(record.isArchived == false)
        #expect(record.envScopeId == "builtin_local")
        #expect(record.worktreePath == "/wt")
        #expect(record.spawnedFromSessionId == "local_p")
        #expect(record.lastActivityAt == 1_700_000_000_000)
        #expect(record.raw["model"] as? String == "kept-untouched")
        #expect(record.raw["extra"] != nil)
        #expect(record.raw.count == dict.count)
    }

    @Test func optionalFieldsDefaultWhenAbsent() throws {
        let temp = try TempDir()
        defer { temp.cleanup() }
        try writeRecord(
            ["sessionId": "local_a", "cliSessionId": "cli-a"],
            named: "local_a.json",
            in: temp.url
        )
        let record = try #require(readRecords(in: temp.url).records.first)
        #expect(record.cwd == "")
        #expect(record.title == nil)
        #expect(record.isArchived == false)
        #expect(record.envScopeId == nil)
        #expect(record.worktreePath == nil)
        #expect(record.spawnedFromSessionId == nil)
        #expect(record.lastActivityAt == 0)
    }

    @Test func skipsUnreadableJSONAndReportsIt() throws {
        let temp = try TempDir()
        defer { temp.cleanup() }
        try writeRecord(recordDict(id: "good"), named: "local_good.json", in: temp.url)
        try Data("{ not json".utf8).write(to: temp.url.appendingPathComponent("local_bad.json"))
        try Data("[1, 2]".utf8).write(to: temp.url.appendingPathComponent("local_array.json"))
        try Data("ignore".utf8).write(to: temp.url.appendingPathComponent("notes.txt"))

        let result = readRecords(in: temp.url)
        #expect(result.records.map(\.fileName) == ["local_good.json"])
        #expect(result.skipped.map(\.file).sorted() == ["local_array.json", "local_bad.json"])
        #expect(result.skipped.allSatisfy { !$0.reason.isEmpty })
    }

    @Test func skipsRecordWithoutCliSessionId() throws {
        let temp = try TempDir()
        defer { temp.cleanup() }
        try writeRecord(["sessionId": "local_a", "cwd": "/x"], named: "local_a.json", in: temp.url)
        try writeRecord(
            ["sessionId": "local_b", "cliSessionId": ""],
            named: "local_b.json",
            in: temp.url
        )
        try writeRecord(["cliSessionId": "cli-c"], named: "local_c.json", in: temp.url)

        let result = readRecords(in: temp.url)
        #expect(result.records.isEmpty)
        #expect(result.skipped.map(\.file).sorted() == ["local_a.json", "local_b.json", "local_c.json"])
    }

    @Test func missingDirectoryReturnsNothing() throws {
        let temp = try TempDir()
        defer { temp.cleanup() }
        let result = readRecords(in: temp.url.appendingPathComponent("absent"))
        #expect(result.records.isEmpty)
        #expect(result.skipped.isEmpty)
    }

    @Test func plainRecordIsEligible() throws {
        #expect(isEligible(try single([:]), allExist))
    }

    @Test func archivedNotEligible() throws {
        #expect(!isEligible(try single(["isArchived": true]), allExist))
    }

    @Test func nonLocalEnvNotEligible() throws {
        #expect(!isEligible(try single(["envScopeId": "remote_123"]), allExist))
    }

    /// Final review M2: an envScopeId that is present but not a string is not local.
    @Test func anEnvScopeIdOfAnotherTypeIsNotLocal() throws {
        #expect(!isEligible(try single(["envScopeId": 42]), allExist))
        #expect(!isEligible(try single(["envScopeId": ["id": "remote"]]), allExist))
        // JSON null reads as absent.
        #expect(isEligible(try single(["envScopeId": NSNull()]), allExist))
    }

    @Test func missingEnvScopeIdIsLocal() throws {
        let record = try single([:])
        #expect(record.envScopeId == nil)
        #expect(isEligible(record, allExist))
        #expect(isEligible(try single(["envScopeId": "builtin_local"]), allExist))
    }

    @Test func scratchWorkspaceNotEligible() throws {
        let record = try single([
            "cwd": "/Users/x/Library/Application Support/Claude/scratch-workspaces/abc/scratch-1",
        ])
        #expect(!isEligible(record, allExist))
    }

    /// A session started in a git worktree is mirrored, because its folder is a normal folder on this Mac.
    @Test func worktreeSessionIsEligible() throws {
        let worktree = "/work/project/.claude/worktrees/w"
        let record = try single(["cwd": worktree, "worktreePath": worktree])
        #expect(isEligible(record, allExist))
    }

    /// A worktree that has been removed is not mirrored: its folder is gone, like any other missing folder.
    @Test func worktreeSessionWithRemovedFolderIsNotEligible() throws {
        let worktree = "/work/project/.claude/worktrees/w"
        let record = try single(["cwd": worktree, "worktreePath": worktree])
        let removed = EligibilityContext(transcriptExists: { _ in true }, dirExists: { $0 != worktree })
        #expect(!isEligible(record, removed))
    }

    @Test func emptyOrMissingCwdNotEligible() throws {
        #expect(!isEligible(try single(["cwd": ""]), allExist))
    }

    @Test func missingFolderOrTranscriptNotEligible() throws {
        let record = try single([:])
        let noDir = EligibilityContext(transcriptExists: { _ in true }, dirExists: { _ in false })
        let noTranscript = EligibilityContext(transcriptExists: { _ in false }, dirExists: { _ in true })
        #expect(!isEligible(record, noDir))
        #expect(!isEligible(record, noTranscript))
    }

    @Test func contextReceivesCwdAndCliSessionId() throws {
        let record = try single([:])
        let context = EligibilityContext(
            transcriptExists: { $0 == "cli-a" },
            dirExists: { $0 == "/work/project" }
        )
        #expect(isEligible(record, context))
    }

    @Test func parentInScratchFolderIsIncludedWhenChildEligible() throws {
        let records = try load([
            ("child", recordDict(id: "child", overrides: [
                "spawnedFrom": ["sessionId": "local_parent", "taskId": "t"],
            ])),
            ("parent", recordDict(id: "parent", cwd: "/x/scratch-workspaces/s/scratch-1")),
            ("other", recordDict(id: "other", cwd: "/x/scratch-workspaces/s/scratch-2")),
        ])
        let wanted = wantedSet(records, allExist)
        #expect(wanted == ["local_child.json", "local_parent.json"])
    }

    @Test func parentInWorktreeIsIncluded() throws {
        let records = try load([
            ("child", recordDict(id: "child", overrides: [
                "spawnedFrom": ["sessionId": "local_parent", "taskId": "t"],
            ])),
            ("parent", recordDict(id: "parent", overrides: ["worktreePath": "/wt"])),
        ])
        #expect(wantedSet(records, allExist) == ["local_child.json", "local_parent.json"])
    }

    @Test func parentChainIsTransitive() throws {
        let scratch = "/x/scratch-workspaces/s/scratch-1"
        let records = try load([
            ("child", recordDict(id: "child", overrides: [
                "spawnedFrom": ["sessionId": "local_mid", "taskId": "t"],
            ])),
            ("mid", recordDict(id: "mid", cwd: scratch, overrides: [
                "spawnedFrom": ["sessionId": "local_root", "taskId": "t"],
            ])),
            ("root", recordDict(id: "root", cwd: scratch)),
        ])
        #expect(
            wantedSet(records, allExist)
                == ["local_child.json", "local_mid.json", "local_root.json"]
        )
    }

    @Test func archivedParentNotIncluded() throws {
        let records = try load([
            ("child", recordDict(id: "child", overrides: [
                "spawnedFrom": ["sessionId": "local_parent", "taskId": "t"],
            ])),
            ("parent", recordDict(id: "parent", overrides: ["isArchived": true])),
        ])
        #expect(wantedSet(records, allExist) == ["local_child.json"])
    }

    @Test func parentWithRemoteEnvOrMissingTranscriptNotIncluded() throws {
        let records = try load([
            ("c1", recordDict(id: "c1", overrides: [
                "spawnedFrom": ["sessionId": "local_remote", "taskId": "t"],
            ])),
            ("remote", recordDict(id: "remote", overrides: ["envScopeId": "remote_1"])),
            ("c2", recordDict(id: "c2", overrides: [
                "spawnedFrom": ["sessionId": "local_notranscript", "taskId": "t"],
            ])),
            ("notranscript", recordDict(id: "notranscript")),
        ])
        let context = EligibilityContext(
            transcriptExists: { $0 != "cli-notranscript" },
            dirExists: { _ in true }
        )
        #expect(wantedSet(records, context) == ["local_c1.json", "local_c2.json"])
    }

    @Test func parentOfIneligibleChildNotIncluded() throws {
        let records = try load([
            ("child", recordDict(id: "child", overrides: [
                "isArchived": true,
                "spawnedFrom": ["sessionId": "local_parent", "taskId": "t"],
            ])),
            ("parent", recordDict(id: "parent", cwd: "/x/scratch-workspaces/s/scratch-1")),
        ])
        #expect(wantedSet(records, allExist).isEmpty)
    }

    @Test func spawnCycleTerminates() throws {
        let scratch = "/x/scratch-workspaces/s/scratch-1"
        let records = try load([
            ("a", recordDict(id: "a", overrides: [
                "spawnedFrom": ["sessionId": "local_b", "taskId": "t"],
            ])),
            ("b", recordDict(id: "b", cwd: scratch, overrides: [
                "spawnedFrom": ["sessionId": "local_a", "taskId": "t"],
            ])),
        ])
        #expect(wantedSet(records, allExist) == ["local_a.json", "local_b.json"])
    }

    @Test func liveContextChecksFoldersAndTranscriptGlob() throws {
        let home = try TempDir()
        let work = try TempDir()
        defer {
            home.cleanup()
            work.cleanup()
        }
        let projects = home.url.appendingPathComponent(".claude/projects/-some-project", isDirectory: true)
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: projects.appendingPathComponent("cli-present.jsonl"))
        let file = work.url.appendingPathComponent("a-file")
        try Data("x".utf8).write(to: file)

        let context = EligibilityContext.live(home: home.url)
        #expect(context.transcriptExists("cli-present"))
        #expect(!context.transcriptExists("cli-absent"))
        #expect(!context.transcriptExists(""))
        #expect(!context.transcriptExists("../escape"))
        #expect(context.dirExists(work.url.path))
        #expect(!context.dirExists(file.path))
        #expect(!context.dirExists(work.url.appendingPathComponent("nope").path))
        #expect(!context.dirExists(""))
    }
}
