import Foundation
import Testing
@testable import ClaudeAccountsCore

/// A temp world with two accounts that have session records, desktop configs and CLI folders, plus noise
/// (caches, transcripts, `.DS_Store`) that a snapshot must leave out. Beta's CLI folder links to Alpha's
/// `CLAUDE.md`, `agents` and one skill, like the share switches do. Every file is under 40 bytes so tests
/// can use a small size limit. Never touches the real machine.
private struct SnapBox {
    let root: URL
    let home: URL
    let support: URL
    let destination: URL
    let alphaData: URL
    let betaData: URL
    let alphaCLI: URL
    let betaCLI: URL
    let alphaSessions: URL
    let betaSessions: URL
    let alpha: AccountCopy
    let beta: AccountCopy

    var accounts: [AccountCopy] { [alpha, beta] }
    var backups: URL { root.appendingPathComponent("backups", isDirectory: true) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-tests-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        support = root.appendingPathComponent("support", isDirectory: true)
        destination = root.appendingPathComponent("backup-drive", isDirectory: true)
        alphaData = root.appendingPathComponent("Alpha", isDirectory: true)
        betaData = root.appendingPathComponent("Beta", isDirectory: true)
        alphaCLI = home.appendingPathComponent(".claude", isDirectory: true)
        betaCLI = home.appendingPathComponent(".claude-account2", isDirectory: true)
        alphaSessions = alphaData.appendingPathComponent("claude-code-sessions/accA/org", isDirectory: true)
        betaSessions = betaData.appendingPathComponent("claude-code-sessions/accB/org", isDirectory: true)
        alpha = AccountCopy(id: "alpha", label: "Alpha", badge: "A", isDefault: true, dataDir: alphaData.path, cliConfigDir: alphaCLI.path)
        beta = AccountCopy(id: "beta", label: "Beta", badge: "B", isDefault: false, dataDir: betaData.path, cliConfigDir: betaCLI.path)

        try fill(alphaSessions.appendingPathComponent("local_one.json"), "one")
        try fill(alphaSessions.appendingPathComponent("local_two.json"), "two")
        try fill(alphaSessions.appendingPathComponent("notes.txt"), "not a record")
        try fill(alphaSessions.appendingPathComponent(".DS_Store"), "junk")
        try fill(alphaData.appendingPathComponent("claude_desktop_config.json"), "alpha layout")
        try fill(alphaData.appendingPathComponent("Cache/blob.bin"), "cache")
        try fill(alphaData.appendingPathComponent("Cookies"), "cookies")
        try fill(betaSessions.appendingPathComponent("local_three.json"), "three")
        try fill(betaData.appendingPathComponent("claude_desktop_config.json"), "beta layout")

        try fill(alphaCLI.appendingPathComponent("CLAUDE.md"), "rules")
        try fill(alphaCLI.appendingPathComponent("settings.json"), "alpha settings")
        try fill(alphaCLI.appendingPathComponent("agents/reviewer.md"), "reviewer")
        try fill(alphaCLI.appendingPathComponent("agents/sub/x.md"), "x agent")
        try fill(alphaCLI.appendingPathComponent("agents/.DS_Store"), "junk")
        try fill(alphaCLI.appendingPathComponent("skills/foo/SKILL.md"), "foo skill")
        try fill(alphaCLI.appendingPathComponent("skills/foo/refs/a.md"), "ref a")
        try fill(alphaCLI.appendingPathComponent("skills/synced/s.md"), "synced")
        try fill(alphaCLI.appendingPathComponent("skills/.DS_Store"), "junk")
        try fill(alphaCLI.appendingPathComponent("projects/p/t.jsonl"), "transcript")
        try fill(alphaCLI.appendingPathComponent("history.jsonl"), "history")
        try fill(alphaCLI.appendingPathComponent("cache/c.bin"), "cache")

        try fill(betaCLI.appendingPathComponent("settings.json"), "beta settings")
        try fill(betaCLI.appendingPathComponent("skills/own/SKILL.md"), "own skill")
        let fm = FileManager.default
        try fm.createSymbolicLink(at: betaCLI.appendingPathComponent("CLAUDE.md"), withDestinationURL: alphaCLI.appendingPathComponent("CLAUDE.md"))
        try fm.createSymbolicLink(at: betaCLI.appendingPathComponent("agents"), withDestinationURL: alphaCLI.appendingPathComponent("agents"))
        try fm.createSymbolicLink(
            at: betaCLI.appendingPathComponent("skills/foo"), withDestinationURL: alphaCLI.appendingPathComponent("skills/foo")
        )

        try fill(support.appendingPathComponent("config.json"), "app config")
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
    }

    func fill(_ url: URL, _ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func names(in dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    func read(_ url: URL) -> String? {
        (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
    }

    func cleanup() {
        // Tests may have made the destination read-only.
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
        try? FileManager.default.removeItem(at: root)
    }

    func create(now: Date = Date(), maxFileBytes: Int64 = snapshotMaxFileBytes) throws -> SnapshotManifest {
        try createSnapshot(accounts: accounts, to: destination, supportDir: support, home: home, now: now, maxFileBytes: maxFileBytes)
    }

    func plan(_ manifest: SnapshotManifest, lister: ProcessLister = idleLister) -> RestorePlan {
        planRestore(manifest, accounts: accounts, running: RunningCopies(lister: lister), supportDir: support, home: home)
    }

    func session(_ label: String? = nil) throws -> BackupSession {
        try BackupSession(root: backups, label: label)
    }

    func runningLine(_ copy: AccountCopy) -> FixedLister {
        FixedLister(output: ["42 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=\(copy.dataDir)"])
    }

    func manifestFile(_ manifest: SnapshotManifest, _ name: String) throws -> URL {
        let folder = try #require(manifest.folder)
        return folder.appendingPathComponent("files/\(name)")
    }
}

private let expectedNames = [
    "accounts/alpha/cli/settings.json",
    "accounts/alpha/desktop-config/claude_desktop_config.json",
    "accounts/alpha/sessions/local_one.json",
    "accounts/alpha/sessions/local_two.json",
    "accounts/beta/cli/settings.json",
    "accounts/beta/cli/skills/own/SKILL.md",
    "accounts/beta/desktop-config/claude_desktop_config.json",
    "accounts/beta/sessions/local_three.json",
    "app/config.json",
    "shared/CLAUDE.md",
    "shared/agents/reviewer.md",
    "shared/agents/sub/x.md",
    "shared/skills/foo/SKILL.md",
    "shared/skills/foo/refs/a.md",
]

@Suite struct SnapshotCreationTests {
    @Test func snapshotContainsExpectedFiles() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        #expect(manifest.items.map(\.relativeName).sorted() == expectedNames)

        let folder = try #require(manifest.folder)
        #expect(folder.deletingLastPathComponent().path == box.destination.path)
        #expect(folder.lastPathComponent.range(of: #"^snapshot-\d{8}-\d{6}$"#, options: .regularExpression) != nil)
        #expect(manifest.stamp == folder.lastPathComponent)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path))
        for entry in manifest.items {
            let copy = folder.appendingPathComponent("files/\(entry.relativeName)")
            #expect(box.read(copy) == box.read(URL(fileURLWithPath: entry.originalPath)), "\(entry.relativeName)")
        }
        // The snapshot folder holds the finished snapshot only, no leftover temp folder.
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.destination.path) == [folder.lastPathComponent])
    }

    @Test func snapshotItemsMatchTheSnapshot() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let items = snapshotItems(for: box.accounts, supportDir: box.support, home: box.home)
        #expect(items.map(\.relativeName).sorted() == expectedNames)
        let sessions = try #require(items.first { $0.relativeName == "accounts/alpha/sessions/local_one.json" })
        #expect(sessions.source.path == box.alphaSessions.appendingPathComponent("local_one.json").path)
    }

    @Test func snapshotExcludesCachesAndTranscripts() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        let folder = try #require(manifest.folder)
        let files = try #require(FileManager.default.enumerator(atPath: folder.appendingPathComponent("files").path))
        let all = files.compactMap { $0 as? String }
        for banned in ["projects", "Cache", "Cookies", "history", "cache", "synced", ".DS_Store", "notes.txt"] {
            #expect(!all.contains { $0.contains(banned) }, "\(banned) must not be in the snapshot")
        }
        #expect(!manifest.items.contains { $0.originalPath.contains("/projects/") })
    }

    @Test func snapshotManifestListsSizes() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        #expect(manifest.version == 1)
        var total: Int64 = 0
        for entry in manifest.items {
            let source = try #require(try FileManager.default.attributesOfItem(atPath: entry.originalPath)[.size] as? NSNumber)
            #expect(entry.size == source.int64Value, "\(entry.relativeName)")
            let copy = try box.manifestFile(manifest, entry.relativeName)
            let copied = try #require(try FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? NSNumber)
            #expect(entry.size == copied.int64Value)
            total += entry.size
        }
        #expect(manifest.totalBytes == total)
        #expect(total > 0)
        let one = try #require(manifest.items.first { $0.relativeName == "accounts/alpha/sessions/local_one.json" })
        #expect(one.size == 3)
        #expect(one.accountId == "alpha")
        #expect(one.kind == .directoryFile)
        let config = try #require(manifest.items.first { $0.relativeName == "app/config.json" })
        #expect(config.accountId == nil)
        #expect(config.kind == .file)

        // What is on disk reads back as the same manifest.
        let listed = listSnapshots(in: box.destination)
        #expect(listed == [manifest])
    }

    @Test func unwritableDestinationFailsCleanly() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: box.destination.path)
        #expect(throws: SnapshotError.self) { try box.create() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.destination.path).isEmpty)
        do {
            _ = try box.create()
        } catch let error as SnapshotError {
            guard case .destinationNotWritable = error else {
                Issue.record("wrong error: \(error)")
                return
            }
        }
    }

    @Test func missingParentDestinationFailsCleanly() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let target = box.root.appendingPathComponent("not-here/deeper", isDirectory: true)
        #expect(throws: SnapshotError.destinationNotWritable(target.path)) {
            try createSnapshot(accounts: box.accounts, to: target, supportDir: box.support, home: box.home)
        }
        #expect(!FileManager.default.fileExists(atPath: box.root.appendingPathComponent("not-here").path))
    }

    @Test func destinationThatIsAFileFailsCleanly() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let file = box.root.appendingPathComponent("a-file")
        try box.fill(file, "x")
        #expect(throws: SnapshotError.destinationNotWritable(file.path)) {
            try createSnapshot(accounts: box.accounts, to: file, supportDir: box.support, home: box.home)
        }
    }

    @Test func snapshotCreatesTheDestinationWhenItsParentExists() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let target = box.root.appendingPathComponent("fresh-destination", isDirectory: true)
        let manifest = try createSnapshot(accounts: box.accounts, to: target, supportDir: box.support, home: box.home)
        #expect(manifest.items.count == expectedNames.count)
        #expect(listSnapshots(in: target).count == 1)
    }

    @Test func snapshotNeverOverwritesAnEarlierSnapshot() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let moment = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try box.create(now: moment)
        let firstFolder = try #require(first.folder)
        let firstManifestBytes = try Data(contentsOf: firstFolder.appendingPathComponent("manifest.json"))

        try box.fill(box.alphaSessions.appendingPathComponent("local_one.json"), "changed")
        let second = try box.create(now: moment)
        let third = try box.create(now: moment)

        let names = [first, second, third].compactMap { $0.folder?.lastPathComponent }
        #expect(Set(names).count == 3)
        #expect(names[1] == names[0] + "-2")
        #expect(names[2] == names[0] + "-3")
        #expect(try Data(contentsOf: firstFolder.appendingPathComponent("manifest.json")) == firstManifestBytes)
        #expect(box.read(try box.manifestFile(first, "accounts/alpha/sessions/local_one.json")) == "one")
        #expect(box.read(try box.manifestFile(second, "accounts/alpha/sessions/local_one.json")) == "changed")
    }

    @Test func listSnapshotsIsNewestFirstAndIgnoresBrokenFolders() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let older = try box.create(now: Date(timeIntervalSince1970: 1_700_000_000))
        let newer = try box.create(now: Date(timeIntervalSince1970: 1_800_000_000))
        // A folder without a manifest, one with garbage, a stray file and an unrelated folder.
        try FileManager.default.createDirectory(at: box.destination.appendingPathComponent("snapshot-20990101-000000"), withIntermediateDirectories: true)
        try box.fill(box.destination.appendingPathComponent("snapshot-20990102-000000/manifest.json"), "{ not json")
        try box.fill(box.destination.appendingPathComponent("snapshot-stray.txt"), "x")
        try FileManager.default.createDirectory(at: box.destination.appendingPathComponent("vacation-photos"), withIntermediateDirectories: true)

        let listed = listSnapshots(in: box.destination)
        #expect(listed.map(\.stamp) == [newer.stamp, older.stamp])
        #expect(listSnapshots(in: box.root.appendingPathComponent("nowhere")).isEmpty)
    }

    @Test func sharedItemsAreDedupedAcrossSymlinks() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        let names = manifest.items.map(\.relativeName)
        // Beta links CLAUDE.md, agents and the foo skill to Alpha's, so they appear once, under shared/.
        #expect(!names.contains { $0.hasPrefix("accounts/beta/cli/CLAUDE.md") })
        #expect(!names.contains { $0.hasPrefix("accounts/beta/cli/agents") })
        #expect(!names.contains { $0.hasPrefix("accounts/beta/cli/skills/foo") })
        #expect(names.filter { $0.hasSuffix("reviewer.md") } == ["shared/agents/reviewer.md"])
        #expect(names.filter { $0.hasSuffix("CLAUDE.md") } == ["shared/CLAUDE.md"])
        // A skill only Beta has stays, under Beta.
        #expect(names.contains("accounts/beta/cli/skills/own/SKILL.md"))
    }

    @Test func oversizedFilesAreSkippedAndListed() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let big = box.alphaCLI.appendingPathComponent("agents/big.md")
        try box.fill(big, String(repeating: "b", count: 100))
        let manifest = try box.create(maxFileBytes: 40)
        #expect(!manifest.items.contains { $0.relativeName == "shared/agents/big.md" })
        #expect(manifest.skipped.count == 1)
        #expect(manifest.skipped[0].contains(big.path))
        #expect(manifest.skipped[0].contains("larger than"))
        #expect(manifest.items.count == expectedNames.count)
        // A file exactly at the limit is kept.
        let exact = try box.create(maxFileBytes: 100)
        #expect(exact.skipped.isEmpty)
        #expect(exact.items.contains { $0.relativeName == "shared/agents/big.md" })
    }

    @Test func symlinkedFilesOutsideOwnedFoldersAreSkippedAndListed() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let outside = box.root.appendingPathComponent("outside", isDirectory: true)
        try box.fill(outside.appendingPathComponent("target.md"), "from outside")
        try box.fill(outside.appendingPathComponent("folder/inner.md"), "inner")
        let fm = FileManager.default
        let agents = box.alphaCLI.appendingPathComponent("agents")
        try fm.createSymbolicLink(at: agents.appendingPathComponent("link.md"), withDestinationURL: outside.appendingPathComponent("target.md"))
        try fm.createSymbolicLink(at: agents.appendingPathComponent("dirlink"), withDestinationURL: outside.appendingPathComponent("folder"))
        try fm.createSymbolicLink(at: agents.appendingPathComponent("dangling.md"), withDestinationURL: outside.appendingPathComponent("gone.md"))
        // A named file linked to outside is skipped too.
        try fm.removeItem(at: box.alphaCLI.appendingPathComponent("settings.json"))
        try fm.createSymbolicLink(
            at: box.alphaCLI.appendingPathComponent("settings.json"), withDestinationURL: outside.appendingPathComponent("target.md")
        )

        let manifest = try box.create()
        #expect(!manifest.items.contains { $0.relativeName.contains("link.md") || $0.relativeName.contains("dirlink") })
        #expect(!manifest.items.contains { $0.relativeName.contains("inner.md") || $0.relativeName == "accounts/alpha/cli/settings.json" })
        let listed = manifest.skipped.first { $0.contains(agents.appendingPathComponent("link.md").path) }
        #expect(listed?.contains("outside the folders this app owns") == true)
        #expect(manifest.skipped.contains { $0.contains("dirlink") })
        #expect(manifest.skipped.contains { $0.contains("dangling.md") })
        #expect(manifest.skipped.contains { $0.contains("settings.json") && $0.contains("outside the folders this app owns") })
        // Nothing from outside ended up in the snapshot folder.
        let folder = try #require(manifest.folder)
        let files = try #require(FileManager.default.enumerator(atPath: folder.path)).compactMap { $0 as? String }
        #expect(!files.contains { $0.contains("link.md") })
    }

    @Test func symlinkedFileInsideOwnedFoldersIsStoredUnderItsResolvedPath() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        // Gamma comes before Beta, and its settings.json links to Beta's real one, so the entry is Gamma's
        // but points at the real file inside Beta's CLI folder.
        let gammaData = box.root.appendingPathComponent("Gamma", isDirectory: true)
        let gammaCLI = box.home.appendingPathComponent(".claude-account3", isDirectory: true)
        try FileManager.default.createDirectory(at: gammaData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gammaCLI, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: gammaCLI.appendingPathComponent("settings.json"), withDestinationURL: box.betaCLI.appendingPathComponent("settings.json")
        )
        let gamma = AccountCopy(
            id: "gamma", label: "Gamma", badge: "G", isDefault: false, dataDir: gammaData.path, cliConfigDir: gammaCLI.path
        )
        let accounts = [box.alpha, gamma, box.beta]
        let manifest = try createSnapshot(accounts: accounts, to: box.destination, supportDir: box.support, home: box.home)

        let entry = try #require(manifest.items.first { $0.relativeName == "accounts/gamma/cli/settings.json" })
        let real = box.betaCLI.appendingPathComponent("settings.json").resolvingSymlinksInPath().path
        #expect(URL(fileURLWithPath: entry.originalPath).resolvingSymlinksInPath().path == real)
        #expect(!entry.originalPath.contains("Gamma") && !entry.originalPath.contains("account3"))
        #expect(box.read(try box.manifestFile(manifest, entry.relativeName)) == "beta settings")
        // Beta's own file is the same file, so it is stored once.
        #expect(!manifest.items.contains { $0.relativeName == "accounts/beta/cli/settings.json" })

        // Restoring writes the real file; the destination is not a link, so it is not blocked.
        try box.fill(box.betaCLI.appendingPathComponent("settings.json"), "edited")
        let plan = planRestore(
            manifest, accounts: accounts, running: RunningCopies(lister: idleLister), supportDir: box.support, home: box.home
        )
        let change = try #require(plan.changes.first { $0.entry.relativeName == "accounts/gamma/cli/settings.json" })
        #expect(change.action == .replace)
        let result = try applyRestore(plan, backup: try box.session(), running: RunningCopies(lister: idleLister))
        #expect(result.restored == 1)
        #expect(box.read(box.betaCLI.appendingPathComponent("settings.json")) == "beta settings")
        #expect(fileTypeIsRegular(box.betaCLI.appendingPathComponent("settings.json")))
    }

    @Test func nameCollisionDetectionCoversExistsAndNotEmpty() {
        #expect(isNameCollision(CocoaError(.fileWriteFileExists)))
        #expect(isNameCollision(NSError(domain: NSPOSIXErrorDomain, code: Int(EEXIST))))
        #expect(isNameCollision(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTEMPTY))))
        let wrapped = NSError(
            domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTEMPTY))]
        )
        #expect(isNameCollision(wrapped))
        #expect(!isNameCollision(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))))
        #expect(!isNameCollision(CocoaError(.fileNoSuchFile)))
    }

    @Test func snapshotGivesUpWhenAThousandNamesAreTaken() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let moment = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try #require(try box.create(now: moment).folder)
        for attempt in 2...1000 {
            try FileManager.default.createDirectory(
                at: box.destination.appendingPathComponent("\(first.lastPathComponent)-\(attempt)"), withIntermediateDirectories: false
            )
        }
        #expect(throws: SnapshotError.self) { try box.create(now: moment) }
        // No temp folder is left behind.
        let left = try FileManager.default.contentsOfDirectory(atPath: box.destination.path)
        #expect(left.allSatisfy { $0.hasPrefix("snapshot-") })
        #expect(left.count == 1000)
    }
}

private func fileTypeIsRegular(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeRegular
}

@Suite struct SnapshotRestoreTests {
    private func changed(_ plan: RestorePlan, _ name: String) throws -> RestoreChange {
        try #require(plan.changes.first { $0.entry.relativeName == name }, "no entry \(name)")
    }

    @Test func restoreDryRunListsChanges() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        let one = box.alphaSessions.appendingPathComponent("local_one.json")
        let two = box.alphaSessions.appendingPathComponent("local_two.json")
        try box.fill(one, "edited")
        try FileManager.default.removeItem(at: two)

        let plan = box.plan(manifest)
        #expect(plan.hasBlockers == false)
        #expect(plan.adds.map(\.entry.relativeName) == ["accounts/alpha/sessions/local_two.json"])
        #expect(plan.replaces.map(\.entry.relativeName) == ["accounts/alpha/sessions/local_one.json"])
        #expect(plan.unchanged.count == expectedNames.count - 2)
        #expect(plan.blocked.isEmpty)
        #expect(plan.pending.count == 2)
        #expect(plan.bytesToWrite == 3 + 3)
        let replace = try changed(plan, "accounts/alpha/sessions/local_one.json")
        #expect(replace.action == .replace)
        #expect(replace.destination.path == one.path)
        #expect(replace.account?.id == "alpha")

        // Planning is read-only: nothing changed on disk and no backup was made.
        #expect(box.read(one) == "edited")
        #expect(!FileManager.default.fileExists(atPath: two.path))
        #expect(!FileManager.default.fileExists(atPath: box.backups.path))
    }

    @Test func restoreBacksUpReplacedFiles() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        let one = box.alphaSessions.appendingPathComponent("local_one.json")
        let two = box.alphaSessions.appendingPathComponent("local_two.json")
        try box.fill(one, "edited")
        try FileManager.default.removeItem(at: two)

        let plan = box.plan(manifest)
        let session = try box.session()
        let result = try applyRestore(plan, backup: session, running: RunningCopies(lister: idleLister))
        #expect(result.restored == 2)
        #expect(result.failed == 0)
        #expect(result.errors.isEmpty)
        #expect(box.read(one) == "one")
        #expect(box.read(two) == "two")

        let backupManifest = try JSONDecoder().decode(
            BackupManifest.self, from: Data(contentsOf: session.directory.appendingPathComponent("manifest.json"))
        )
        #expect(backupManifest.added == [two.path])
        #expect(backupManifest.refreshed.map(\.path) == [one.path])
        let saved = try #require(backupManifest.refreshed.first)
        #expect(box.read(URL(fileURLWithPath: saved.backup)) == "edited")
        // No temp files are left next to the restored files.
        #expect(try box.names(in: box.alphaSessions).contains { $0.hasPrefix(".restore-") } == false)
    }

    @Test func replaceBackupRestoresOriginalBytesViaUndo() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        let one = box.alphaSessions.appendingPathComponent("local_one.json")
        let two = box.alphaSessions.appendingPathComponent("local_two.json")
        try box.fill(one, "edited")
        try FileManager.default.removeItem(at: two)

        let session = try box.session()
        _ = try applyRestore(box.plan(manifest), backup: session, running: RunningCopies(lister: idleLister))
        #expect(box.read(one) == "one")

        let trashed = Trashed()
        let report = try undo(
            stamp: session.stamp, root: box.backups, running: RunningCopies(lister: idleLister),
            copies: box.accounts, remover: { try trashed.moveAway($0, root: box.root) }
        )
        #expect(report.restored == 1)
        #expect(report.removed == 1)
        #expect(report.failed == 0)
        #expect(box.read(one) == "edited")
        #expect(!FileManager.default.fileExists(atPath: two.path))
    }

    @Test func unchangedEntriesAreNotBackedUpOrWritten() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        let one = box.alphaSessions.appendingPathComponent("local_one.json")
        let before = try #require(try FileManager.default.attributesOfItem(atPath: one.path)[.modificationDate] as? Date)

        let plan = box.plan(manifest)
        #expect(plan.unchanged.count == expectedNames.count)
        #expect(plan.pending.isEmpty)
        #expect(plan.bytesToWrite == 0)
        let session = try box.session()
        let result = try applyRestore(plan, backup: session, running: RunningCopies(lister: idleLister))
        #expect(result.restored == 0)
        #expect(result.failed == 0)
        #expect(result.skipped == expectedNames.count)
        let after = try #require(try FileManager.default.attributesOfItem(atPath: one.path)[.modificationDate] as? Date)
        #expect(before == after)
        // The caller finishes the session; a run that wrote nothing records nothing.
        try session.finish()
        let backupManifest = try JSONDecoder().decode(
            BackupManifest.self, from: Data(contentsOf: session.directory.appendingPathComponent("manifest.json"))
        )
        #expect(backupManifest.added.isEmpty)
        #expect(backupManifest.refreshed.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: session.directory.appendingPathComponent("files").path).isEmpty)
    }

    @Test func restoreRefusedForRunningCopy() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        let one = box.alphaSessions.appendingPathComponent("local_one.json")
        let layout = box.alphaData.appendingPathComponent("claude_desktop_config.json")
        let settings = box.alphaCLI.appendingPathComponent("settings.json")
        let betaRecord = box.betaSessions.appendingPathComponent("local_three.json")
        try box.fill(one, "edited")
        try box.fill(layout, "edited layout")
        try box.fill(settings, "edited settings")
        try box.fill(betaRecord, "edited three")

        let lister = box.runningLine(box.alpha)
        let plan = box.plan(manifest, lister: lister)
        #expect(plan.hasBlockers)
        #expect(try changed(plan, "accounts/alpha/sessions/local_one.json").action == .blocked("copy is running"))
        #expect(try changed(plan, "accounts/alpha/desktop-config/claude_desktop_config.json").action == .blocked("copy is running"))
        // The CLI settings and the other copy are not blocked by Alpha's desktop app running.
        #expect(try changed(plan, "accounts/alpha/cli/settings.json").action == .replace)
        #expect(try changed(plan, "accounts/beta/sessions/local_three.json").action == .replace)
        #expect(plan.blocked.count == 2)
        #expect(plan.bytesToWrite == Int64("alpha settings".utf8.count + "three".utf8.count))

        let result = try applyRestore(plan, backup: try box.session(), running: RunningCopies(lister: lister))
        #expect(result.restored == 2)
        #expect(box.read(one) == "edited")
        #expect(box.read(layout) == "edited layout")
        #expect(box.read(settings) == "alpha settings")
        #expect(box.read(betaRecord) == "three")
    }

    @Test func unreadableProcessListingBlocksDesktopEntries() throws {
        struct Broken: ProcessLister {
            struct Failure: Error {}
            func lines() throws -> [String] { throw Failure() }
        }
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        try box.fill(box.alphaSessions.appendingPathComponent("local_one.json"), "edited")
        let plan = box.plan(manifest, lister: Broken())
        #expect(try changed(plan, "accounts/alpha/sessions/local_one.json").action == .blocked("copy is running"))
    }

    @Test func runningRecheckAtApplyWritesNothing() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        let one = box.alphaSessions.appendingPathComponent("local_one.json")
        let two = box.alphaSessions.appendingPathComponent("local_two.json")
        try box.fill(one, "edited")
        try FileManager.default.removeItem(at: two)

        // Planned while Alpha was closed, applied after it was opened.
        let plan = box.plan(manifest)
        #expect(plan.hasBlockers == false)
        let session = try box.session()
        let result = try applyRestore(plan, backup: session, running: RunningCopies(lister: box.runningLine(box.alpha)))
        #expect(result.restored == 0)
        #expect(result.failed == 0)
        #expect(result.skipped >= 2)
        #expect(result.notes.contains { $0.contains("running") })
        #expect(box.read(one) == "edited")
        #expect(!FileManager.default.fileExists(atPath: two.path))
        // The caller finishes the session; a run that wrote nothing records nothing.
        try session.finish()
        let backupManifest = try JSONDecoder().decode(
            BackupManifest.self, from: Data(contentsOf: session.directory.appendingPathComponent("manifest.json"))
        )
        #expect(backupManifest.added.isEmpty)
        #expect(backupManifest.refreshed.isEmpty)
    }

    @Test func restoreBlocksEntriesOutsideOwnedFolders() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        var manifest = try box.create()
        let elsewhere = box.root.appendingPathComponent("elsewhere/evil.txt")
        let cache = box.alphaData.appendingPathComponent("Cache/blob.bin")
        let traversal = box.alphaSessions.path + "/../../../elsewhere/up.txt"
        let indexes = manifest.items.indices.filter { manifest.items[$0].relativeName.hasPrefix("accounts/alpha/") }
        #expect(indexes.count >= 4)
        manifest.items[indexes[0]].originalPath = elsewhere.path
        manifest.items[indexes[1]].originalPath = cache.path
        manifest.items[indexes[2]].originalPath = traversal
        manifest.items[indexes[3]].originalPath = "relative/path.txt"
        try FileManager.default.removeItem(at: cache.deletingLastPathComponent())

        let plan = box.plan(manifest)
        #expect(plan.blocked.count == 4)
        #expect(plan.hasBlockers)
        for change in plan.blocked {
            guard case .blocked(let reason) = change.action else { continue }
            #expect(reason.contains("outside") || reason.contains("absolute") || reason.contains("unsafe"), "\(reason)")
        }
        let result = try applyRestore(plan, backup: try box.session(), running: RunningCopies(lister: idleLister))
        #expect(result.restored == 0)
        #expect(!FileManager.default.fileExists(atPath: elsewhere.path))
        #expect(!FileManager.default.fileExists(atPath: cache.path))
        #expect(!FileManager.default.fileExists(atPath: box.root.appendingPathComponent("elsewhere").path))
    }

    @Test func restoreBlocksADestinationBehindASymlinkOutsideOwnedFolders() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        let outside = box.root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        // The agents folder was swapped for a link that leaves the CLI folder, and one record became a link.
        try FileManager.default.removeItem(at: box.alphaCLI.appendingPathComponent("agents"))
        try FileManager.default.createSymbolicLink(at: box.alphaCLI.appendingPathComponent("agents"), withDestinationURL: outside)
        let record = box.alphaSessions.appendingPathComponent("local_one.json")
        try FileManager.default.removeItem(at: record)
        try box.fill(outside.appendingPathComponent("real.json"), "x")
        try FileManager.default.createSymbolicLink(at: record, withDestinationURL: outside.appendingPathComponent("real.json"))

        let plan = box.plan(manifest)
        guard case .blocked(let agentReason) = try changed(plan, "shared/agents/reviewer.md").action else {
            Issue.record("agent entry was not blocked")
            return
        }
        #expect(agentReason.contains("outside"))
        #expect(try changed(plan, "accounts/alpha/sessions/local_one.json").action == .blocked("destination is a symlink"))
        _ = try applyRestore(plan, backup: try box.session(), running: RunningCopies(lister: idleLister))
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("reviewer.md").path))
        #expect(box.read(outside.appendingPathComponent("real.json")) == "x")
    }

    @Test func restoreBlocksWhenSnapshotFileSizeDiffers() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        let one = box.alphaSessions.appendingPathComponent("local_one.json")
        try box.fill(one, "edited")
        let snapshotFile = try box.manifestFile(manifest, "accounts/alpha/sessions/local_one.json")
        try box.fill(snapshotFile, "one but much longer now")

        let plan = box.plan(manifest)
        #expect(try changed(plan, "accounts/alpha/sessions/local_one.json").action == .blocked("snapshot file changed"))
        let result = try applyRestore(plan, backup: try box.session(), running: RunningCopies(lister: idleLister))
        #expect(result.restored == 0)
        #expect(box.read(one) == "edited")

        // A missing snapshot file is blocked the same way.
        try FileManager.default.removeItem(at: snapshotFile)
        #expect(try changed(box.plan(manifest), "accounts/alpha/sessions/local_one.json").action == .blocked("snapshot file changed"))
    }

    @Test func applyChecksTheSnapshotFileAgainBeforeWriting() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        let one = box.alphaSessions.appendingPathComponent("local_one.json")
        try box.fill(one, "edited")
        let plan = box.plan(manifest)
        try box.fill(try box.manifestFile(manifest, "accounts/alpha/sessions/local_one.json"), "swapped after the plan")
        let result = try applyRestore(plan, backup: try box.session(), running: RunningCopies(lister: idleLister))
        #expect(result.restored == 0)
        #expect(box.read(one) == "edited")
        #expect(result.notes.contains { $0.contains("snapshot file changed") })
    }

    @Test func restoreBlocksUnsafeRelativeNames() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        var manifest = try box.create()
        manifest.items[0].relativeName = "../escape.txt"
        manifest.items[1].relativeName = "/etc/passwd"
        let plan = box.plan(manifest)
        #expect(plan.blocked.count == 2)
    }

    @Test func fileChangedBetweenPlanAndApplyIsStillBackedUp() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        let two = box.alphaSessions.appendingPathComponent("local_two.json")
        try FileManager.default.removeItem(at: two)
        let plan = box.plan(manifest)
        #expect(plan.adds.count == 1)
        // Something creates the file after the plan said "add".
        try box.fill(two, "appeared later")
        let session = try box.session()
        let result = try applyRestore(plan, backup: session, running: RunningCopies(lister: idleLister))
        #expect(result.restored == 1)
        #expect(box.read(two) == "two")
        let backupManifest = try JSONDecoder().decode(
            BackupManifest.self, from: Data(contentsOf: session.directory.appendingPathComponent("manifest.json"))
        )
        #expect(backupManifest.refreshed.map(\.path) == [two.path])
        #expect(box.read(URL(fileURLWithPath: try #require(backupManifest.refreshed.first).backup)) == "appeared later")
    }

    @Test func restoreIntoAMissingFolderCreatesIt() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        try FileManager.default.removeItem(at: box.alphaCLI.appendingPathComponent("agents"))
        let plan = box.plan(manifest)
        #expect(plan.adds.map(\.entry.relativeName).sorted() == ["shared/agents/reviewer.md", "shared/agents/sub/x.md"])
        let result = try applyRestore(plan, backup: try box.session(), running: RunningCopies(lister: idleLister))
        #expect(result.restored == 2)
        #expect(box.read(box.alphaCLI.appendingPathComponent("agents/sub/x.md")) == "x agent")
    }
}


@Suite struct SnapshotRestoreSafetyTests {
    private let escapes = "snapshot file escapes the snapshot"

    @Test func snapshotFilesFolderThatIsALinkOutOfTheSnapshotIsBlockedAtPlanAndApply() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        let folder = try #require(manifest.folder)
        let one = box.alphaSessions.appendingPathComponent("local_one.json")
        try box.fill(one, "edited")
        let before = box.plan(manifest)
        #expect(before.replaces.count == 1)

        // files/accounts moves to another folder (same content, same sizes) and a link takes its place.
        let other = box.root.appendingPathComponent("other-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: folder.appendingPathComponent("files/accounts"), to: other.appendingPathComponent("accounts"))
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("files/accounts"), withDestinationURL: other.appendingPathComponent("accounts")
        )

        let after = box.plan(manifest)
        let accountEntries = after.changes.filter { $0.entry.relativeName.hasPrefix("accounts/") }
        #expect(accountEntries.count == 8)
        #expect(accountEntries.allSatisfy { $0.action == .blocked(escapes) })
        // Entries outside the link are fine.
        #expect(after.changes.filter { $0.entry.relativeName.hasPrefix("shared/") }.allSatisfy { $0.action == .unchanged })

        for plan in [before, after] {
            let result = try applyRestore(plan, backup: try box.session(), running: RunningCopies(lister: idleLister))
            #expect(result.restored == 0)
            #expect(box.read(one) == "edited")
        }
        #expect(box.read(other.appendingPathComponent("accounts/alpha/sessions/local_one.json")) == "one")
    }

    @Test func aLinkedFileInsideFilesIsBlocked() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        let config = box.support.appendingPathComponent("config.json")
        try box.fill(config, "edited!!!!")
        // files/app/config.json becomes a link to a same-size file that sits inside files/ too.
        let file = try box.manifestFile(manifest, "app/config.json")
        let twin = file.deletingLastPathComponent().appendingPathComponent("twin.json")
        try FileManager.default.moveItem(at: file, to: twin)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: twin)
        let plan = box.plan(manifest)
        let change = try #require(plan.changes.first { $0.entry.relativeName == "app/config.json" })
        #expect(change.action == .blocked(escapes))
        let result = try applyRestore(plan, backup: try box.session(), running: RunningCopies(lister: idleLister))
        #expect(result.restored == 0)
        #expect(box.read(config) == "edited!!!!")
    }

    @Test func parentFolderSwappedForALinkBetweenPlanAndApplyWritesNothing() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        try box.fill(box.alphaCLI.appendingPathComponent("agents/reviewer.md"), "edited")
        let plan = box.plan(manifest)
        #expect(plan.replaces.map(\.entry.relativeName) == ["shared/agents/reviewer.md"])

        let outside = box.root.appendingPathComponent("outside", isDirectory: true)
        try box.fill(outside.appendingPathComponent("reviewer.md"), "outside original")
        try FileManager.default.removeItem(at: box.alphaCLI.appendingPathComponent("agents"))
        try FileManager.default.createSymbolicLink(at: box.alphaCLI.appendingPathComponent("agents"), withDestinationURL: outside)

        let session = try box.session()
        let result = try applyRestore(plan, backup: session, running: RunningCopies(lister: idleLister))
        #expect(result.restored == 0)
        #expect(result.notes.contains { $0.contains("outside the folders this app owns") })
        #expect(box.read(outside.appendingPathComponent("reviewer.md")) == "outside original")
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("sub").path))
        try session.finish()
        let backupManifest = try JSONDecoder().decode(
            BackupManifest.self, from: Data(contentsOf: session.directory.appendingPathComponent("manifest.json"))
        )
        #expect(backupManifest.added.isEmpty && backupManifest.refreshed.isEmpty)
    }

    @Test func missingParentOfAFileTargetIsNotCreated() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        try FileManager.default.removeItem(at: box.betaCLI.appendingPathComponent("skills/own"))
        try FileManager.default.removeItem(at: box.betaCLI.appendingPathComponent("settings.json"))
        try FileManager.default.removeItem(at: box.betaCLI.appendingPathComponent("skills/foo"))
        try FileManager.default.removeItem(at: box.betaCLI.appendingPathComponent("skills"))
        try FileManager.default.removeItem(at: box.betaCLI.appendingPathComponent("CLAUDE.md"))
        try FileManager.default.removeItem(at: box.betaCLI.appendingPathComponent("agents"))
        try FileManager.default.removeItem(at: box.betaCLI)
        let plan = box.plan(manifest)
        let settings = try #require(plan.changes.first { $0.entry.relativeName == "accounts/beta/cli/settings.json" })
        #expect(settings.action == .blocked("parent folder is missing"))
        // Beta's own skill needs the skills folder, whose parent (the CLI folder) is gone: nothing above an owned
        // folder is created either.
        let skill = plan.changes.first { $0.entry.relativeName == "accounts/beta/cli/skills/own/SKILL.md" }
        #expect(skill?.action == .blocked("parent folder is missing"))
        _ = try applyRestore(plan, backup: try box.session(), running: RunningCopies(lister: idleLister))
        #expect(!FileManager.default.fileExists(atPath: box.betaCLI.path))
    }

    @Test func anyMatchingRunningCopyBlocksOverlappingFolders() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        let manifest = try box.create()
        let record = box.betaSessions.appendingPathComponent("local_three.json")
        try box.fill(record, "edited three")
        // Alpha is told to keep its records in Beta's folder, so the path matches both copies' targets,
        // with Alpha's first.
        var alphaOverlapping = box.alpha
        alphaOverlapping.sessionsDir = box.betaSessions.path
        let accounts = [alphaOverlapping, box.beta]
        func plan(_ lister: ProcessLister) -> RestorePlan {
            planRestore(manifest, accounts: accounts, running: RunningCopies(lister: lister), supportDir: box.support, home: box.home)
        }
        let name = "accounts/beta/sessions/local_three.json"
        #expect(plan(idleLister).changes.first { $0.entry.relativeName == name }?.action == .replace)
        let betaRunning = plan(box.runningLine(box.beta)).changes.first { $0.entry.relativeName == name }
        #expect(betaRunning?.action == .blocked("copy is running"))
        #expect(betaRunning?.desktopOwners.map(\.id).sorted() == ["alpha", "beta"])
        // And at apply time, with a plan made while both were closed.
        let result = try applyRestore(plan(idleLister), backup: try box.session(), running: RunningCopies(lister: box.runningLine(box.beta)))
        #expect(result.restored == 0)
        #expect(box.read(record) == "edited three")
    }

    @Test func sessionRecordsMustBeLocalJsonDirectlyInTheSessionsFolder() throws {
        let box = try SnapBox()
        defer { box.cleanup() }
        var manifest = try box.create()
        let indexes = manifest.items.indices.filter { manifest.items[$0].relativeName.contains("/sessions/") }
        #expect(indexes.count == 3)
        manifest.items[indexes[0]].originalPath = box.alphaSessions.appendingPathComponent("sub/local_x.json").path
        manifest.items[indexes[1]].originalPath = box.alphaSessions.appendingPathComponent("notes.txt").path
        manifest.items[indexes[2]].originalPath = box.alphaSessions.appendingPathComponent("local_new.json").path
        let plan = box.plan(manifest)
        #expect(plan.changes.first { $0.entry.relativeName == manifest.items[indexes[0]].relativeName }?.action
            == .blocked("destination is outside the folders this app owns"))
        #expect(plan.changes.first { $0.entry.relativeName == manifest.items[indexes[1]].relativeName }?.action
            == .blocked("destination is outside the folders this app owns"))
        #expect(plan.changes.first { $0.entry.relativeName == manifest.items[indexes[2]].relativeName }?.action == .add)
        // The file name rule also holds for the not-yet-existing records folder of a fresh install.
        try FileManager.default.removeItem(at: box.alphaSessions.deletingLastPathComponent())
        manifest.items[indexes[2]].originalPath = box.alphaData.appendingPathComponent("claude-code-sessions/accZ/org/local_fresh.json").path
        manifest.items[indexes[0]].originalPath = box.alphaData.appendingPathComponent("claude-code-sessions/accZ/org/deeper/local_fresh.json").path
        let fresh = box.plan(manifest)
        #expect(fresh.changes.first { $0.entry.relativeName == manifest.items[indexes[2]].relativeName }?.action == .add)
        #expect(fresh.changes.first { $0.entry.relativeName == manifest.items[indexes[0]].relativeName }?.action
            == .blocked("destination is outside the folders this app owns"))
    }
}

@Suite struct SnapshotRunnerTests {
    private func run(_ command: Command, box: RunnerBox, lister: ProcessLister = idleLister) -> (code: Int32, log: Collected) {
        let log = Collected()
        let code = runCommand(command, context: box.context(lister: lister), output: log.output)
        return (code, log)
    }

    @Test func parsesSnapshotCommands() throws {
        #expect(try parseArguments(["snapshot", "--to", "/tmp/x"]) == .snapshot(to: "/tmp/x"))
        #expect(try parseArguments(["snapshots", "--in", "/tmp/x"]) == .snapshots(in: "/tmp/x"))
        #expect(try parseArguments(["restore", "/tmp/s"]) == .restore(folder: "/tmp/s", dryRun: false))
        #expect(try parseArguments(["restore", "--dry-run", "/tmp/s"]) == .restore(folder: "/tmp/s", dryRun: true))
        #expect(throws: UsageError.self) { try parseArguments(["snapshot"]) }
        #expect(throws: UsageError.self) { try parseArguments(["snapshot", "--to"]) }
        #expect(throws: UsageError.self) { try parseArguments(["snapshots"]) }
        #expect(throws: UsageError.self) { try parseArguments(["restore"]) }
        #expect(throws: UsageError.self) { try parseArguments(["restore", "a", "b"]) }
        #expect(throws: UsageError.self) { try parseArguments(["restore", "--nope", "a"]) }
    }

    @Test func snapshotListsThenDryRunRestorePrintsThePlan() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let drive = box.root.appendingPathComponent("drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)

        let made = run(.snapshot(to: drive.path), box: box)
        #expect(made.code == 0)
        let folder = try #require(listSnapshots(in: drive).first?.folder)
        #expect(made.log.outText.contains(folder.path))
        // session record, two layout configs, app config
        #expect(made.log.outText.contains("4 files"))

        let listed = run(.snapshots(in: drive.path), box: box)
        #expect(listed.code == 0)
        #expect(listed.log.outText.contains(folder.lastPathComponent))
        #expect(listed.log.outText.contains("4 files"))

        // Edit the record, delete nothing else: the dry run shows one replace and writes nothing.
        let record = box.alphaSessions.appendingPathComponent("local_one.json")
        let edited = Data("{\"edited\":true}".utf8)
        try edited.write(to: record)
        let dry = run(.restore(folder: folder.path, dryRun: true), box: box)
        #expect(dry.code == 0)
        #expect(dry.log.outText.contains("replace \(record.path)"))
        #expect(dry.log.outText.contains("0 to add, 1 to replace, 3 unchanged, 0 blocked"))
        #expect(try Data(contentsOf: record) == edited)
        #expect(box.backupFolders().isEmpty)

        let empty = run(.snapshots(in: box.root.appendingPathComponent("nothing").path), box: box)
        #expect(empty.code == 0)
        #expect(empty.log.outText.contains("no snapshots"))
    }

    @Test func realRestoreBacksUpAndBlockedOnlyExitsTwo() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let drive = box.root.appendingPathComponent("drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        let original = try Data(contentsOf: box.alphaSessions.appendingPathComponent("local_one.json"))
        #expect(run(.snapshot(to: drive.path), box: box).code == 0)
        let folder = try #require(listSnapshots(in: drive).first?.folder)
        let record = box.alphaSessions.appendingPathComponent("local_one.json")
        try Data("{\"edited\":true}".utf8).write(to: record)

        // Alpha is running: the only change is blocked, nothing is written, exit 2, no backup folder.
        let line = "42 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=\(box.alphaData.path)"
        let blocked = run(.restore(folder: folder.path, dryRun: false), box: box, lister: FixedLister(output: [line]))
        #expect(blocked.code == 2)
        #expect(blocked.log.outText.contains("blocked \(record.path): copy is running"))
        #expect(try Data(contentsOf: record) == Data("{\"edited\":true}".utf8))
        #expect(box.backupFolders().isEmpty)

        let real = run(.restore(folder: folder.path, dryRun: false), box: box)
        #expect(real.code == 0)
        #expect(try Data(contentsOf: record) == original)
        let stamp = try #require(box.backupFolders().first)
        #expect(real.log.outText.contains("done: 1 restored, 0 failed. Undo with: claude-accounts undo \(stamp)"))

        // The restore run is undone with the existing undo.
        let undone = run(.undo(stamp: stamp), box: box)
        #expect(undone.code == 0)
        #expect(try Data(contentsOf: record) == Data("{\"edited\":true}".utf8))
    }

    @Test func badSnapshotFolderIsAnError() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        let result = run(.restore(folder: box.root.appendingPathComponent("no-such-snapshot").path, dryRun: true), box: box)
        #expect(result.code == 1)
        #expect(result.log.errText.contains("error:"))
    }

    @Test func undoHintIsPrintedOnlyWhenSomethingWasRestored() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let drive = box.root.appendingPathComponent("drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        #expect(run(.snapshot(to: drive.path), box: box).code == 0)
        let folder = try #require(listSnapshots(in: drive).first?.folder)
        try Data("{\"edited\":true}".utf8).write(to: box.alphaSessions.appendingPathComponent("local_one.json"))

        // The folder cannot be written, so the one replace fails and nothing is restored.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: box.alphaSessions.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.alphaSessions.path) }
        let failed = run(.restore(folder: folder.path, dryRun: false), box: box)
        #expect(failed.code == 1)
        #expect(failed.log.outText.contains("done: 0 restored, 1 failed."))
        #expect(!failed.log.outText.contains("Undo with"))

        // Nothing to write at all: no hint either.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.alphaSessions.path)
        #expect(run(.restore(folder: folder.path, dryRun: false), box: box).code == 0)
        let again = run(.restore(folder: folder.path, dryRun: false), box: box)
        #expect(again.code == 0)
        #expect(again.log.outText.contains("done: 0 restored, 0 failed."))
        #expect(!again.log.outText.contains("Undo with"))
    }
}
