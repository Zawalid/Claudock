import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// Automatic backups, keeping the newest snapshots, and bringing conversation text back. Temp folders only; the
/// box's trash stands for the Trash.
@MainActor
@Suite struct AutomaticBackupsTests {
    private func loaded(_ box: UIBox) async throws -> BackupsModel {
        _ = try box.writeCLIFolders()
        try FileManager.default.createDirectory(at: box.snapshotsFolder, withIntermediateDirectories: true)
        let model = BackupsModel(dependencies: box.backupDependencies())
        await model.load()
        await model.setDestination(box.snapshotsFolder)
        return model
    }

    @Test func nothingRunsWhileItIsOffOrTheLastBackupIsRecent() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.makeSnapshot(daysAgo: 3)
        let model = try await loaded(box)

        await model.runAutomaticBackupIfDue()
        #expect(listSnapshots(in: box.snapshotsFolder).count == 1)

        model.automaticEnabled = true
        try box.makeSnapshot(daysAgo: 0.5)
        await model.load()
        await model.runAutomaticBackupIfDue()
        #expect(listSnapshots(in: box.snapshotsFolder).count == 2)
        #expect(model.automaticStatus == nil)
    }

    @Test func aBackupIsMadeWhenTheNewestIsOldAndNotAgainRightAfter() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.makeSnapshot(daysAgo: 2)
        let model = try await loaded(box)
        model.automaticEnabled = true

        await model.runAutomaticBackupIfDue()

        #expect(listSnapshots(in: box.snapshotsFolder).count == 2)
        #expect(model.automaticStatus?.hasPrefix("Backed up automatically.") == true)
        #expect(model.phase == .idle)
        #expect(box.dependencies().writeGate.isHeld == false)
        await model.runAutomaticBackupIfDue()
        #expect(listSnapshots(in: box.snapshotsFolder).count == 2)
    }

    @Test func aFirstBackupIsMadeWhenThereIsNone() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = try await loaded(box)
        model.automaticEnabled = true

        await model.runAutomaticBackupIfDue()

        #expect(listSnapshots(in: box.snapshotsFolder).count == 1)
    }

    @Test func onlyTheNewestSnapshotsAreKeptAndTheRestGoToTheTrash() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        for days in [6.0, 5, 4, 3, 2] { try box.makeSnapshot(daysAgo: days) }
        let before = listSnapshots(in: box.snapshotsFolder)
        let oldest = Array(before.suffix(3)).compactMap { $0.folder?.lastPathComponent }
        let notes = box.snapshotsFolder.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        let model = try await loaded(box)
        model.automaticEnabled = true
        model.setKeepCount(3)

        await model.runAutomaticBackupIfDue()

        let kept = listSnapshots(in: box.snapshotsFolder)
        #expect(kept.count == 3)
        #expect(kept.first?.createdAt == UIBox.now)
        let keptNames = Set(kept.compactMap { $0.folder?.lastPathComponent })
        let cleared = Set(oldest.suffix(2))
        let trashed = Set(box.trashedNames())
        #expect(keptNames.isDisjoint(with: cleared))
        #expect(trashed.isSuperset(of: cleared))
        #expect(FileManager.default.fileExists(atPath: notes.path))
        #expect(model.automaticStatus == "Backed up automatically. 3 older backups moved to the Trash.")
        _ = before
    }

    @Test func theRetentionNeverLeavesFewerThanThree() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        for days in [4.0, 3, 2] { try box.makeSnapshot(daysAgo: days) }
        #expect(snapshotsBeyondNewest(1, in: box.snapshotsFolder).isEmpty)
        try box.makeSnapshot(daysAgo: 1)
        #expect(snapshotsBeyondNewest(1, in: box.snapshotsFolder).count == 1)
        #expect(snapshotsBeyondNewest(10, in: box.snapshotsFolder).isEmpty)
        let model = BackupsModel(dependencies: box.backupDependencies())
        model.setKeepCount(1)
        #expect(model.keepCount == minimumKeptSnapshots)
    }

    @Test func anEmptySnapshotNeverTakesThePlaceOfAFullOne() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let full = try box.makeSnapshot(daysAgo: 9)
        try box.makeSnapshot(daysAgo: 8)
        try box.makeSnapshot(daysAgo: 7)
        for days in [3.0, 2, 1] {
            let empty = try box.makeSnapshot(daysAgo: days)
            let manifest = try #require(empty.folder).appendingPathComponent("manifest.json")
            var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
            json["items"] = []
            try JSONSerialization.data(withJSONObject: json).write(to: manifest)
        }
        #expect(!full.items.isEmpty)

        let cleared = snapshotsBeyondNewest(3, in: box.snapshotsFolder).map(\.stamp)

        // The three full ones stay, the newest empty one stays, the two older empty ones go.
        #expect(cleared.count == 2)
        #expect(!cleared.contains(full.stamp))
        #expect(listSnapshots(in: box.snapshotsFolder).count == 6)
    }

    @Test func aTextCopyThatDidNotHappenIsReportedEvenThoughTheSnapshotWasSaved() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = try await loaded(box)
        model.automaticEnabled = true
        model.transcriptsEnabled = true
        nonisolated(unsafe) var reason: String?
        model.automaticFailed = { reason = $0 }

        await model.runAutomaticBackupIfDue()

        #expect(listSnapshots(in: box.snapshotsFolder).count == 1)
        #expect(reason?.hasPrefix("The snapshot was saved, but not everything was copied.") == true)
        #expect(model.automaticStatus == reason)
    }

    @Test func nothingChosenToBackUpMakesNoBackupAndNoFailure() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = try await loaded(box)
        model.automaticEnabled = true
        for kind in BackupKind.allCases { model.set(kind, included: false) }
        nonisolated(unsafe) var told = false
        model.automaticFailed = { _ in told = true }

        await model.runAutomaticBackupIfDue()
        await model.runAutomaticBackupIfDue()

        #expect(listSnapshots(in: box.snapshotsFolder).isEmpty)
        #expect(!told)
    }

    @Test func aMissingBackupFolderWaitsAndSaysSo() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = try await loaded(box)
        model.automaticEnabled = true
        try FileManager.default.removeItem(at: box.snapshotsFolder)
        nonisolated(unsafe) var failures = 0
        model.automaticFailed = { _ in failures += 1 }

        await model.runAutomaticBackupIfDue()

        #expect(model.automaticStatus?.hasPrefix("Waiting for the backup folder.") == true)
        #expect(failures == 0)
        #expect(!FileManager.default.fileExists(atPath: box.snapshotsFolder.path))
    }

    @Test func aFailedBackupIsReportedAndRetriedLater() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = try await loaded(box)
        model.automaticEnabled = true
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: box.snapshotsFolder.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.snapshotsFolder.path) }
        nonisolated(unsafe) var reason: String?
        model.automaticFailed = { reason = $0 }

        await model.runAutomaticBackupIfDue()

        #expect(reason != nil)
        #expect(model.automaticStatus?.hasPrefix("The last automatic backup failed.") == true)
        #expect(listSnapshots(in: box.snapshotsFolder).isEmpty)
        #expect(model.phase == .idle)
        reason = nil
        await model.runAutomaticBackupIfDue()
        #expect(reason == nil)
    }

    @Test func theSettingsAreRemembered() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = try await loaded(box)
        model.automaticEnabled = true
        model.setKeepCount(30)

        let reloaded = BackupsModel(dependencies: box.backupDependencies())
        nonisolated(unsafe) var told: [Bool] = []
        reloaded.automaticChanged = { told.append($0) }
        await reloaded.load()

        #expect(reloaded.automaticEnabled)
        #expect(reloaded.keepCount == 30)
        #expect(told == [true])
        reloaded.automaticEnabled = false
        #expect(told == [true, false])
    }

    // MARK: Conversation text

    private func backedUpText(_ box: UIBox) async throws -> (model: BackupsModel, cli: (main: URL, copy: URL)) {
        let fm = FileManager.default
        let cli = try box.writeCLIFolders()
        for (folder, name) in [(cli.main, "main"), (cli.copy, "copy")] {
            try fm.createDirectory(at: folder.appendingPathComponent("projects/p"), withIntermediateDirectories: true)
            try Data("talk \(name)".utf8).write(to: folder.appendingPathComponent("projects/p/\(name).jsonl"))
            try Data("more \(name)".utf8).write(to: folder.appendingPathComponent("projects/p/\(name)-2.jsonl"))
        }
        try fm.createDirectory(at: box.snapshotsFolder, withIntermediateDirectories: true)
        try fm.createDirectory(at: box.transcriptsFolder, withIntermediateDirectories: true)
        let model = BackupsModel(dependencies: box.backupDependencies())
        await model.load()
        await model.setDestination(box.snapshotsFolder)
        await model.setTranscriptsDestination(box.transcriptsFolder)
        model.transcriptsEnabled = true
        await model.prepareBackup()
        await model.startBackup()
        #expect(model.errors.isEmpty)
        return (model, (cli.main, cli.copy))
    }

    @Test func missingConversationsComeBackAndExistingOnesAreNeverReplaced() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let (model, cli) = try await backedUpText(box)
        let fm = FileManager.default
        try fm.removeItem(at: cli.main.appendingPathComponent("projects/p/main.jsonl"))
        try fm.removeItem(at: cli.copy.appendingPathComponent("projects/p/copy-2.jsonl"))
        try Data("newer".utf8).write(to: cli.main.appendingPathComponent("projects/p/main-2.jsonl"))

        await model.previewTextRestore()

        let preview = try #require(model.textRestorePreview)
        #expect(preview.fileCount == 2)
        #expect(preview.alreadyHere == 2)
        #expect(preview.lines.map(\.label).sorted() == ["Alpha", "Beta"])
        #expect(preview.canRestore)
        #expect(model.activeSheetIsText)

        await model.confirmTextRestore()

        #expect(model.textRestorePreview == nil)
        #expect(model.errors.isEmpty)
        #expect(model.message?.hasPrefix("Restored 2 conversation files") == true)
        #expect(try String(contentsOf: cli.main.appendingPathComponent("projects/p/main.jsonl"), encoding: .utf8) == "talk main")
        #expect(try String(contentsOf: cli.copy.appendingPathComponent("projects/p/copy-2.jsonl"), encoding: .utf8) == "more copy")
        #expect(try String(contentsOf: cli.main.appendingPathComponent("projects/p/main-2.jsonl"), encoding: .utf8) == "newer")
        let leftovers = (fm.enumerator(atPath: cli.main.path)?.allObjects as? [String] ?? []).filter { $0.contains(".partial-") }
        #expect(leftovers.isEmpty)

        await model.previewTextRestore()
        #expect(model.textRestorePreview?.fileCount == 0)
        #expect(model.textRestorePreview?.canRestore == false)
    }

    @Test func conversationsAreNotBroughtBackWhileSessionsUseTheFolder() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let (_, cli) = try await backedUpText(box)
        let missing = cli.main.appendingPathComponent("projects/p/main.jsonl")
        try FileManager.default.removeItem(at: missing)
        let lister = ProbeLister(["1 /sbin/launchd", "77 claude --resume HOME=\(box.home.path) PATH=/usr/bin CLAUDE_CONFIG_DIR=\(cli.main.path)"])
        let busy = BackupsModel(dependencies: box.backupDependencies(lister: lister))
        await busy.load()

        await busy.previewTextRestore()

        let preview = try #require(busy.textRestorePreview)
        #expect(preview.fileCount == 1)
        #expect(preview.blocked?.hasPrefix("Quit the Claude Code sessions using") == true)
        #expect(!preview.canRestore)
        await busy.confirmTextRestore()
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test func linksAndUnsafeNamesInTheBackupAreLeftOut() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let (model, cli) = try await backedUpText(box)
        let fm = FileManager.default
        let backup = box.transcriptsFolder.appendingPathComponent("projects/p", isDirectory: true)
        try fm.createSymbolicLink(atPath: backup.appendingPathComponent("link.jsonl").path, withDestinationPath: "/etc/hosts")
        try Data("half".utf8).write(to: backup.appendingPathComponent("x.jsonl.partial-\(UUID().uuidString)"))
        try fm.removeItem(at: cli.main.appendingPathComponent("projects/p/main.jsonl"))

        await model.previewTextRestore()

        let preview = try #require(model.textRestorePreview)
        #expect(preview.plan.parts.flatMap(\.files).map(\.relativePath) == ["p/main.jsonl"])
    }

    @Test func aFolderThatBecameALinkStopsThatFileOnly() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try await backedUpText(box)
        let fm = FileManager.default
        let main = box.home.appendingPathComponent(".claude/projects", isDirectory: true)
        try fm.removeItem(at: main.appendingPathComponent("p/main.jsonl"))
        let accounts = try loadConfig(at: box.configURL).accounts
        let plan = planConversationRestore(accounts: accounts, from: box.transcriptsFolder, home: box.home)
        #expect(plan.fileCount == 1)
        let elsewhere = box.root.appendingPathComponent("elsewhere", isDirectory: true)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.removeItem(at: main.appendingPathComponent("p"))
        try fm.createSymbolicLink(atPath: main.appendingPathComponent("p").path, withDestinationPath: elsewhere.path)

        let result = runConversationRestore(plan)

        #expect(result.failed == 1)
        #expect(result.restored == 0)
        #expect(try fm.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }
}

extension BackupsModel {
    /// Test shorthand: the text restore sheet is the one the window would show.
    var activeSheetIsText: Bool { textRestorePreview != nil }
}
