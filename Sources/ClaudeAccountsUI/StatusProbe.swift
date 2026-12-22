import Foundation
import ClaudeAccountsCore

/// The disk and process work behind a refresh. Every function here reads only and is meant to run off the main actor.
enum StatusProbe {
    struct LoadResult: Sendable {
        var accounts: [AccountCopy]
        var state: LoadState
        /// The accounts come from the old `copies.json`, read in memory only: there is no `config.json` yet.
        var legacyOnly: Bool
    }

    struct RunningResult: Sendable {
        var running: [String: Bool]
        /// False when the process list could not be read (every copy then counts as running).
        var verified: Bool
    }

    struct FullResult: Sendable {
        var load: LoadResult
        var status: [String: AccountStatus]
        var reports: [String: GuardReport]
        var sharing: [String: AccountSharing]
    }

    /// Reads `config.json`. Without one, shows the old scripts' `copies.json` (in memory only, `legacyOnly`) when
    /// there is one. Never writes: the import is an explicit step (`AppModel.previewLegacyImport`), because a
    /// config written here would skip what `import-legacy` does (engine path, launchers) and could come back after
    /// that import was undone.
    static func loadAccountList(_ context: RunnerContext) -> LoadResult {
        let fm = FileManager.default
        var legacyOnly = false
        if !fm.fileExists(atPath: context.configURL.path) {
            guard let legacy = context.legacyCopies, fm.fileExists(atPath: legacy.path) else {
                return LoadResult(accounts: [], state: .empty, legacyOnly: false)
            }
            legacyOnly = true
        }
        do {
            var accounts: [AccountCopy]
            if legacyOnly, let legacy = context.legacyCopies {
                accounts = try importLegacyCopies(from: legacy, home: context.home).accounts
            } else {
                accounts = try loadAccounts(context)
            }
            // `loadAccounts` expands data folders with the context's home; do the same for session folders so
            // nothing later falls back to the process's own home.
            for index in accounts.indices {
                accounts[index].dataDir = Paths.expandTilde(accounts[index].dataDir, home: context.home)
                if let sessions = accounts[index].sessionsDir {
                    accounts[index].sessionsDir = Paths.expandTilde(sessions, home: context.home)
                }
            }
            return LoadResult(accounts: accounts, state: accounts.isEmpty ? .empty : .ready, legacyOnly: legacyOnly)
        } catch {
            let path = legacyOnly ? (context.legacyCopies?.path ?? "copies.json") : context.configURL.path
            return LoadResult(
                accounts: [],
                state: .failed("Could not read \(path): \(error.localizedDescription)"),
                legacyOnly: false
            )
        }
    }

    /// Loads the list, then checks every account: running state, guard, sessions waiting in other copies,
    /// last backup that touched it.
    static func full(_ context: RunnerContext) -> FullResult {
        let load = loadAccountList(context)
        let accounts = load.accounts
        // One process listing for the whole pass, so every account is judged against the same moment.
        let listing = SnapshotLister(context.lister)
        let running = RunningCopies(lister: listing)
        var reports: [String: GuardReport] = [:]
        for copy in accounts {
            reports[copy.id] = checkCompatibility(copy: copy, claudeAppPlist: context.claudeAppPlist)
        }
        let syncs = lastSyncDates(for: accounts, backupsRoot: context.backupsRoot, home: context.home)
        var status: [String: AccountStatus] = [:]
        for copy in accounts {
            let waiting = waitingConversations(for: copy, among: accounts, context: context, running: running)
            status[copy.id] = AccountStatus(
                desktopRunning: running.isRunning(copy),
                guardOK: reports[copy.id]?.ok ?? false,
                staleWarning: !waiting.isEmpty,
                lastSync: syncs[copy.id],
                runningUnverified: !listing.isAvailable,
                waiting: waiting
            )
        }
        let main = accounts.first(where: \.isDefault)
        var sharing: [String: AccountSharing] = [:]
        if let main {
            let normalizedMain = ShareModel.normalized(main, home: context.home, isMain: true)
            for copy in accounts where !copy.isDefault {
                sharing[copy.id] = AccountSharing.read(copy: ShareModel.normalized(copy, home: context.home), main: normalizedMain)
            }
        }
        return FullResult(load: load, status: status, reports: reports, sharing: sharing)
    }

    /// Only the running state of each account, for the frequent refresh.
    static func runningState(of accounts: [AccountCopy], lister: any ProcessLister) -> RunningResult {
        let listing = SnapshotLister(lister)
        let running = RunningCopies(lister: listing)
        var result: [String: Bool] = [:]
        for copy in accounts { result[copy.id] = running.isRunning(copy) }
        return RunningResult(running: result, verified: listing.isAvailable)
    }

    /// The conversations a sync would bring into `destination`: sessions another copy has that it lacks (added) and
    /// newer conversations it would point `destination` at (continued). A plan that finds nothing (not signed in,
    /// unreadable) gives none. Newest first.
    static func waitingConversations(
        for destination: AccountCopy,
        among accounts: [AccountCopy],
        context: RunnerContext,
        running: RunningCopies
    ) -> [WaitingConversation] {
        var found: [WaitingConversation] = []
        for source in accounts where source.id != destination.id {
            let plan = planSessionSync(from: source, to: destination, ctx: context.eligibility, running: running)
            for (records, continued) in [(plan.adds, false), (plan.refreshes, true)] {
                for record in records {
                    found.append(WaitingConversation(
                        id: "\(source.id):\(record.fileName)",
                        title: (record.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? "Untitled conversation" : (record.title ?? ""),
                        project: record.cwd.isEmpty ? "" : URL(fileURLWithPath: record.cwd).lastPathComponent,
                        date: record.lastActivityAt > 0 ? Date(timeIntervalSince1970: TimeInterval(record.lastActivityAt) / 1000) : nil,
                        isContinued: continued,
                        sourceLabel: source.label
                    ))
                }
            }
        }
        return found.sorted { ($0.date ?? .distantPast, $0.id) > ($1.date ?? .distantPast, $1.id) }
    }

    /// One readable backup folder.
    struct BackupEntry: Sendable {
        var stamp: String
        var date: Date
        var manifest: BackupManifest
    }

    /// Every backup folder under `backupsRoot` with a readable manifest and a parsable stamp.
    static func backupEntries(backupsRoot: URL) -> [BackupEntry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: backupsRoot.path)) ?? []
        let decoder = JSONDecoder()
        return names.filter { !$0.hasPrefix(".") }.compactMap { name in
            let manifestURL = backupsRoot.appendingPathComponent(name, isDirectory: true)
                .appendingPathComponent("manifest.json")
            guard
                let data = try? Data(contentsOf: manifestURL),
                let manifest = try? decoder.decode(BackupManifest.self, from: data),
                let date = stampDate(manifest.stamp) ?? stampDate(name)
            else { return nil }
            return BackupEntry(stamp: name, date: date, manifest: manifest)
        }
    }

    /// The folders that belong to `copy`: its data folder, and its sessions folder when set elsewhere.
    static func roots(of copy: AccountCopy, home: URL) -> [String] {
        var roots = [standardized(copy.dataDir)]
        if let sessions = copy.sessionsDir, !sessions.isEmpty {
            roots.append(standardized(Paths.expandTilde(sessions, home: home)))
        }
        return roots.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
    }

    /// True when the backup changed something inside `roots`.
    static func touches(_ manifest: BackupManifest, roots: [String]) -> Bool {
        let touched = (manifest.added + manifest.refreshed.map(\.path)).map(standardized)
        return touched.contains { path in roots.contains { path.hasPrefix($0) } }
    }

    /// For each account, the time of the newest backup whose manifest names a file inside the account's data
    /// folder (or its sessions folder when that is set elsewhere). Folders without a readable manifest or a
    /// parsable stamp are ignored.
    static func lastSyncDates(for accounts: [AccountCopy], backupsRoot: URL, home: URL) -> [String: Date] {
        let entries = backupEntries(backupsRoot: backupsRoot)
        var result: [String: Date] = [:]
        for copy in accounts {
            let roots = roots(of: copy, home: home)
            for entry in entries where touches(entry.manifest, roots: roots) {
                if let existing = result[copy.id], existing >= entry.date { continue }
                result[copy.id] = entry.date
            }
        }
        return result
    }

    /// `yyyyMMdd-HHmmss`, the start of every backup stamp, in local time like the stamps are written.
    private static let stampStrategy = Date.ParseStrategy(
        format: "\(year: .padded(4))\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .current
    )

    /// Parses the `yyyyMMdd-HHmmss` start of a backup stamp.
    static func stampDate(_ stamp: String) -> Date? {
        guard stamp.count >= 15 else { return nil }
        return try? Date(String(stamp.prefix(15)), strategy: stampStrategy)
    }

    private static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}

/// Reads the process list once and answers every later call from that copy; fails (closed) like the
/// underlying lister when the first read failed.
struct SnapshotLister: ProcessLister {
    struct Unavailable: Error {}
    private let captured: [String]?

    init(_ lister: any ProcessLister) {
        captured = try? lister.lines()
    }

    /// The listing could be read.
    var isAvailable: Bool { captured != nil }

    func lines() throws -> [String] {
        guard let captured else { throw Unavailable() }
        return captured
    }
}
