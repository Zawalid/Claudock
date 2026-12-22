import Foundation
import Testing
@testable import ClaudeAccountsCore

private struct StubLister: ProcessLister {
    var output: [String]
    func lines() throws -> [String] { output }
}

private struct BrokenLister: ProcessLister {
    struct Failure: Error {}
    func lines() throws -> [String] { throw Failure() }
}

private let mainBinary = "/Applications/Claude.app/Contents/MacOS/Claude"

/// A temp sandbox holding a backups root, a fake data dir, and a fake trash folder.
private struct Sandbox {
    let base: URL
    var backups: URL { base.appendingPathComponent("backups", isDirectory: true) }
    var data: URL { base.appendingPathComponent("Claude-Second", isDirectory: true) }
    var other: URL { base.appendingPathComponent("elsewhere", isDirectory: true) }
    var trash: URL { base.appendingPathComponent("trash", isDirectory: true) }

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("backups-tests-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        for dir in [backups, data, other, trash] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: base)
    }

    var copy: AccountCopy {
        AccountCopy(id: "second", label: "Second", badge: "S", isDefault: false, dataDir: data.path)
    }

    /// Moves the item into the fake trash folder, recording what it was asked to remove.
    func remover(log: RemoveLog? = nil) -> (URL) throws -> Void {
        let trash = self.trash
        return { url in
            log?.urls.append(url)
            try FileManager.default.moveItem(
                at: url,
                to: trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            )
        }
    }

    func write(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func read(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }
}

private final class RemoveLog: @unchecked Sendable {
    var urls: [URL] = []
}

private func idle() -> RunningCopies {
    RunningCopies(lister: StubLister(output: ["1 /usr/sbin/cfprefsd"]))
}

private func runningLine(dataDir: String) -> String {
    "4242 \(mainBinary) --user-data-dir=\(dataDir)"
}

@Suite struct BackupsTests {
    private let legacyManifest = """
    {
      "stamp": "20261211-184827",
      "added": [
        "/Users/test/Library/Application Support/Claude-Second/claude-code-sessions/a/b/local_1.json"
      ],
      "refreshed": [
        {
          "path": "/Users/test/Library/Application Support/Claude-Second/claude-code-sessions/a/b/local_2.json",
          "backup": "/Users/test/ClaudeAccounts/backups/20261211-184827/files/local_2.json"
        }
      ]
    }
    """

    @Test func manifestMatchesLegacyShape() throws {
        // Decodes a manifest laid out as the old Python tool wrote it.
        let decoded = try JSONDecoder().decode(BackupManifest.self, from: Data(legacyManifest.utf8))
        #expect(decoded.stamp == "20261211-184827")
        #expect(decoded.added.count == 1)
        #expect(decoded.refreshed.count == 1)
        #expect(decoded.refreshed[0].path.hasSuffix("local_2.json"))
        #expect(decoded.refreshed[0].backup.hasSuffix("files/local_2.json"))

        // A manifest written by a session has exactly the same keys.
        let box = try Sandbox()
        defer { box.cleanUp() }
        let file = box.data.appendingPathComponent("session.json")
        try box.write("old", to: file)
        let session = try BackupSession(root: box.backups, label: nil)
        session.recordAdded(box.data.appendingPathComponent("new.json"))
        try session.backupAndRecordRefresh(file)
        try session.finish()

        let manifestURL = box.backups.appendingPathComponent(session.stamp).appendingPathComponent("manifest.json")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL))
        let top = try #require(object as? [String: Any])
        #expect(Set(top.keys) == ["stamp", "added", "refreshed"])
        #expect(top["stamp"] as? String == session.stamp)
        #expect(top["added"] as? [String] == [box.data.appendingPathComponent("new.json").path])
        let refreshed = try #require(top["refreshed"] as? [[String: String]])
        #expect(refreshed.count == 1)
        #expect(Set(refreshed[0].keys) == ["path", "backup"])
        #expect(refreshed[0]["path"] == file.path)
        // The backup holds the content from before the change and lives under files/.
        let backupPath = try #require(refreshed[0]["backup"])
        #expect(backupPath.hasPrefix(box.backups.appendingPathComponent(session.stamp).appendingPathComponent("files").path))
        #expect(try box.read(URL(fileURLWithPath: backupPath)) == "old")
    }

    @Test func stampHasLabelSuffix() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let labelled = try BackupSession(root: box.backups, label: "macapps")
        #expect(labelled.stamp.range(of: #"^\d{8}-\d{6}-macapps$"#, options: .regularExpression) != nil)

        let plain = try BackupSession(root: box.backups, label: nil)
        #expect(plain.stamp.range(of: #"^\d{8}-\d{6}(-\d+)?$"#, options: .regularExpression) != nil)

        let empty = try BackupSession(root: box.backups, label: "")
        #expect(empty.stamp.range(of: #"^\d{8}-\d{6}(-\d+)?$"#, options: .regularExpression) != nil)

        // The stamp uses local time.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let fixed = try BackupSession(root: box.backups, label: nil, now: date)
        #expect(fixed.stamp == formatter.string(from: date))
    }

    @Test func stampIsUniqueWithinTheSameSecond() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try BackupSession(root: box.backups, label: "x", now: date)
        let second = try BackupSession(root: box.backups, label: "x", now: date)
        let third = try BackupSession(root: box.backups, label: "x", now: date)
        #expect(Set([first.stamp, second.stamp, third.stamp]).count == 3)
        for session in [first, second, third] {
            var isDir: ObjCBool = false
            let files = box.backups.appendingPathComponent(session.stamp).appendingPathComponent("files")
            #expect(FileManager.default.fileExists(atPath: files.path, isDirectory: &isDir) && isDir.boolValue)
        }
    }

    @Test func labelIsSanitizedForTheFilesystem() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let session = try BackupSession(root: box.backups, label: "a/b ../c")
        #expect(!session.stamp.contains("/"))
        #expect(!session.stamp.contains(".."))
        #expect(!session.stamp.contains(" "))
    }

    @Test func sameBasenameGetsUniqueBackupNames() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let one = box.data.appendingPathComponent("one", isDirectory: true)
        let two = box.other.appendingPathComponent("two", isDirectory: true)
        try FileManager.default.createDirectory(at: one, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: two, withIntermediateDirectories: true)
        let a = one.appendingPathComponent("local.json")
        let b = two.appendingPathComponent("local.json")
        try box.write("A", to: a)
        try box.write("B", to: b)

        let session = try BackupSession(root: box.backups, label: nil)
        try session.backupAndRecordRefresh(a)
        try session.backupAndRecordRefresh(b)
        try session.finish()

        let manifest = try readManifest(box, stamp: session.stamp)
        #expect(manifest.refreshed.count == 2)
        #expect(Set(manifest.refreshed.map(\.backup)).count == 2)
        let contents = try manifest.refreshed.map { try box.read(URL(fileURLWithPath: $0.backup)) }
        #expect(contents == ["A", "B"])
    }

    @Test func refreshingTheSamePathTwiceKeepsTheOriginalBackup() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let file = box.data.appendingPathComponent("local.json")
        try box.write("original", to: file)
        let session = try BackupSession(root: box.backups, label: nil)
        try session.backupAndRecordRefresh(file)
        try box.write("changed", to: file)
        try session.backupAndRecordRefresh(file)
        try session.finish()

        let manifest = try readManifest(box, stamp: session.stamp)
        #expect(manifest.refreshed.count == 1)
        #expect(try box.read(URL(fileURLWithPath: manifest.refreshed[0].backup)) == "original")
    }

    @Test func backupOfMissingFileThrows() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let session = try BackupSession(root: box.backups, label: nil)
        #expect(throws: BackupError.self) {
            try session.backupAndRecordRefresh(box.data.appendingPathComponent("nope.json"))
        }
    }

    @Test func emptySessionStillWritesAnEmptyManifest() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let session = try BackupSession(root: box.backups, label: nil)
        try session.finish()
        let manifest = try readManifest(box, stamp: session.stamp)
        #expect(manifest == BackupManifest(stamp: session.stamp, added: [], refreshed: []))
    }

    @Test func undoRemovesAddedFiles() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let kept = box.data.appendingPathComponent("kept.json")
        let added = box.data.appendingPathComponent("added.json")
        let gone = box.data.appendingPathComponent("already-gone.json")
        try box.write("kept", to: kept)
        try box.write("added", to: added)

        let session = try BackupSession(root: box.backups, label: nil)
        session.recordAdded(added)
        session.recordAdded(gone)
        try session.finish()

        let log = RemoveLog()
        let report = try undo(
            stamp: session.stamp, root: box.backups, running: idle(), copies: [box.copy],
            remover: box.remover(log: log)
        )
        #expect(report.removed == 1)
        #expect(report.skipped == 1)
        #expect(report.restored == 0)
        #expect(report.failed == 0)
        #expect(report.notes.count == 1)
        #expect(log.urls.map(\.path) == [added.path])
        #expect(!FileManager.default.fileExists(atPath: added.path))
        #expect(FileManager.default.fileExists(atPath: kept.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.trash.path).count == 1)
    }

    @Test func undoRestoresRefreshedFile() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let file = box.data.appendingPathComponent("local.json")
        try box.write("before", to: file)

        let session = try BackupSession(root: box.backups, label: "macapps")
        try session.backupAndRecordRefresh(file)
        try box.write("after", to: file)
        try session.finish()

        let report = try undo(
            stamp: session.stamp, root: box.backups, running: idle(), copies: [box.copy],
            remover: box.remover()
        )
        #expect(report.restored == 1)
        #expect(report.removed == 0)
        #expect(report.skipped == 0)
        #expect(try box.read(file) == "before")
        // The backup itself stays in place so the undo can be repeated.
        let manifest = try readManifest(box, stamp: session.stamp)
        #expect(FileManager.default.fileExists(atPath: manifest.refreshed[0].backup))
    }

    @Test func undoTwiceIsRefusedAndLeavesCurrentContent() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let file = box.data.appendingPathComponent("local.json")
        try box.write("before", to: file)
        let session = try BackupSession(root: box.backups, label: nil)
        try session.backupAndRecordRefresh(file)
        try box.write("after", to: file)
        try session.finish()
        #expect(isUndone(stamp: session.stamp, root: box.backups) == false)

        _ = try undo(stamp: session.stamp, root: box.backups, running: idle(), copies: [box.copy], remover: box.remover())
        #expect(isUndone(stamp: session.stamp, root: box.backups))
        #expect(FileManager.default.fileExists(atPath: box.backups.appendingPathComponent("\(session.stamp)/\(undoneMarkerName)").path))

        // Claude writes again; a second undo must not overwrite it with the old backup.
        try box.write("written later", to: file)
        #expect(throws: BackupError.alreadyUndone(stamp: session.stamp)) {
            try undo(stamp: session.stamp, root: box.backups, running: idle(), copies: [box.copy], remover: box.remover())
        }
        #expect(try box.read(file) == "written later")
    }

    @Test func undoWithAFailureIsNotMarkedUndone() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let added = box.data.appendingPathComponent("added.json")
        try box.write("new", to: added)
        let session = try BackupSession(root: box.backups, label: nil)
        session.recordAdded(added)
        try session.finish()
        struct Refuse: Error {}

        let report = try undo(stamp: session.stamp, root: box.backups, running: idle(), copies: [box.copy], remover: { _ in throw Refuse() })

        #expect(report.failed == 1)
        #expect(isUndone(stamp: session.stamp, root: box.backups) == false)
    }

    @Test func undoRestoresARefreshedFileThatWasDeleted() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let file = box.data.appendingPathComponent("sub/local.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try box.write("before", to: file)
        let session = try BackupSession(root: box.backups, label: nil)
        try session.backupAndRecordRefresh(file)
        try session.finish()
        try FileManager.default.removeItem(at: file)

        let report = try undo(
            stamp: session.stamp, root: box.backups, running: idle(), copies: [box.copy],
            remover: box.remover()
        )
        #expect(report.restored == 1)
        #expect(try box.read(file) == "before")
    }

    @Test func undoRefusedWhileCopyRunning() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let added = box.data.appendingPathComponent("added.json")
        let refreshed = box.data.appendingPathComponent("refreshed.json")
        try box.write("added", to: added)
        try box.write("before", to: refreshed)

        let session = try BackupSession(root: box.backups, label: nil)
        session.recordAdded(added)
        try session.backupAndRecordRefresh(refreshed)
        try box.write("after", to: refreshed)
        try session.finish()

        let running = RunningCopies(lister: StubLister(output: [runningLine(dataDir: box.data.path)]))
        let log = RemoveLog()
        #expect(throws: BackupError.self) {
            try undo(
                stamp: session.stamp, root: box.backups, running: running, copies: [box.copy],
                remover: box.remover(log: log)
            )
        }
        // Nothing was touched.
        #expect(log.urls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: added.path))
        #expect(try box.read(refreshed) == "after")
    }

    @Test func undoRefusedWhenProcessListingFails() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let added = box.data.appendingPathComponent("added.json")
        try box.write("added", to: added)
        let session = try BackupSession(root: box.backups, label: nil)
        session.recordAdded(added)
        try session.finish()

        let log = RemoveLog()
        #expect(throws: BackupError.self) {
            try undo(
                stamp: session.stamp, root: box.backups,
                running: RunningCopies(lister: BrokenLister()), copies: [box.copy],
                remover: box.remover(log: log)
            )
        }
        #expect(log.urls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: added.path))
    }

    @Test func undoIgnoresRunningCopyWhoseDataDirIsNotTouched() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let added = box.other.appendingPathComponent("added.json")
        try box.write("added", to: added)
        let session = try BackupSession(root: box.backups, label: nil)
        session.recordAdded(added)
        try session.finish()

        let running = RunningCopies(lister: StubLister(output: [runningLine(dataDir: box.data.path)]))
        let report = try undo(
            stamp: session.stamp, root: box.backups, running: running, copies: [box.copy],
            remover: box.remover()
        )
        #expect(report.removed == 1)
    }

    @Test func undoChecksEveryAffectedCopyBeforeTouchingAnything() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        // The first path is safe to undo, the second lies in a running copy; neither may change.
        let safe = box.other.appendingPathComponent("safe.json")
        let busy = box.data.appendingPathComponent("busy.json")
        try box.write("safe", to: safe)
        try box.write("busy", to: busy)
        let session = try BackupSession(root: box.backups, label: nil)
        session.recordAdded(safe)
        session.recordAdded(busy)
        try session.finish()

        let otherCopy = AccountCopy(id: "o", label: "O", badge: "O", isDefault: false, dataDir: box.other.path)
        let running = RunningCopies(lister: StubLister(output: [runningLine(dataDir: box.data.path)]))
        let log = RemoveLog()
        #expect(throws: BackupError.self) {
            try undo(
                stamp: session.stamp, root: box.backups, running: running, copies: [otherCopy, box.copy],
                remover: box.remover(log: log)
            )
        }
        #expect(log.urls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: safe.path))
        #expect(FileManager.default.fileExists(atPath: busy.path))
    }

    @Test func undoThrowsWhenManifestIsMissing() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        #expect(throws: BackupError.self) {
            try undo(stamp: "20261211-000000", root: box.backups, running: idle(), copies: [box.copy], remover: box.remover())
        }
        // A stamp folder without a manifest (a session that crashed) is also an error.
        try FileManager.default.createDirectory(
            at: box.backups.appendingPathComponent("20261211-000001"), withIntermediateDirectories: true
        )
        #expect(throws: BackupError.self) {
            try undo(stamp: "20261211-000001", root: box.backups, running: idle(), copies: [box.copy], remover: box.remover())
        }
    }

    @Test func undoThrowsWhenManifestIsUnreadable() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let dir = box.backups.appendingPathComponent("20261211-000002", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try box.write("{not json", to: dir.appendingPathComponent("manifest.json"))
        #expect(throws: BackupError.self) {
            try undo(stamp: "20261211-000002", root: box.backups, running: idle(), copies: [box.copy], remover: box.remover())
        }
    }

    @Test func undoRejectsStampsThatEscapeTheRoot() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        for bad in ["../x", "a/b", "", ".."] {
            #expect(throws: BackupError.self) {
                try undo(stamp: bad, root: box.backups, running: idle(), copies: [box.copy], remover: box.remover())
            }
        }
    }

    @Test func undoWithMissingBackupFileThrowsBeforeChangingAnything() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let added = box.other.appendingPathComponent("added.json")
        let file = box.other.appendingPathComponent("local.json")
        try box.write("added", to: added)
        try box.write("before", to: file)
        let session = try BackupSession(root: box.backups, label: nil)
        session.recordAdded(added)
        try session.backupAndRecordRefresh(file)
        try session.finish()
        let manifest = try readManifest(box, stamp: session.stamp)
        try FileManager.default.removeItem(atPath: manifest.refreshed[0].backup)

        let log = RemoveLog()
        #expect(throws: BackupError.self) {
            try undo(
                stamp: session.stamp, root: box.backups, running: idle(), copies: [box.copy],
                remover: box.remover(log: log)
            )
        }
        #expect(log.urls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: added.path))
    }

    /// Writes a hand-made manifest into `<backups>/<stamp>/`, as an old or hostile manifest would be.
    private func plantManifest(_ box: Sandbox, stamp: String, added: [String], refreshed: [(String, String)]) throws {
        let dir = box.backups.appendingPathComponent(stamp, isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("files", isDirectory: true), withIntermediateDirectories: true
        )
        let manifest = BackupManifest(
            stamp: stamp, added: added,
            refreshed: refreshed.map { BackupManifest.Refreshed(path: $0.0, backup: $0.1) }
        )
        try JSONEncoder().encode(manifest).write(to: dir.appendingPathComponent("manifest.json"))
    }

    /// An added file that must survive every refused undo, plus a log proving the remover never ran.
    private func assertRefused(
        _ box: Sandbox, stamp: String, running: RunningCopies? = nil, copies: [AccountCopy]? = nil,
        untouched: [URL], sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let log = RemoveLog()
        #expect(throws: BackupError.self, sourceLocation: sourceLocation) {
            try undo(
                stamp: stamp, root: box.backups, running: running ?? idle(), copies: copies ?? [box.copy],
                remover: box.remover(log: log)
            )
        }
        #expect(log.urls.isEmpty, sourceLocation: sourceLocation)
        for url in untouched {
            #expect(FileManager.default.fileExists(atPath: url.path), sourceLocation: sourceLocation)
        }
    }

    @Test func undoRejectsRelativeManifestPaths() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let safe = box.other.appendingPathComponent("safe.json")
        try box.write("safe", to: safe)
        try plantManifest(box, stamp: "s1", added: [safe.path, "relative/added.json"], refreshed: [])
        assertRefused(box, stamp: "s1", untouched: [safe])

        let file = box.other.appendingPathComponent("f.json")
        try box.write("f", to: file)
        let backup = box.backups.appendingPathComponent("s2/files/f.json")
        try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        try box.write("b", to: backup)
        try plantManifest(box, stamp: "s2", added: [safe.path], refreshed: [("f.json", backup.path)])
        assertRefused(box, stamp: "s2", untouched: [safe, file])

        try plantManifest(box, stamp: "s3", added: [safe.path], refreshed: [(file.path, "files/f.json")])
        assertRefused(box, stamp: "s3", untouched: [safe, file])
    }

    @Test func undoRejectsPathsWithDotDot() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let safe = box.other.appendingPathComponent("safe.json")
        try box.write("safe", to: safe)
        // Looks like it is outside the data dir textually, but resolves into it.
        let sneaky = box.other.path + "/../Claude-Second/added.json"
        let inData = box.data.appendingPathComponent("added.json")
        try box.write("x", to: inData)
        try plantManifest(box, stamp: "d1", added: [safe.path, sneaky], refreshed: [])
        assertRefused(box, stamp: "d1", untouched: [safe, inData])

        let file = box.other.appendingPathComponent("f.json")
        try box.write("f", to: file)
        let backup = box.backups.appendingPathComponent("d2/files/f.json")
        try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        try box.write("b", to: backup)
        try plantManifest(
            box, stamp: "d2", added: [safe.path],
            refreshed: [(file.path, box.backups.path + "/d2/files/../../d1/manifest.json")]
        )
        assertRefused(box, stamp: "d2", untouched: [safe, file])
    }

    @Test func undoRejectsBackupOutsideManifestFolder() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let safe = box.other.appendingPathComponent("safe.json")
        let target = box.other.appendingPathComponent("target.json")
        let stray = box.other.appendingPathComponent("stray-backup.json")
        try box.write("safe", to: safe)
        try box.write("current", to: target)
        try box.write("planted", to: stray)
        // Backup outside the folder, and backup in a sibling stamp folder.
        try plantManifest(box, stamp: "o1", added: [safe.path], refreshed: [(target.path, stray.path)])
        assertRefused(box, stamp: "o1", untouched: [safe, target])
        let sibling = box.backups.appendingPathComponent("o3/files/x.json")
        try plantManifest(box, stamp: "o3", added: [], refreshed: [])
        try box.write("sib", to: sibling)
        try plantManifest(box, stamp: "o2", added: [safe.path], refreshed: [(target.path, sibling.path)])
        assertRefused(box, stamp: "o2", untouched: [safe, target])
        #expect(try box.read(target) == "current")
    }

    @Test func undoAcceptsLegacyManifestUnderLegacyRoot() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let legacyRoot = box.base.appendingPathComponent("legacy-backups", isDirectory: true)
        let file = box.other.appendingPathComponent("f.json")
        try box.write("current", to: file)
        let backup = legacyRoot.appendingPathComponent("20261211-184827/files/f.json")
        try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        try box.write("original", to: backup)
        let manifest = BackupManifest(
            stamp: "20261211-184827", added: [],
            refreshed: [.init(path: file.path, backup: backup.path)]
        )
        try JSONEncoder().encode(manifest)
            .write(to: legacyRoot.appendingPathComponent("20261211-184827/manifest.json"))
        let report = try undo(
            stamp: "20261211-184827", root: legacyRoot, running: idle(), copies: [box.copy],
            remover: box.remover()
        )
        #expect(report.restored == 1)
        #expect(try box.read(file) == "original")
    }

    @Test func undoRefusedWhenPathIsAncestorOfRunningCopyDataDir() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let inData = box.data.appendingPathComponent("keep.json")
        try box.write("keep", to: inData)
        // The added path is the folder that contains the running copy's data dir.
        try plantManifest(box, stamp: "a1", added: [box.base.path], refreshed: [])
        let running = RunningCopies(lister: StubLister(output: [runningLine(dataDir: box.data.path)]))
        assertRefused(box, stamp: "a1", running: running, untouched: [inData, box.data])
        // Same for a refreshed path that is an ancestor.
        let backup = box.backups.appendingPathComponent("a2/files/base")
        try plantManifest(box, stamp: "a2", added: [], refreshed: [(box.base.path, backup.path)])
        try box.write("b", to: backup)
        assertRefused(box, stamp: "a2", running: running, untouched: [inData, box.data])
    }

    @Test func undoRefusedWhenSymlinkPointsIntoRunningCopy() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let inData = box.data.appendingPathComponent("added.json")
        try box.write("added", to: inData)
        let link = box.other.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: box.data)
        // Textually under `elsewhere`, really inside the running copy.
        let viaLink = link.appendingPathComponent("added.json")
        try plantManifest(box, stamp: "l1", added: [viaLink.path], refreshed: [])
        let running = RunningCopies(lister: StubLister(output: [runningLine(dataDir: box.data.path)]))
        assertRefused(box, stamp: "l1", running: running, untouched: [inData])

        // A copy whose dataDir is itself a symlink to where the run wrote.
        let linkedCopy = AccountCopy(
            id: "linked", label: "Linked", badge: "L", isDefault: false, dataDir: link.path
        )
        try plantManifest(box, stamp: "l2", added: [inData.path], refreshed: [])
        let runningLinked = RunningCopies(lister: StubLister(output: [runningLine(dataDir: link.path)]))
        assertRefused(box, stamp: "l2", running: runningLinked, copies: [linkedCopy], untouched: [inData])
    }

    @Test func restoreCleansUpTempOnFailure() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let target = box.other.appendingPathComponent("target.json")
        // Existing target and missing target: both fail on the copy, neither may leave a temp file.
        try box.write("current", to: target)
        #expect(throws: (any Error).self) {
            try restore(backup: box.backups.appendingPathComponent("missing.json"), over: target)
        }
        let fresh = box.other.appendingPathComponent("fresh.json")
        #expect(throws: (any Error).self) {
            try restore(backup: box.backups.appendingPathComponent("missing.json"), over: fresh)
        }
        #expect(!FileManager.default.fileExists(atPath: fresh.path))
        #expect(try box.read(target) == "current")
        let names = try FileManager.default.contentsOfDirectory(atPath: box.other.path)
        #expect(names.sorted() == ["target.json"])
    }

    @Test func restoreLeavesNoTempOnSuccess() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let backup = box.backups.appendingPathComponent("b.json")
        try box.write("original", to: backup)
        let fresh = box.other.appendingPathComponent("fresh.json")
        try restore(backup: backup, over: fresh)
        let existing = box.other.appendingPathComponent("existing.json")
        try box.write("changed", to: existing)
        try restore(backup: backup, over: existing)
        #expect(try box.read(fresh) == "original")
        #expect(try box.read(existing) == "original")
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.other.path).sorted()
            == ["existing.json", "fresh.json"])
    }

    private func readManifest(_ box: Sandbox, stamp: String) throws -> BackupManifest {
        let url = box.backups.appendingPathComponent(stamp).appendingPathComponent("manifest.json")
        return try JSONDecoder().decode(BackupManifest.self, from: Data(contentsOf: url))
    }
}

/// Final review I1: every undo first backs up the content it is about to overwrite, so the undo can be undone.
@Suite struct UndoSafetyBackupTests {
    private func manifest(_ box: Sandbox, stamp: String) throws -> BackupManifest {
        let url = box.backups.appendingPathComponent(stamp).appendingPathComponent("manifest.json")
        return try JSONDecoder().decode(BackupManifest.self, from: Data(contentsOf: url))
    }

    @Test func undoBacksUpTheCurrentContentFirstAndCanItselfBeUndone() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let file = box.data.appendingPathComponent("local.json")
        try box.write("before", to: file)
        let session = try BackupSession(root: box.backups, label: nil)
        try session.backupAndRecordRefresh(file)
        try box.write("after", to: file)
        try session.finish()
        // Claude updated the record after the sync; undo must not lose this.
        try box.write("updated by Claude", to: file)

        let report = try undo(stamp: session.stamp, root: box.backups, running: idle(), copies: [box.copy], remover: box.remover())
        #expect(try box.read(file) == "before")
        let safety = try #require(report.safetyStamp)
        #expect(isUndoSafetyStamp(safety))
        #expect(!isUndoSafetyStamp(session.stamp))
        let saved = try manifest(box, stamp: safety)
        #expect(saved.refreshed.map(\.path) == [file.path])
        #expect(try box.read(URL(fileURLWithPath: saved.refreshed[0].backup)) == "updated by Claude")

        // Undoing the undo puts the newer content back, once.
        let back = try undo(stamp: safety, root: box.backups, running: idle(), copies: [box.copy], remover: box.remover())
        #expect(back.failed == 0)
        #expect(try box.read(file) == "updated by Claude")
        #expect(throws: BackupError.alreadyUndone(stamp: safety)) {
            try undo(stamp: safety, root: box.backups, running: idle(), copies: [box.copy], remover: box.remover())
        }
    }

    @Test func aFileTheUndoRecreatesIsRecordedAsAddedInTheSafetyBackup() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let file = box.data.appendingPathComponent("local.json")
        try box.write("before", to: file)
        let session = try BackupSession(root: box.backups, label: nil)
        try session.backupAndRecordRefresh(file)
        try session.finish()
        try FileManager.default.removeItem(at: file)

        let report = try undo(stamp: session.stamp, root: box.backups, running: idle(), copies: [box.copy], remover: box.remover())
        let saved = try manifest(box, stamp: try #require(report.safetyStamp))
        #expect(saved.added == [file.path])
        #expect(saved.refreshed.isEmpty)
    }

    @Test func anUndoThatOnlyRemovesFilesNeedsNoSafetyBackup() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let added = box.data.appendingPathComponent("added.json")
        try box.write("added", to: added)
        let session = try BackupSession(root: box.backups, label: nil)
        session.recordAdded(added)
        try session.finish()
        let report = try undo(stamp: session.stamp, root: box.backups, running: idle(), copies: [box.copy], remover: box.remover())
        #expect(report.safetyStamp == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.backups.path) == [session.stamp])
    }

    @Test func aMarkerThatCannotBeWrittenIsReportedAsAFailure() throws {
        let box = try Sandbox()
        let added = box.data.appendingPathComponent("added.json")
        try box.write("added", to: added)
        let session = try BackupSession(root: box.backups, label: nil)
        session.recordAdded(added)
        try session.finish()
        let folder = box.backups.appendingPathComponent(session.stamp)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            box.cleanUp()
        }
        let report = try undo(stamp: session.stamp, root: box.backups, running: idle(), copies: [box.copy], remover: box.remover())
        #expect(report.removed == 1)
        #expect(report.failed == 1)
        #expect(report.notes.contains { $0.contains("could not mark") })
    }

    @Test func undoRemovesADanglingLinkItAdded() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let link = box.data.appendingPathComponent("skill")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: box.base.appendingPathComponent("gone").path)
        let session = try BackupSession(root: box.backups, label: nil)
        session.recordAdded(link)
        try session.finish()
        let report = try undo(stamp: session.stamp, root: box.backups, running: idle(), copies: [box.copy], remover: box.remover())
        #expect(report.removed == 1)
        #expect(pathItem(link) == .none)
    }
}
