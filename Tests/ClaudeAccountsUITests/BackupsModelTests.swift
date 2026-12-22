import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

extension UIBox {
    /// The fixed "now" of `dependencies()`.
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    var snapshotsFolder: URL { root.appendingPathComponent("snapshots", isDirectory: true) }
    var transcriptsFolder: URL { root.appendingPathComponent("transcripts", isDirectory: true) }

    /// Dependencies for the backups view; the chooser hands back `chosen` without showing a panel.
    func backupDependencies(lister: ProcessLister = ProbeLister(), chosen: URL? = nil) -> AppDependencies {
        var deps = dependencies(lister: lister)
        deps.chooseFolder = { _, _ in chosen }
        deps.launcherBuilder = FakeLauncherBuilder().building
        return deps
    }

    @discardableResult
    func makeSnapshot(daysAgo: Double, accounts: [AccountCopy]? = nil) throws -> SnapshotManifest {
        try FileManager.default.createDirectory(at: snapshotsFolder, withIntermediateDirectories: true)
        return try createSnapshot(
            accounts: accounts ?? [alpha, beta], to: snapshotsFolder, supportDir: support, home: home,
            now: Self.now.addingTimeInterval(-daysAgo * 86_400)
        )
    }
}

@MainActor
@Suite struct BackupsModelTests {
    @Test func theChoicesAreRememberedAndShapeTheBackup() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        try box.addSession("s1", to: box.alphaSessions)
        try FileManager.default.createDirectory(at: box.snapshotsFolder, withIntermediateDirectories: true)
        let model = BackupsModel(dependencies: box.backupDependencies())
        await model.load()
        #expect(model.accounts.map(\.id) == ["alpha", "beta"])
        #expect(model.choice == .everything)
        await model.setDestination(box.snapshotsFolder)
        model.setAccount("beta", included: false)
        model.set(.settings, included: false)

        let reloaded = BackupsModel(dependencies: box.backupDependencies())
        await reloaded.load()
        #expect(reloaded.choice == BackupChoice(excludedKinds: [.settings], excludedAccounts: ["beta"]))
        await reloaded.prepareBackup()
        let pending = try #require(reloaded.pendingBackup)
        #expect(pending.accounts == ["Alpha"])
        #expect(!pending.kinds.contains(BackupKind.settings.title))
        await reloaded.startBackup()
        let names = try #require(listSnapshots(in: box.snapshotsFolder).first).items.map(\.relativeName)
        #expect(!names.contains { $0.hasPrefix("accounts/beta/") || $0.hasSuffix("settings.json") })
        #expect(names.contains("accounts/alpha/sessions/local_s1.json"))
    }

    @Test func theHistoryOfEveryAccountIsCopied() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let fm = FileManager.default
        for (folder, name) in [(cli.main, "main"), (cli.copy, "copy")] {
            try fm.createDirectory(at: folder.appendingPathComponent("projects/p"), withIntermediateDirectories: true)
            try Data("talk".utf8).write(to: folder.appendingPathComponent("projects/p/\(name).jsonl"))
        }
        try fm.createDirectory(at: box.snapshotsFolder, withIntermediateDirectories: true)
        try fm.createDirectory(at: box.transcriptsFolder, withIntermediateDirectories: true)
        let model = BackupsModel(dependencies: box.backupDependencies())
        await model.load()
        await model.setDestination(box.snapshotsFolder)
        await model.setTranscriptsDestination(box.transcriptsFolder)
        model.transcriptsEnabled = true
        await model.prepareBackup()
        #expect(model.pendingBackup?.transcripts?.newCount == 2)
        await model.startBackup()
        #expect(model.errors.isEmpty)
        #expect(fm.fileExists(atPath: box.transcriptsFolder.appendingPathComponent("projects/p/main.jsonl").path))
        #expect(fm.fileExists(atPath: box.transcriptsFolder.appendingPathComponent("accounts/beta/projects/p/copy.jsonl").path))
    }

    @Test func nothingChosenCannotBeBackedUp() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try FileManager.default.createDirectory(at: box.snapshotsFolder, withIntermediateDirectories: true)
        let model = BackupsModel(dependencies: box.backupDependencies())
        await model.load()
        await model.setDestination(box.snapshotsFolder)
        for kind in BackupKind.allCases { model.set(kind, included: false) }
        #expect(!model.hasSomethingToBackUp)
        await model.prepareBackup()
        #expect(model.pendingBackup == nil)
        model.set(.sessions, included: true)
        #expect(model.hasSomethingToBackUp)
        for account in model.accounts { model.setAccount(account.id, included: false) }
        #expect(!model.hasSomethingToBackUp)
    }

    @Test func backupViewModelReportsAge() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        let model = BackupsModel(dependencies: box.backupDependencies(chosen: box.snapshotsFolder))
        await model.load()
        #expect(model.lastBackup == nil)
        #expect(model.lastBackedUpText == "Never")
        #expect(model.backupIsOld)

        try box.makeSnapshot(daysAgo: 9)
        await model.chooseDestination()
        #expect(model.destination?.path == box.snapshotsFolder.path)
        #expect(model.lastBackedUpText == "9 days ago")
        #expect(model.backupIsOld)

        try box.makeSnapshot(daysAgo: 3)
        await model.load()
        #expect(model.lastBackedUpText == "3 days ago")
        #expect(model.backupIsOld == false)
        #expect(model.snapshots.count == 2)
        #expect(model.snapshots.first?.sessionCount == 1)

        try box.makeSnapshot(daysAgo: 2.0 / 24)
        await model.load()
        #expect(model.lastBackedUpText == "2 hours ago")
        try box.makeSnapshot(daysAgo: 0)
        await model.load()
        #expect(model.lastBackedUpText == "Just now")
    }

    @Test func destinationIsRememberedInTheAppSettingsFile() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try FileManager.default.createDirectory(at: box.snapshotsFolder, withIntermediateDirectories: true)
        let first = BackupsModel(dependencies: box.backupDependencies(chosen: box.snapshotsFolder))
        await first.load()
        await first.chooseDestination()
        #expect(FileManager.default.fileExists(atPath: box.support.appendingPathComponent("app-settings.json").path))

        let second = BackupsModel(dependencies: box.backupDependencies())
        await second.load()
        #expect(second.destination?.path == box.snapshotsFolder.path)
    }

    @Test func backUpNowShowsThePlanBeforeWriting() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        try FileManager.default.createDirectory(at: box.snapshotsFolder, withIntermediateDirectories: true)
        let model = BackupsModel(dependencies: box.backupDependencies(chosen: box.snapshotsFolder))
        await model.load()
        await model.chooseDestination()

        await model.prepareBackup()
        let pending = try #require(model.pendingBackup)
        #expect(pending.snapshotFiles > 0)
        #expect(pending.transcripts == nil)
        #expect(listSnapshots(in: box.snapshotsFolder).isEmpty, "planning writes nothing")

        await model.startBackup()
        #expect(model.pendingBackup == nil)
        #expect(listSnapshots(in: box.snapshotsFolder).count == 1)
        #expect(model.snapshots.count == 1)
        #expect(model.lastBackedUpText == "Just now")
        #expect(model.isBusy == false)
    }

    @Test func transcriptsBackupCanBeCancelled() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        for name in ["a", "b", "c"] {
            try Data("{}\n".utf8).write(to: cli.main.appendingPathComponent("projects/p/\(name).jsonl"))
        }
        let fm = FileManager.default
        try fm.createDirectory(at: box.snapshotsFolder, withIntermediateDirectories: true)
        try fm.createDirectory(at: box.transcriptsFolder, withIntermediateDirectories: true)
        let model = BackupsModel(dependencies: box.backupDependencies(chosen: box.snapshotsFolder))
        await model.load()
        await model.chooseDestination()
        await model.setTranscriptsDestination(box.transcriptsFolder)
        model.transcriptsEnabled = true

        await model.prepareBackup()
        let summary = try #require(model.pendingBackup?.transcripts)
        #expect(summary.newCount == 3)
        #expect(!fm.fileExists(atPath: box.transcriptsFolder.appendingPathComponent("projects").path))

        let gate = DispatchSemaphore(value: 0)
        let once = OnceFlag()
        model.beforeTranscriptCheck = { if once.first() { gate.wait() } }
        let running = Task { await model.startBackup() }
        try await waitUntil("transcripts started") { model.phase == .copyingTranscripts && once.wasUsed }
        model.cancelBackup()
        gate.signal()
        await running.value

        #expect(model.message?.contains("Cancelled") == true)
        #expect(model.isBusy == false)
        let copied = (try? fm.contentsOfDirectory(atPath: box.transcriptsFolder.appendingPathComponent("projects/p").path)) ?? []
        #expect(copied.count < 3)
    }

    @Test func restoreShowsPreviewFirstAndIsBlockedWhileRunning() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let record = try box.addSession("s1", to: box.betaSessions, activity: 1_000)
        try box.makeSnapshot(daysAgo: 1)
        try box.addSession("s1", to: box.betaSessions, activity: 2_000)
        let changed = try Data(contentsOf: record)

        let lister = ProbeLister()
        let model = BackupsModel(dependencies: box.backupDependencies(lister: lister, chosen: box.snapshotsFolder))
        await model.load()
        await model.chooseDestination()
        let row = try #require(model.snapshots.first)

        await model.previewRestore(row)
        let preview = try #require(model.restorePreview)
        #expect(preview.replaces == [record.path])
        #expect(preview.canRestore)
        #expect(try Data(contentsOf: record) == changed, "the preview writes nothing")

        // Running when previewed: Restore is off and confirming does nothing.
        lister.set([box.processLine(for: box.beta)])
        await model.previewRestore(row)
        #expect(model.restorePreview?.canRestore == false)
        #expect(model.restorePreview?.blocked.contains { $0.reason == "copy is running" } == true)
        await model.confirmRestore()
        #expect(try Data(contentsOf: record) == changed)

        // Closed when previewed, opened before the click: checked again, nothing written.
        lister.set(["1 /usr/sbin/cfprefsd"])
        await model.previewRestore(row)
        #expect(model.restorePreview?.canRestore == true)
        lister.set([box.processLine(for: box.beta)])
        await model.confirmRestore()
        #expect(try Data(contentsOf: record) == changed)
        #expect(model.message?.contains("running") == true)

        lister.set(["1 /usr/sbin/cfprefsd"])
        await model.previewRestore(row)
        await model.confirmRestore()
        #expect(try Data(contentsOf: record) != changed)
        #expect(model.restorePreview == nil)
        #expect(model.message?.contains("1 restored") == true)
        let stamps = try FileManager.default.contentsOfDirectory(atPath: box.backups.path)
        #expect(stamps.count == 1, "one backup session for the whole restore")
    }

    @Test func staleRestorePreviewIsDiscarded() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.betaSessions)
        try box.makeSnapshot(daysAgo: 2)
        try box.makeSnapshot(daysAgo: 1)
        // A changed record, so planning a restore asks whether Beta runs.
        try box.addSession("s1", to: box.betaSessions, activity: 5_000)
        let lister = GatedLister()
        let model = BackupsModel(dependencies: box.backupDependencies(lister: lister, chosen: box.snapshotsFolder))
        await model.load()
        await model.chooseDestination()
        #expect(model.snapshots.count == 2)
        let newer = model.snapshots[0]
        let older = model.snapshots[1]

        lister.holdNextCall()
        let slow = Task { await model.previewRestore(older) }
        try await waitUntil("first preview is reading processes") { lister.callCount == 1 }
        await model.previewRestore(newer)
        #expect(model.restorePreview?.stamp == newer.stamp)
        lister.release()
        await slow.value
        #expect(model.restorePreview?.stamp == newer.stamp)
    }
}
