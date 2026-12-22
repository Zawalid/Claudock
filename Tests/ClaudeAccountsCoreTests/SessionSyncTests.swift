import Foundation
import Testing
@testable import ClaudeAccountsCore

/// A lister whose output can change between calls, to simulate Claude starting between plan and apply.
private final class MutableLister: ProcessLister, @unchecked Sendable {
    private let lock = NSLock()
    private var output: [String]

    init(_ output: [String] = ["1 /usr/sbin/cfprefsd"]) { self.output = output }

    func set(_ lines: [String]) {
        lock.lock()
        defer { lock.unlock() }
        output = lines
    }

    func lines() throws -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return output
    }
}

private let allExist = EligibilityContext(transcriptExists: { _ in true }, dirExists: { _ in true })

/// Two signed-in copies, A and B, each with an org folder, plus a backup root. Not thread-safe.
private struct Box {
    let root: URL
    let a: AccountCopy
    let b: AccountCopy
    let aDir: URL
    let bDir: URL
    let backups: URL
    let lister = MutableLister()

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-accounts-tests-\(UUID().uuidString)", isDirectory: true)
        let aData = root.appendingPathComponent("A", isDirectory: true)
        let bData = root.appendingPathComponent("B", isDirectory: true)
        aDir = aData.appendingPathComponent("claude-code-sessions/acc/org", isDirectory: true)
        bDir = bData.appendingPathComponent("claude-code-sessions/acc/org", isDirectory: true)
        backups = root.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: aDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bDir, withIntermediateDirectories: true)
        a = AccountCopy(id: "a", label: "A", badge: "A", isDefault: false, dataDir: aData.path)
        b = AccountCopy(id: "b", label: "B", badge: "B", isDefault: false, dataDir: bData.path)
    }

    var running: RunningCopies { RunningCopies(lister: lister) }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    func startClaude(_ copy: AccountCopy) {
        lister.set(["42 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=\(copy.dataDir)"])
    }

    func backupSession() throws -> BackupSession {
        try BackupSession(root: backups, label: "sync")
    }

    func fileNames(in dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }
}

/// A record that is eligible under `allExist`. The dictionary also carries keys the sync must not touch.
private func record(
    _ id: String,
    cli: String? = nil,
    activity: Int = 1_000,
    extra: [String: Any] = [:]
) -> [String: Any] {
    var dict: [String: Any] = [
        "sessionId": "local_\(id)",
        "cliSessionId": cli ?? "cli-\(id)",
        "cwd": "/work/project",
        "title": "Title \(id)",
        "isArchived": false,
        "lastActivityAt": activity,
        "model": "model-of-\(id)",
    ]
    for (key, value) in extra { dict[key] = value }
    return dict
}

@discardableResult
private func write(_ dict: [String: Any], id: String, in dir: URL) throws -> URL {
    let data = try JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
    let url = dir.appendingPathComponent("local_\(id).json")
    try data.write(to: url)
    return url
}

private func readDict(_ url: URL) throws -> [String: Any] {
    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    return try #require(object as? [String: Any])
}

private func names(_ records: [SessionRecord]) -> [String] {
    records.map(\.fileName).sorted()
}

@Suite struct SessionSyncTests {
    @Test func addsMissingEligibleRecord() throws {
        let box = try Box()
        defer { box.cleanup() }
        let source = try write(record("one"), id: "one", in: box.aDir)
        let backup = try box.backupSession()

        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        #expect(names(plan.adds) == ["local_one.json"])
        #expect(plan.refreshes.isEmpty)
        #expect(plan.skippedBecauseRunning == false)

        let written = try applySessionSync(plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running).written

        #expect(written == 1)
        let copied = box.bDir.appendingPathComponent("local_one.json")
        #expect(try Data(contentsOf: copied) == Data(contentsOf: source))
        try backup.finish()
        let manifest = try loadManifest(backup)
        #expect(manifest.added == [copied.path])
    }

    @Test func addsAreByteForByteEvenWhenJSONIsOddlyFormatted() throws {
        let box = try Box()
        defer { box.cleanup() }
        let odd = """
        {  "sessionId" : "local_odd",
        \t"cliSessionId":"cli-odd","cwd":"/work/project",
          "isArchived":false, "lastActivityAt": 1000.0,  "unknown": {"z":1,"a":[1,2]}
        }

        """
        try Data(odd.utf8).write(to: box.aDir.appendingPathComponent("local_odd.json"))
        let backup = try box.backupSession()
        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)

        _ = try applySessionSync(plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running)

        let copied = try Data(contentsOf: box.bDir.appendingPathComponent("local_odd.json"))
        #expect(copied == Data(odd.utf8))
    }

    @Test func neverOverwritesExistingRecord() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("one", activity: 5_000), id: "one", in: box.aDir)
        let existing = try write(
            record("one", activity: 9_000, extra: ["title": "Renamed in B"]), id: "one", in: box.bDir
        )
        let before = try Data(contentsOf: existing)
        let backup = try box.backupSession()

        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        let written = try applySessionSync(plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running).written

        #expect(plan.adds.isEmpty)
        #expect(written == 0)
        #expect(try Data(contentsOf: existing) == before)
    }

    @Test func doesNotOverwriteAnUnreadableDestinationRecord() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("one"), id: "one", in: box.aDir)
        let broken = box.bDir.appendingPathComponent("local_one.json")
        try Data("not json".utf8).write(to: broken)
        let backup = try box.backupSession()

        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        let written = try applySessionSync(plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running).written

        #expect(plan.adds.isEmpty)
        #expect(written == 0)
        #expect(try Data(contentsOf: broken) == Data("not json".utf8))
    }

    @Test func applyDoesNotOverwriteAFileThatAppearedAfterPlanning() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("one"), id: "one", in: box.aDir)
        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        let late = try write(record("one", extra: ["title": "late"]), id: "one", in: box.bDir)
        let before = try Data(contentsOf: late)
        let backup = try box.backupSession()

        let written = try applySessionSync(plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running).written

        #expect(written == 0)
        #expect(try Data(contentsOf: late) == before)
    }

    @Test func refreshesPointersWhenSourceNewer() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(
            record("one", cli: "cli-new", activity: 9_000, extra: [
                "priorCliSessionIds": ["cli-old", "cli-mid"],
                "lastAssistantCliSessionId": "cli-assistant",
                "title": "Source title",
                "model": "source-model",
            ]),
            id: "one", in: box.aDir
        )
        let destination = try write(
            record("one", cli: "cli-old", activity: 1_000, extra: [
                "title": "Destination title",
                "model": "dest-model",
                "destOnly": "keep me",
            ]),
            id: "one", in: box.bDir
        )
        let backup = try box.backupSession()

        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        #expect(plan.adds.isEmpty)
        #expect(names(plan.refreshes) == ["local_one.json"])

        let written = try applySessionSync(plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running).written

        #expect(written == 1)
        let result = try readDict(destination)
        #expect(result["cliSessionId"] as? String == "cli-new")
        #expect(result["priorCliSessionIds"] as? [String] == ["cli-old", "cli-mid"])
        #expect(result["lastAssistantCliSessionId"] as? String == "cli-assistant")
        #expect((result["lastActivityAt"] as? NSNumber)?.intValue == 9_000)
        #expect(result["title"] as? String == "Destination title")
        #expect(result["model"] as? String == "dest-model")
        #expect(result["destOnly"] as? String == "keep me")
        #expect(result["sessionId"] as? String == "local_one")

        try backup.finish()
        let manifest = try loadManifest(backup)
        #expect(manifest.refreshed.count == 1)
        #expect(manifest.refreshed[0].path == destination.path)
        let original = try readDict(URL(fileURLWithPath: manifest.refreshed[0].backup))
        #expect(original["cliSessionId"] as? String == "cli-old")
    }

    @Test func refreshLeavesAbsentSourcePointerKeysAlone() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("one", cli: "cli-new", activity: 9_000), id: "one", in: box.aDir)
        let destination = try write(
            record("one", cli: "cli-old", activity: 1_000, extra: ["priorCliSessionIds": ["keep"]]),
            id: "one", in: box.bDir
        )
        let backup = try box.backupSession()
        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)

        _ = try applySessionSync(plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running)

        let result = try readDict(destination)
        #expect(result["cliSessionId"] as? String == "cli-new")
        #expect(result["priorCliSessionIds"] as? [String] == ["keep"])
        #expect(result["lastAssistantCliSessionId"] == nil)
    }

    @Test func doesNotRefreshWhenEqualOrOlder() throws {
        let box = try Box()
        defer { box.cleanup() }
        // Equal activity, different conversation.
        try write(record("equal", cli: "cli-a", activity: 5_000), id: "equal", in: box.aDir)
        let equal = try write(record("equal", cli: "cli-b", activity: 5_000), id: "equal", in: box.bDir)
        // Older source.
        try write(record("older", cli: "cli-a", activity: 4_000), id: "older", in: box.aDir)
        let older = try write(record("older", cli: "cli-b", activity: 6_000), id: "older", in: box.bDir)
        // Newer source but same conversation id.
        try write(record("same", cli: "cli-x", activity: 8_000), id: "same", in: box.aDir)
        let same = try write(record("same", cli: "cli-x", activity: 2_000), id: "same", in: box.bDir)
        let snapshot = try [equal, older, same].map { try Data(contentsOf: $0) }
        let backup = try box.backupSession()

        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        let written = try applySessionSync(plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running).written

        #expect(plan.adds.isEmpty)
        #expect(plan.refreshes.isEmpty)
        #expect(written == 0)
        #expect(try [equal, older, same].map { try Data(contentsOf: $0) } == snapshot)
    }

    @Test func doesNotRefreshRecordsThatAreNotWanted() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("one", cli: "cli-new", activity: 9_000, extra: ["isArchived": true]), id: "one", in: box.aDir)
        try write(record("one", cli: "cli-old", activity: 1_000), id: "one", in: box.bDir)

        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)

        #expect(plan.adds.isEmpty)
        #expect(plan.refreshes.isEmpty)
    }

    @Test func skipsIneligibleRecords() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("archived", extra: ["isArchived": true]), id: "archived", in: box.aDir)
        try write(record("scratch", extra: ["cwd": "/x/scratch-workspaces/y"]), id: "scratch", in: box.aDir)
        try write(record("good"), id: "good", in: box.aDir)

        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)

        #expect(names(plan.adds) == ["local_good.json"])
    }

    @Test func mirrorsParentOfEligibleChild() throws {
        let box = try Box()
        defer { box.cleanup() }
        // The parent lives in a scratch folder, so it is not eligible itself, only usable.
        try write(
            record("parent", extra: ["cwd": "/x/scratch-workspaces/p"]), id: "parent", in: box.aDir
        )
        try write(
            record("child", extra: ["spawnedFrom": ["sessionId": "local_parent"]]), id: "child", in: box.aDir
        )
        let backup = try box.backupSession()

        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        #expect(names(plan.adds) == ["local_child.json", "local_parent.json"])

        let written = try applySessionSync(plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running).written

        #expect(written == 2)
        #expect(try box.fileNames(in: box.bDir) == ["local_child.json", "local_parent.json"])
    }

    @Test func skipsWhenDestinationRunning() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("one"), id: "one", in: box.aDir)
        box.startClaude(box.b)

        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)

        #expect(plan.skippedBecauseRunning)
    }

    @Test func runningSourceDoesNotBlock() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("one"), id: "one", in: box.aDir)
        box.startClaude(box.a)
        let backup = try box.backupSession()

        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        let written = try applySessionSync(plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running).written

        #expect(plan.skippedBecauseRunning == false)
        #expect(written == 1)
    }

    @Test func failedProcessListingBlocksTheDestination() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("one"), id: "one", in: box.aDir)
        let failing = RunningCopies(lister: BrokenLister())
        let backup = try box.backupSession()

        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: failing)
        let written = try applySessionSync(plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: failing).written

        #expect(plan.skippedBecauseRunning)
        #expect(written == 0)
        #expect(try box.fileNames(in: box.bDir).isEmpty)
    }

    @Test func applyRechecksRunningState() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("add"), id: "add", in: box.aDir)
        try write(record("ref", cli: "cli-new", activity: 9_000), id: "ref", in: box.aDir)
        let refTarget = try write(record("ref", cli: "cli-old", activity: 1_000), id: "ref", in: box.bDir)
        let refBefore = try Data(contentsOf: refTarget)
        let backup = try box.backupSession()

        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        #expect(plan.skippedBecauseRunning == false)
        #expect(plan.adds.count == 1)
        #expect(plan.refreshes.count == 1)

        box.startClaude(box.b)
        let written = try applySessionSync(plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running).written

        #expect(written == 0)
        #expect(try box.fileNames(in: box.bDir) == ["local_ref.json"])
        #expect(try Data(contentsOf: refTarget) == refBefore)
        try backup.finish()
        let manifest = try loadManifest(backup)
        #expect(manifest.added.isEmpty)
        #expect(manifest.refreshed.isEmpty)
    }

    @Test func applyWritesNothingWhenPlanWasSkipped() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("one"), id: "one", in: box.aDir)
        box.startClaude(box.b)
        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        box.lister.set(["1 /usr/sbin/cfprefsd"])
        let backup = try box.backupSession()

        let written = try applySessionSync(plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running).written

        #expect(plan.skippedBecauseRunning)
        #expect(written == 0)
        #expect(try box.fileNames(in: box.bDir).isEmpty)
    }

    @Test func bothDirectionsIndependent() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("fromA"), id: "fromA", in: box.aDir)
        try write(record("fromB"), id: "fromB", in: box.bDir)
        let backup = try box.backupSession()

        let aToB = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        let first = try applySessionSync(aToB, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running).written
        let bToA = planSessionSync(from: box.b, to: box.a, ctx: allExist, running: box.running)
        let second = try applySessionSync(bToA, from: box.b, to: box.a, ctx: allExist, backup: backup, running: box.running).written

        #expect(names(aToB.adds) == ["local_fromA.json"])
        #expect(names(bToA.adds) == ["local_fromB.json"])
        #expect(first == 1)
        #expect(second == 1)
        #expect(try box.fileNames(in: box.aDir) == ["local_fromA.json", "local_fromB.json"])
        #expect(try box.fileNames(in: box.bDir) == ["local_fromA.json", "local_fromB.json"])

        // A second round in both directions has nothing left to do.
        for (from, to) in [(box.a, box.b), (box.b, box.a)] {
            let again = planSessionSync(from: from, to: to, ctx: allExist, running: box.running)
            #expect(again.adds.isEmpty)
            #expect(again.refreshes.isEmpty)
            #expect(try applySessionSync(again, from: from, to: to, ctx: allExist, backup: backup, running: box.running).written == 0)
        }
    }

    @Test func applyThrowsWhenDestinationNotSignedIn() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("one"), id: "one", in: box.aDir)
        let empty = AccountCopy(
            id: "c", label: "C", badge: "C", isDefault: false,
            dataDir: box.root.appendingPathComponent("C").path
        )
        let plan = planSessionSync(from: box.a, to: empty, ctx: allExist, running: box.running)
        let backup = try box.backupSession()

        #expect(plan.destinationDir == nil)
        #expect(throws: SessionSyncError.notSignedIn("C")) {
            try applySessionSync(plan, from: box.a, to: empty, ctx: allExist, backup: backup, running: box.running)
        }
    }

    @Test func applyThrowsWhenPlannedFolderNoLongerExists() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("one"), id: "one", in: box.aDir)
        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        try FileManager.default.removeItem(at: box.bDir)
        let backup = try box.backupSession()

        #expect(throws: SessionSyncError.notSignedIn("B")) {
            try applySessionSync(plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running)
        }
    }

    @Test func planIsEmptyWhenEitherCopyIsNotSignedIn() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("one"), id: "one", in: box.aDir)
        let empty = AccountCopy(
            id: "c", label: "C", badge: "C", isDefault: false,
            dataDir: box.root.appendingPathComponent("C").path
        )

        let toEmpty = planSessionSync(from: box.a, to: empty, ctx: allExist, running: box.running)
        let fromEmpty = planSessionSync(from: empty, to: box.a, ctx: allExist, running: box.running)

        #expect(toEmpty.adds.isEmpty && toEmpty.refreshes.isEmpty)
        #expect(fromEmpty.adds.isEmpty && fromEmpty.refreshes.isEmpty)
    }

    @Test func applyWritesIntoThePlannedFolderEvenIfAnotherBecomesNewest() throws {
        let box = try Box()
        defer { box.cleanup() }
        let bData = URL(fileURLWithPath: box.b.dataDir, isDirectory: true)
        let otherOrg = bData.appendingPathComponent("claude-code-sessions/acc/org2", isDirectory: true)
        try FileManager.default.createDirectory(at: otherOrg, withIntermediateDirectories: true)
        let inPlanned = try write(record("x"), id: "x", in: box.bDir)
        let inOther = try write(record("y"), id: "y", in: otherOrg)
        func touch(_ url: URL, _ seconds: TimeInterval) throws {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: seconds)], ofItemAtPath: url.path
            )
        }
        try touch(inPlanned, 9_000)
        try touch(inOther, 1_000)
        try write(record("one"), id: "one", in: box.aDir)

        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        #expect(plan.destinationDir?.path == box.bDir.path)

        try touch(inOther, 20_000)
        #expect(resolveSessionsDir(for: box.b)?.path == otherOrg.path)
        let backup = try box.backupSession()
        let result = try applySessionSync(
            plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running
        )

        #expect(result.written == 1)
        #expect(FileManager.default.fileExists(atPath: box.bDir.appendingPathComponent("local_one.json").path))
        #expect(!FileManager.default.fileExists(atPath: otherOrg.appendingPathComponent("local_one.json").path))
    }

    @Test func applyDoesNotRefreshDestinationAlreadyRefreshedMeanwhile() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("one", cli: "cli-new", activity: 9_000), id: "one", in: box.aDir)
        let destination = try write(record("one", cli: "cli-old", activity: 1_000), id: "one", in: box.bDir)
        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        #expect(plan.refreshes.count == 1)
        // Meanwhile the destination moved on to a newer, different conversation.
        try write(record("one", cli: "cli-other", activity: 12_000), id: "one", in: box.bDir)
        let before = try Data(contentsOf: destination)
        let backup = try box.backupSession()

        let result = try applySessionSync(
            plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running
        )

        #expect(result.written == 0)
        #expect(result.failed == 0)
        #expect(try Data(contentsOf: destination) == before)
    }

    @Test func sourceVanishingMidApplyIsCountedAndRunContinues() throws {
        let box = try Box()
        defer { box.cleanup() }
        for id in ["a", "b", "c"] { try write(record(id), id: id, in: box.aDir) }
        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        #expect(plan.adds.count == 3)
        try FileManager.default.removeItem(at: box.aDir.appendingPathComponent("local_b.json"))
        let backup = try box.backupSession()

        let result = try applySessionSync(
            plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running
        )

        #expect(result.written == 2)
        #expect(result.failed == 1)
        #expect(result.errors.count == 1)
        #expect(result.errors[0].contains("local_b.json"))
        #expect(try box.fileNames(in: box.bDir) == ["local_a.json", "local_c.json"])
    }

    @Test func manifestListsEarlierWritesAfterAFailure() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("a"), id: "a", in: box.aDir)
        try write(record("b"), id: "b", in: box.aDir)
        try write(record("r", cli: "cli-new", activity: 9_000), id: "r", in: box.aDir)
        let refreshed = try write(record("r", cli: "cli-old", activity: 1_000), id: "r", in: box.bDir)
        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        #expect(plan.adds.count == 2)
        #expect(plan.refreshes.count == 1)
        // The second add fails; the first add and the refresh must still be listed on disk.
        try FileManager.default.removeItem(at: box.aDir.appendingPathComponent("local_b.json"))
        let backup = try box.backupSession()

        let result = try applySessionSync(
            plan, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running
        )

        // The caller never calls finish(): the manifest on disk is already complete.
        let manifest = try loadManifest(backup)
        #expect(result.failed == 1)
        #expect(manifest.added == [box.bDir.appendingPathComponent("local_a.json").path])
        #expect(manifest.refreshed.map(\.path) == [refreshed.path])
        let original = try readDict(URL(fileURLWithPath: manifest.refreshed[0].backup))
        #expect(original["cliSessionId"] as? String == "cli-old")
    }

    @Test func symlinkedSourceRecordIsSkipped() throws {
        let box = try Box()
        defer { box.cleanup() }
        let real = box.root.appendingPathComponent("real.json")
        try Data(JSONSerialization.data(withJSONObject: record("one"))).write(to: real)
        let link = box.aDir.appendingPathComponent("local_one.json")
        try write(record("one"), id: "one", in: box.aDir)
        try write(record("two"), id: "two", in: box.aDir)
        let planned = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        #expect(planned.adds.count == 2)
        // After planning, one source record is swapped for a symlink.
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let backup = try box.backupSession()

        let result = try applySessionSync(
            planned, from: box.a, to: box.b, ctx: allExist, backup: backup, running: box.running
        )

        #expect(result.written == 1)
        #expect(result.failed == 0)
        #expect(result.skipped.count == 1)
        #expect(try box.fileNames(in: box.bDir) == ["local_two.json"])
        // A planner run now leaves the symlink out as well.
        let again = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        #expect(again.adds.isEmpty)
    }

    @Test func missingTranscriptAtApplySkipsRecord() throws {
        let box = try Box()
        defer { box.cleanup() }
        try write(record("add"), id: "add", in: box.aDir)
        try write(record("ref", cli: "cli-new", activity: 9_000), id: "ref", in: box.aDir)
        let refTarget = try write(record("ref", cli: "cli-old", activity: 1_000), id: "ref", in: box.bDir)
        let before = try Data(contentsOf: refTarget)
        let plan = planSessionSync(from: box.a, to: box.b, ctx: allExist, running: box.running)
        #expect(plan.adds.count == 1)
        #expect(plan.refreshes.count == 1)
        let noTranscripts = EligibilityContext(transcriptExists: { _ in false }, dirExists: { _ in true })
        let backup = try box.backupSession()

        let result = try applySessionSync(
            plan, from: box.a, to: box.b, ctx: noTranscripts, backup: backup, running: box.running
        )

        #expect(result.written == 0)
        #expect(result.failed == 0)
        #expect(result.skipped.count == 2)
        #expect(try box.fileNames(in: box.bDir) == ["local_ref.json"])
        #expect(try Data(contentsOf: refTarget) == before)
    }

    @Test func usesExplicitSessionsDir() throws {
        let box = try Box()
        defer { box.cleanup() }
        let custom = box.root.appendingPathComponent("custom-sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
        try write(record("one"), id: "one", in: box.aDir)
        var target = box.b
        target.sessionsDir = custom.path
        let backup = try box.backupSession()

        let plan = planSessionSync(from: box.a, to: target, ctx: allExist, running: box.running)
        let written = try applySessionSync(plan, from: box.a, to: target, ctx: allExist, backup: backup, running: box.running).written

        #expect(written == 1)
        #expect(try box.fileNames(in: custom) == ["local_one.json"])
        #expect(try box.fileNames(in: box.bDir).isEmpty)
    }
}

private struct BrokenLister: ProcessLister {
    struct Failure: Error {}
    func lines() throws -> [String] { throw Failure() }
}

private func loadManifest(_ backup: BackupSession) throws -> BackupManifest {
    let data = try Data(contentsOf: backup.directory.appendingPathComponent("manifest.json"))
    return try JSONDecoder().decode(BackupManifest.self, from: data)
}
