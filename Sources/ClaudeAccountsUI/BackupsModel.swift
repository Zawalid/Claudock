import Foundation
import Observation
import ClaudeAccountsCore

/// One snapshot in the list.
public struct SnapshotRow: Equatable, Sendable, Identifiable {
    public var stamp: String
    public var createdAt: Date
    /// Session index records it holds, across accounts.
    public var sessionCount: Int
    public var fileCount: Int
    public var totalBytes: Int64
    public var skippedCount: Int
    public var folder: URL
    /// Bytes per kind of content: Conversations, Skills and agents, Instructions, Settings, Sidebar folders.
    public var areaBytes: [String: Int64]
    public var areaFiles: [String: Int]

    public var id: String { stamp }

    /// Which kind of content a backed up file is, from the name it has inside the snapshot.
    static func area(of name: String) -> String {
        if name.contains("/sessions/") { return "Conversations" }
        if name.contains("/skills") || name.contains("/agents") || name.contains("/commands") { return "Skills and agents" }
        if name.hasSuffix("CLAUDE.md") { return "Instructions" }
        if name.contains("/desktop-config/") { return "Sidebar folders" }
        return "Settings"
    }

    init(_ manifest: SnapshotManifest, folder: URL) {
        stamp = manifest.stamp
        createdAt = manifest.createdAt
        sessionCount = manifest.items.filter { $0.relativeName.contains("/sessions/") }.count
        fileCount = manifest.items.count
        totalBytes = manifest.totalBytes
        skippedCount = manifest.skipped.count
        self.folder = folder
        var bytes: [String: Int64] = [:]
        var files: [String: Int] = [:]
        for item in manifest.items {
            let area = Self.area(of: item.relativeName)
            bytes[area, default: 0] += item.size
            files[area, default: 0] += 1
        }
        areaBytes = bytes
        areaFiles = files
    }
}

/// An account as the backup choices show it.
public struct BackupAccount: Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    /// Where its conversation text is, in words.
    public var history: String
}

extension BackupKind {
    public var title: String {
        switch self {
        case .sessions: "Conversation list"
        case .sidebar: "Sidebar folders and pins"
        case .library: "Skills, agents and commands"
        case .instructions: "Instructions (CLAUDE.md)"
        case .settings: "Settings"
        }
    }
}

/// What a transcripts copy would do, from the engine's plan.
public struct TranscriptSummary: Equatable, Sendable {
    public var newCount: Int
    public var changedCount: Int
    public var unchangedCount: Int
    public var totalBytes: Int64
    public var warnings: [String]
}

/// What "Back up now" would do, shown before it starts.
public struct BackupPlanSummary: Equatable, Sendable {
    public var destination: URL
    /// What the snapshot and the history copy were planned with.
    var choice: BackupChoice
    /// The chosen accounts and kinds, in words.
    public var accounts: [String]
    public var kinds: [String]
    /// Files the snapshot would hold.
    public var snapshotFiles: Int
    public var transcriptsDestination: URL?
    public var transcripts: TranscriptSummary?
    /// Why the transcripts copy cannot run (a missing folder, not enough space, ...). The snapshot still can.
    public var transcriptsProblem: String?
    var historyPlan: HistoryPlan?
}

/// What restoring a snapshot would do, shown before it runs.
public struct RestorePreview: Equatable, Sendable {
    public struct Blocked: Equatable, Sendable {
        public var path: String
        public var reason: String
    }

    public var stamp: String
    public var createdAt: Date
    public var adds: [String]
    public var replaces: [String]
    public var unchanged: Int
    public var blocked: [Blocked]
    public var bytesToWrite: Int64
    /// The accounts whose files this restore would add or replace.
    public var accountIds: [String]
    /// The app's own list of accounts is replaced: accounts added since the backup leave the list, their folders stay.
    public var replacesAccountList: Bool
    var manifest: SnapshotManifest

    /// A copy whose files the restore would write is running (or its state cannot be read).
    public var runningBlocked: Bool { blocked.contains { $0.reason == Self.runningReason } }
    public var hasWork: Bool { !adds.isEmpty || !replaces.isEmpty }
    /// Restore is offered only with something to write and no affected copy running.
    public var canRestore: Bool { hasWork && !runningBlocked }

    static let runningReason = "copy is running"

    init(_ plan: RestorePlan, manifest: SnapshotManifest) {
        stamp = plan.stamp
        createdAt = manifest.createdAt
        adds = plan.adds.map(\.destination.path)
        replaces = plan.replaces.map(\.destination.path)
        unchanged = plan.unchanged.count
        blocked = plan.blocked.map { change in
            if case .blocked(let reason) = change.action { return Blocked(path: change.destination.path, reason: reason) }
            return Blocked(path: change.destination.path, reason: "")
        }
        bytesToWrite = plan.bytesToWrite
        var seen = Set<String>()
        accountIds = (plan.adds + plan.replaces).compactMap { $0.account?.id }.filter { seen.insert($0).inserted }
        replacesAccountList = plan.replaces.contains { $0.entry.relativeName == "app/config.json" }
        self.manifest = manifest
    }
}

/// The Backups view: Back up now (snapshot, optional transcripts), the snapshots list, Restore with a preview,
/// and how long ago the last backup ran.
///
/// One operation at a time (`isBusy`). Engine work runs off the main actor; a result is applied only while it is
/// still the latest of its kind (generation counters). Destinations live in the app's own settings file.
@MainActor
@Observable
public final class BackupsModel {
    public enum Phase: Equatable, Sendable {
        case idle
        case planning
        case snapshotting
        case copyingTranscripts
        case restoring
    }

    public private(set) var destination: URL?
    public private(set) var transcriptsDestination: URL?
    public var transcriptsEnabled = false {
        didSet {
            guard !applyingSettings, transcriptsEnabled != oldValue else { return }
            settings.transcriptsEnabled = transcriptsEnabled
            saveSettings()
            pendingBackup = nil
        }
    }

    /// Back up once a day while the app is open, then keep only the newest few snapshots.
    public var automaticEnabled = false {
        didSet {
            guard !applyingSettings, automaticEnabled != oldValue else { return }
            settings.automaticBackups = automaticEnabled
            saveSettings()
            automaticChanged?(automaticEnabled)
            if !automaticEnabled { automaticStatus = nil }
        }
    }
    /// How many snapshots an automatic backup leaves.
    public private(set) var keepCount = BackupsModel.defaultKeepCount
    /// What the last automatic backup did, or why it did not run.
    public private(set) var automaticStatus: String?
    public static let defaultKeepCount = 14
    public static let keepChoices = [7, 14, 30, 60]
    /// An automatic backup runs when the newest snapshot is older than this.
    public static let automaticInterval: TimeInterval = 86_400
    /// After an automatic backup was tried, the next try waits this long.
    public static let retryInterval: TimeInterval = 3_600

    /// What backups leave out, as chosen on the Backups page.
    public private(set) var choice = BackupChoice.everything
    /// Every account, for the choices.
    public private(set) var accounts: [BackupAccount] = []

    public private(set) var snapshots: [SnapshotRow] = []
    public private(set) var lastBackup: Date?
    public private(set) var phase: Phase = .idle
    public private(set) var pendingBackup: BackupPlanSummary?
    /// Bytes done and total of the transcripts copy.
    public private(set) var progress: (done: Int64, total: Int64)?
    /// The outcome of the last backup or restore.
    public private(set) var message: String?
    public private(set) var errors: [String] = []
    public private(set) var restorePreview: RestorePreview?
    /// The snapshot whose restore preview is being worked out.
    public private(set) var previewingStamp: String?
    /// The list has been read at least once.
    public private(set) var hasLoaded = false
    /// Why the backups in the chosen folder cannot be listed, so an unplugged drive does not look like "no backups".
    public private(set) var destinationProblem: String?

    /// Testing hook: called before each transcripts cancellation check, off the main actor.
    @ObservationIgnored var beforeTranscriptCheck: (@Sendable () -> Void)?
    @ObservationIgnored public var afterChange: (@MainActor () async -> Void)?
    /// Told when automatic backups are turned on or off, or read from the settings.
    @ObservationIgnored public var automaticChanged: (@MainActor (Bool) -> Void)?
    /// Told, with the reason, when an automatic backup ran and failed.
    @ObservationIgnored public var automaticFailed: (@MainActor (String) async -> Void)?
    @ObservationIgnored private var lastAutomaticAttempt: Date?

    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private var settings = AppSettings()
    @ObservationIgnored private var applyingSettings = false
    @ObservationIgnored private var listGeneration = 0
    @ObservationIgnored private var previewGeneration = 0
    @ObservationIgnored private var cancelFlag = CancelFlag()

    public init(dependencies: AppDependencies) {
        self.dependencies = dependencies
    }

    public var isBusy: Bool { phase != .idle }

    // MARK: Age

    /// "Never", "Just now", "5 minutes ago", "3 hours ago", "2 days ago".
    public var lastBackedUpText: String {
        guard let lastBackup else { return "Never" }
        let seconds = max(0, dependencies.now().timeIntervalSince(lastBackup))
        if seconds < 60 { return "Just now" }
        if seconds < 3_600 { return counted(Int(seconds / 60), "minute") + " ago" }
        if seconds < 86_400 { return counted(Int(seconds / 3_600), "hour") + " ago" }
        return counted(Int(seconds / 86_400), "day") + " ago"
    }

    /// No backup, or the last one is more than 7 days old.
    public var backupIsOld: Bool {
        guard let lastBackup else { return true }
        return dependencies.now().timeIntervalSince(lastBackup) > 7 * 86_400
    }

    // MARK: Loading

    /// Reads the settings and the snapshots in the destination.
    public func load() async {
        listGeneration += 1
        let current = listGeneration
        let url = dependencies.settingsURL
        let read = await Self.read(settingsURL: url)
        let found = await Self.accounts(context: dependencies.context)
        guard current == listGeneration else { return }
        applySettings(read.settings)
        accounts = found
        await reloadList(generation: current)
    }

    private func reloadList(generation current: Int) async {
        let rows = await Self.list(destination)
        let problem = await Self.problem(of: destination)
        guard current == listGeneration else { return }
        snapshots = rows
        destinationProblem = problem
        // A copy of the history alone is not a backup: only a snapshot counts.
        lastBackup = rows.first?.createdAt
        hasLoaded = true
    }

    struct SettingsRead: Sendable {
        var settings: AppSettings
    }

    @concurrent
    nonisolated static func read(settingsURL: URL) async -> SettingsRead {
        SettingsRead(settings: AppSettings.load(from: settingsURL))
    }

    @concurrent
    nonisolated static func accounts(context: RunnerContext) async -> [BackupAccount] {
        guard let accounts = try? loadAccounts(context) else { return [] }
        let folders = historyFolders(accounts: accounts, home: context.home)
        let labels = Dictionary(accounts.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        return accounts.map { account in
            let history: String
            if let folder = folders.first(where: { $0.accountIds.contains(account.id) }) {
                let others = folder.accountIds.filter { $0 != account.id }.compactMap { labels[$0] }
                if !FileManager.default.fileExists(atPath: folder.source.path) {
                    history = "No conversation text yet."
                } else if others.isEmpty {
                    history = "Keeps its own conversation text."
                } else {
                    history = "Shares its conversation text with \(others.formatted(.list(type: .and)))."
                }
            } else {
                history = "No conversation text of its own."
            }
            return BackupAccount(id: account.id, label: account.label, history: history)
        }
    }

    @concurrent
    nonisolated static func list(_ destination: URL?) async -> [SnapshotRow] {
        guard let destination else { return [] }
        return listSnapshots(in: destination).compactMap { manifest in
            manifest.folder.map { SnapshotRow(manifest, folder: $0) }
        }
    }

    @concurrent
    nonisolated static func problem(of destination: URL?) async -> String? {
        guard let destination else { return nil }
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: destination.path)
            return nil
        } catch {
            return "The backup folder cannot be read, so its backups are not listed. If it is on a drive, connect it. \(error.localizedDescription)"
        }
    }

    private func applySettings(_ read: AppSettings) {
        settings = read
        applyingSettings = true
        destination = read.snapshotDestination.map { URL(fileURLWithPath: $0, isDirectory: true) }
        transcriptsDestination = read.transcriptsDestination.map { URL(fileURLWithPath: $0, isDirectory: true) }
        transcriptsEnabled = read.transcriptsEnabled
        choice = BackupChoice(
            excludedKinds: Set((read.backupLeavesOutKinds ?? []).compactMap(BackupKind.init(rawValue:))),
            excludedAccounts: Set(read.backupLeavesOutAccounts ?? [])
        )
        automaticEnabled = read.automaticBackups ?? false
        keepCount = max(minimumKeptSnapshots, read.keepBackups ?? Self.defaultKeepCount)
        applyingSettings = false
        automaticChanged?(automaticEnabled)
    }

    public func setKeepCount(_ count: Int) {
        let value = max(minimumKeptSnapshots, count)
        guard value != keepCount else { return }
        keepCount = value
        settings.keepBackups = value
        saveSettings()
    }

    private func saveSettings() {
        do {
            try settings.save(to: dependencies.settingsURL)
        } catch {
            errors = ["The backup settings could not be saved: \(error.localizedDescription)"]
        }
    }

    // MARK: What to back up

    /// False when the choices leave nothing to take: no account, or neither a kind nor the history.
    public var hasSomethingToBackUp: Bool {
        let anyAccount = accounts.isEmpty || accounts.contains { choice.includes(account: $0.id) }
        return anyAccount && (transcriptsEnabled || BackupKind.allCases.contains { choice.includes($0) })
    }

    public func set(_ kind: BackupKind, included: Bool) {
        guard !isBusy else { return }
        if included { choice.excludedKinds.remove(kind) } else { choice.excludedKinds.insert(kind) }
        saveChoice()
    }

    public func setAccount(_ id: String, included: Bool) {
        guard !isBusy else { return }
        if included { choice.excludedAccounts.remove(id) } else { choice.excludedAccounts.insert(id) }
        saveChoice()
    }

    private func saveChoice() {
        settings.backupLeavesOutKinds = choice.excludedKinds.isEmpty ? nil : choice.excludedKinds.map(\.rawValue).sorted()
        settings.backupLeavesOutAccounts = choice.excludedAccounts.isEmpty ? nil : choice.excludedAccounts.sorted()
        saveSettings()
        pendingBackup = nil
    }

    // MARK: Destinations

    public func chooseDestination() async {
        guard !isBusy else { return }
        guard let url = await dependencies.chooseFolder("Choose the folder that holds the snapshots.", destination) else { return }
        await setDestination(url)
    }

    public func chooseTranscriptsDestination() async {
        guard !isBusy else { return }
        guard let url = await dependencies.chooseFolder(
            "Choose the folder (or drive) the transcripts are copied to.", transcriptsDestination
        ) else { return }
        await setTranscriptsDestination(url)
    }

    public func setDestination(_ url: URL) async {
        guard !isBusy else { return }
        settings.snapshotDestination = url.path
        saveSettings()
        destination = url
        pendingBackup = nil
        restorePreview = nil
        listGeneration += 1
        await reloadList(generation: listGeneration)
    }

    public func setTranscriptsDestination(_ url: URL) async {
        guard !isBusy else { return }
        settings.transcriptsDestination = url.path
        saveSettings()
        transcriptsDestination = url
        pendingBackup = nil
    }

    // MARK: Back up now

    /// Works out what a backup would write and shows it. Writes nothing.
    public func prepareBackup() async {
        guard !isBusy, let destination, hasSomethingToBackUp else { return }
        phase = .planning
        message = nil
        errors = []
        let transcripts = transcriptsEnabled ? transcriptsDestination : nil
        let missingFolder = transcriptsEnabled && transcriptsDestination == nil
        var result = await Self.plan(destination: destination, transcripts: transcripts, choice: choice, context: dependencies.context)
        if missingFolder, case .success(var summary) = result {
            summary.transcriptsProblem = Self.noTextFolderProblem
            result = .success(summary)
        }
        phase = .idle
        switch result {
        case .success(let summary): pendingBackup = summary
        case .failure(let error): errors = [error.message]
        }
    }

    struct Failure: Error, Sendable {
        var message: String
    }

    @concurrent
    nonisolated static func plan(
        destination: URL, transcripts: URL?, choice: BackupChoice, context: RunnerContext
    ) async -> Result<BackupPlanSummary, Failure> {
        do {
            let accounts = try loadAccounts(context)
            let items = snapshotItems(for: accounts, supportDir: context.supportDir, home: context.home, choice: choice)
            var summary = BackupPlanSummary(
                destination: destination, choice: choice,
                accounts: accounts.filter { choice.includes(account: $0.id) }.map(\.label),
                kinds: BackupKind.allCases.filter { choice.includes($0) }.map(\.title),
                snapshotFiles: items.count, transcriptsDestination: transcripts
            )
            if let transcripts {
                do {
                    let plan = try planHistoryBackup(accounts: accounts, choice: choice, destination: transcripts, home: context.home)
                    summary.historyPlan = plan
                    summary.transcripts = TranscriptSummary(
                        newCount: plan.newCount, changedCount: plan.changedCount, unchangedCount: plan.unchangedCount,
                        totalBytes: plan.totalBytes, warnings: plan.warnings
                    )
                } catch {
                    summary.transcriptsProblem = error.localizedDescription
                }
            }
            return .success(summary)
        } catch {
            return .failure(Failure(message: error.localizedDescription))
        }
    }

    public func dismissPendingBackup() {
        guard !isBusy else { return }
        pendingBackup = nil
    }

    /// Runs the shown plan: the snapshot, then the transcripts copy when it was planned.
    public func startBackup() async {
        guard !isBusy, pendingBackup != nil else { return }
        guard let pending = pendingBackup else { return }
        let refused = await dependencies.writeGate.perform("Backing up") { _ = await runBackup(pending) }
        if let refused { errors = [refused] }
    }

    /// True while any write (this one or another flow's) holds the app's write gate.
    public var isWriteGateHeld: Bool { dependencies.writeGate.isHeld }

    /// Takes the snapshot and, when planned, copies the conversation text. True when the snapshot was saved.
    @discardableResult
    private func runBackup(_ pending: BackupPlanSummary) async -> Bool {
        let context = dependencies.context
        let now = dependencies.now()
        message = nil
        errors = []
        phase = .snapshotting
        let snapshot = await Self.snapshot(to: pending.destination, choice: pending.choice, context: context, now: now)
        var lines: [String] = []
        var saved = false
        switch snapshot {
        case .success(let manifest):
            saved = true
            lines.append("Snapshot saved: \(counted(manifest.items.count, "file")), \(ByteCountFormatter.string(fromByteCount: manifest.totalBytes, countStyle: .file)).")
            if !manifest.skipped.isEmpty { lines.append("\(counted(manifest.skipped.count, "file")) left out (see the snapshot's manifest).") }
        case .failure(let failure):
            errors.append(failure.message)
        }

        if let plan = pending.historyPlan {
            phase = .copyingTranscripts
            progress = (0, plan.totalBytes)
            let flag = CancelFlag()
            cancelFlag = flag
            let hook = beforeTranscriptCheck
            let relay: @Sendable (Int64, Int64) -> Void = { [weak self] done, total in
                Task { @MainActor in
                    guard let self, self.phase == .copyingTranscripts else { return }
                    self.progress = (done, total)
                }
            }
            let outcome = await Self.copyTranscripts(plan, progress: relay, isCancelled: {
                hook?()
                return flag.isSet
            })
            switch outcome {
            case .success(let result):
                if result.cancelled {
                    lines.append("Cancelled: \(counted(result.copied, "conversation file")) copied. Back up again to continue where it stopped.")
                } else {
                    lines.append("Conversation text: \(result.copied) copied, \(result.skippedUnchanged) unchanged, \(result.failed) failed.")
                    if result.failed == 0 {
                        settings.lastTranscriptBackup = now
                        saveSettings()
                    }
                }
                errors += result.errors
            case .failure(let failure):
                errors.append(failure.message)
            }
            progress = nil
        } else if let problem = pending.transcriptsProblem {
            errors.append("Conversation text was not copied: \(problem)")
        }

        message = lines.isEmpty ? nil : lines.joined(separator: " ")
        pendingBackup = nil
        phase = .idle
        listGeneration += 1
        await reloadList(generation: listGeneration)
        return saved
    }

    /// Asks the transcripts copy to stop after the file it is on; the partial file is removed.
    public func cancelBackup() {
        cancelFlag.set()
    }

    @concurrent
    nonisolated static func snapshot(
        to destination: URL, choice: BackupChoice, context: RunnerContext, now: Date
    ) async -> Result<SnapshotManifest, Failure> {
        do {
            let accounts = try loadAccounts(context)
            return .success(try createSnapshot(
                accounts: accounts, to: destination, supportDir: context.supportDir, home: context.home, now: now,
                choice: choice
            ))
        } catch {
            return .failure(Failure(message: error.localizedDescription))
        }
    }

    @concurrent
    nonisolated static func copyTranscripts(
        _ plan: HistoryPlan, progress: @escaping @Sendable (Int64, Int64) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> Result<TranscriptResult, Failure> {
        do {
            return .success(try runHistoryBackup(plan, progress: progress, isCancelled: isCancelled))
        } catch {
            return .failure(Failure(message: error.localizedDescription))
        }
    }

    // MARK: Automatic backups

    /// Runs a backup when automatic backups are on and the newest snapshot is a day old or more: the plan is made
    /// and taken without asking, the conversation text is copied when it is on, then the snapshots beyond the newest
    /// `keepCount` go to the Trash. Does nothing while another write holds the gate, and waits an hour after a try.
    public func runAutomaticBackupIfDue() async {
        guard hasLoaded, automaticEnabled, let destination, isIdleForAutomatic else { return }
        let now = dependencies.now()
        if let attempt = lastAutomaticAttempt, now.timeIntervalSince(attempt) < Self.retryInterval { return }
        if let last = lastBackup, now.timeIntervalSince(last) < Self.automaticInterval { return }
        // Read the folder again first: a drive may have been connected, or another backup made, since the last read.
        listGeneration += 1
        await reloadList(generation: listGeneration)
        if destinationProblem != nil {
            lastAutomaticAttempt = now
            automaticStatus = "Waiting for the backup folder. When it is connected again, the backup runs by itself."
            return
        }
        if let last = lastBackup, now.timeIntervalSince(last) < Self.automaticInterval { return }
        // The folder was read again above, which took a moment: the person may have started something since.
        guard isIdleForAutomatic else { return }
        lastAutomaticAttempt = now
        // Nothing is chosen to back up: wait an hour before looking again instead of reading the folder every minute.
        guard hasSomethingToBackUp else { return }
        var problem: AutomaticProblem?
        let refused = await dependencies.writeGate.perform("Backing up automatically") {
            problem = await runAutomatic(destination)
        }
        if refused != nil {
            // Another write holds the app (maybe another process): look again in five minutes.
            lastAutomaticAttempt = now.addingTimeInterval(300 - Self.retryInterval)
            return
        }
        if let problem {
            automaticStatus = problem.text
            await automaticFailed?(problem.text)
        }
    }

    struct AutomaticProblem {
        var text: String
    }

    /// Nothing is running or waiting for an answer: no backup, restore or write holds the app.
    private var isIdleForAutomatic: Bool {
        !isBusy && !dependencies.writeGate.isHeld && pendingBackup == nil && restorePreview == nil && textRestorePreview == nil
    }

    /// What went wrong, or nil when the snapshot was saved and nothing planned was left out.
    private func runAutomatic(_ destination: URL) async -> AutomaticProblem? {
        phase = .planning
        message = nil
        errors = []
        let transcripts = transcriptsEnabled ? transcriptsDestination : nil
        let missingFolder = transcriptsEnabled && transcriptsDestination == nil
        let result = await Self.plan(destination: destination, transcripts: transcripts, choice: choice, context: dependencies.context)
        phase = .idle
        var summary: BackupPlanSummary
        switch result {
        case .success(let planned): summary = planned
        case .failure(let failure): return AutomaticProblem(text: "The last automatic backup failed. \(failure.message)")
        }
        if missingFolder { summary.transcriptsProblem = Self.noTextFolderProblem }
        guard await runBackup(summary) else {
            return AutomaticProblem(text: "The last automatic backup failed. \(errors.first ?? "The snapshot could not be saved.")")
        }
        // The snapshot is saved; a conversation text copy that was planned but did not happen is still a problem to say.
        let textProblem = errors.first

        let pruned = await Self.prune(destination: destination, keep: keepCount, context: dependencies.context)
        errors += pruned.errors
        var text = "Backed up automatically."
        if pruned.removed > 0 {
            text += " \(counted(pruned.removed, "older backup")) moved to the Trash."
        }
        listGeneration += 1
        await reloadList(generation: listGeneration)
        if let textProblem {
            return AutomaticProblem(text: "The snapshot was saved, but not everything was copied. \(textProblem)")
        }
        automaticStatus = text
        return nil
    }

    struct PruneResult: Sendable {
        var removed = 0
        var errors: [String] = []
    }

    /// Moves the snapshots beyond the newest `keep` to the Trash. Nothing else in the folder is touched.
    @concurrent
    nonisolated static func prune(destination: URL, keep: Int, context: RunnerContext) async -> PruneResult {
        var result = PruneResult()
        for manifest in snapshotsBeyondNewest(keep, in: destination) {
            guard let folder = manifest.folder else { continue }
            do {
                try context.remover(folder)
                result.removed += 1
            } catch {
                result.errors.append("The backup \(manifest.stamp) could not be moved to the Trash: \(error.localizedDescription)")
            }
        }
        return result
    }

    static let noTextFolderProblem = "No folder is chosen for the conversation text, so it will not be copied."

    // MARK: Restore

    /// Works out what restoring `row` would do and shows it. Writes nothing.
    public func previewRestore(_ row: SnapshotRow) async {
        guard !isBusy else { return }
        previewGeneration += 1
        let current = previewGeneration
        previewingStamp = row.stamp
        message = nil
        let result = await Self.planRestore(folder: row.folder, context: dependencies.context)
        guard current == previewGeneration else { return }
        previewingStamp = nil
        switch result {
        case .success(let preview):
            restorePreview = preview
        case .failure(let failure):
            restorePreview = nil
            errors = [failure.message]
        }
    }

    public func cancelRestore() {
        guard phase != .restoring else { return }
        previewGeneration += 1
        previewingStamp = nil
        restorePreview = nil
    }

    @concurrent
    nonisolated static func planRestore(folder: URL, context: RunnerContext) async -> Result<RestorePreview, Failure> {
        do {
            let manifest = try loadSnapshot(at: folder)
            let accounts = try loadAccounts(context)
            let plan = ClaudeAccountsCore.planRestore(
                manifest, accounts: accounts, running: RunningCopies(lister: context.lister),
                supportDir: context.supportDir, home: context.home
            )
            return .success(RestorePreview(plan, manifest: manifest))
        } catch {
            return .failure(Failure(message: error.localizedDescription))
        }
    }

    /// Restores the previewed snapshot under one backup session. The plan is made again right before writing: a
    /// copy that started meanwhile, or files that changed, stop the restore and show the new preview instead.
    public func confirmRestore() async {
        guard !isBusy, let shown = restorePreview, shown.canRestore else { return }
        let refused = await dependencies.writeGate.perform("Restoring the snapshot \(shown.stamp)") { await runRestore(shown) }
        if let refused { errors = [refused] }
    }

    private func runRestore(_ shown: RestorePreview) async {
        phase = .restoring
        message = nil
        errors = []
        previewGeneration += 1
        let outcome = await Self.restore(shown, context: dependencies.context)
        phase = .idle
        switch outcome {
        case .restored(let result, let stamp):
            restorePreview = nil
            var text = "Restore done: \(result.restored) restored, \(result.failed) failed."
            if result.restored > 0, let stamp { text += " It can be undone from the backup \(stamp)." }
            message = text
            errors = result.errors
            await afterChange?()
        case .changed(let preview, let reason):
            restorePreview = preview
            message = reason
        case .failed(let failure):
            errors = [failure]
        }
    }

    enum RestoreOutcome: Sendable {
        case restored(RestoreResult, stamp: String?)
        case changed(RestorePreview?, String)
        case failed(String)
    }

    @concurrent
    nonisolated static func restore(_ shown: RestorePreview, context: RunnerContext) async -> RestoreOutcome {
        do {
            let accounts = try loadAccounts(context)
            let running = RunningCopies(lister: context.lister)
            let plan = ClaudeAccountsCore.planRestore(
                shown.manifest, accounts: accounts, running: running, supportDir: context.supportDir, home: context.home
            )
            let fresh = RestorePreview(plan, manifest: shown.manifest)
            if fresh.runningBlocked {
                return .changed(fresh, "A copy this restore writes into is running now. Quit it first; nothing was restored.")
            }
            guard fresh.adds == shown.adds, fresh.replaces == shown.replaces, fresh.blocked == shown.blocked else {
                return .changed(fresh, "The files changed since the preview. Review it again; nothing was restored.")
            }
            guard !plan.pending.isEmpty else { return .restored(RestoreResult(), stamp: nil) }
            let session = try BackupSession(root: context.backupsRoot, label: "restore")
            defer { try? session.finish() }
            let result = try applyRestore(plan, backup: session, running: running)
            return .restored(result, stamp: session.stamp)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: Restore conversation text

    public struct TextRestoreLine: Equatable, Sendable, Identifiable {
        public var label: String
        public var files: Int
        public var bytes: Int64
        public var id: String { label }
    }

    /// What bringing missing conversations back from the text backup would do.
    public struct TextRestorePreview: Equatable, Sendable {
        public var lines: [TextRestoreLine]
        public var fileCount: Int
        public var totalBytes: Int64
        /// Files of the backup the accounts already have. They are never touched.
        public var alreadyHere: Int
        public var warnings: [String]
        /// Why it cannot be done now, when it cannot.
        public var blocked: String?
        var plan: ConversationRestorePlan

        public var canRestore: Bool { fileCount > 0 && blocked == nil }
    }

    public private(set) var textRestorePreview: TextRestorePreview?

    /// There is a folder with a text backup to bring conversations back from.
    public var canRestoreText: Bool { transcriptsDestination != nil }

    /// Works out which conversations of the text backup the accounts lack. Writes nothing.
    public func previewTextRestore() async {
        guard !isBusy, let folder = transcriptsDestination else { return }
        phase = .planning
        message = nil
        errors = []
        let result = await Self.planTextRestore(folder: folder, labels: accountLabels, context: dependencies.context)
        phase = .idle
        switch result {
        case .success(let preview): textRestorePreview = preview
        case .failure(let failure): errors = [failure.message]
        }
    }

    public func cancelTextRestore() {
        guard phase != .restoring else { return }
        textRestorePreview = nil
    }

    /// Copies the missing conversations back. The plan is made again right before writing; when it differs from the
    /// one shown, nothing is copied and the new one is shown instead. A file that exists is never replaced.
    public func confirmTextRestore() async {
        guard !isBusy, let shown = textRestorePreview, shown.canRestore, let folder = transcriptsDestination else { return }
        let refused = await dependencies.writeGate.perform("Restoring conversation text") { await runTextRestore(shown, folder: folder) }
        if let refused { errors = [refused] }
    }

    private var accountLabels: [String: String] {
        Dictionary(accounts.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
    }

    private func runTextRestore(_ shown: TextRestorePreview, folder: URL) async {
        phase = .restoring
        message = nil
        errors = []
        let outcome = await Self.restoreText(shown, folder: folder, labels: accountLabels, context: dependencies.context)
        phase = .idle
        switch outcome {
        case .done(let result):
            textRestorePreview = nil
            var text = "Restored \(counted(result.restored, "conversation file")), \(ByteCountFormatter.string(fromByteCount: result.bytes, countStyle: .file))."
            if result.skippedExisting > 0 { text += " \(result.skippedExisting) appeared meanwhile and were left alone." }
            if result.failed > 0 { text += " \(result.failed) could not be copied." }
            if result.cancelled { text += " Stopped early." }
            message = text
            errors = result.errors
            await afterChange?()
        case .changed(let preview, let reason):
            textRestorePreview = preview
            message = reason
        case .failed(let reason):
            errors = [reason]
        }
    }

    enum TextRestoreOutcome: Sendable {
        case done(ConversationRestoreResult)
        case changed(TextRestorePreview, String)
        case failed(String)
    }

    @concurrent
    nonisolated static func planTextRestore(
        folder: URL, labels: [String: String], context: RunnerContext
    ) async -> Result<TextRestorePreview, Failure> {
        do {
            let accounts = try loadAccounts(context)
            let plan = planConversationRestore(accounts: accounts, from: folder, home: context.home)
            let clis = RunningCLIs(lister: context.cliLister, home: context.home)
            var blocked: String?
            var lines: [TextRestoreLine] = []
            for part in plan.parts where !part.files.isEmpty {
                let cli = part.folder.source.deletingLastPathComponent().path
                if blocked == nil, clis.isRunning(configDir: cli) {
                    blocked = "Quit the Claude Code sessions using \(cli) first (or their state cannot be read). Nothing is restored while they are open."
                }
                let names = part.folder.accountIds.compactMap { labels[$0] }
                lines.append(TextRestoreLine(
                    label: names.isEmpty ? cli : names.formatted(.list(type: .and)), files: part.files.count, bytes: part.bytes
                ))
            }
            return .success(TextRestorePreview(
                lines: lines, fileCount: plan.fileCount, totalBytes: plan.totalBytes, alreadyHere: plan.alreadyHere,
                warnings: plan.warnings, blocked: blocked, plan: plan
            ))
        } catch {
            return .failure(Failure(message: error.localizedDescription))
        }
    }

    @concurrent
    nonisolated static func restoreText(
        _ shown: TextRestorePreview, folder: URL, labels: [String: String], context: RunnerContext
    ) async -> TextRestoreOutcome {
        switch await planTextRestore(folder: folder, labels: labels, context: context) {
        case .failure(let failure):
            return .failed(failure.message)
        case .success(let fresh):
            if let blocked = fresh.blocked { return .changed(fresh, blocked) }
            guard fresh.plan == shown.plan else {
                return .changed(fresh, "The conversations changed since the preview. Review it again; nothing was restored.")
            }
            return .done(runConversationRestore(fresh.plan))
        }
    }
}
