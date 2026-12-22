import Foundation

// What a backup takes, and the conversation history of more than one account.
//
// Every account has a command line folder whose `projects` holds the text of its conversations. Accounts often
// share one (their `projects` is a link to Main's), so history is grouped by the folder it really is: each folder
// is copied once. Main's goes to `<destination>/projects`, as it always has; a folder of its own goes to
// `<destination>/accounts/<id>/projects`.

/// One kind of thing a snapshot can hold. The app's own list of accounts is always included.
public enum BackupKind: String, CaseIterable, Codable, Sendable {
    /// The session records: each conversation's title and folder.
    case sessions
    /// The desktop config: sidebar folders and pins.
    case sidebar
    /// Skills, agents and commands.
    case library
    /// `CLAUDE.md`.
    case instructions
    /// The command line `settings.json`.
    case settings
}

/// What to back up. It holds what is LEFT OUT, so a new account or a new kind is backed up without asking.
///
/// Leaving an account out leaves out its own files. A file that a chosen account reaches through a link into a
/// left out account's folder is still taken, because the chosen account uses it.
public struct BackupChoice: Equatable, Sendable {
    public var excludedKinds: Set<BackupKind>
    public var excludedAccounts: Set<String>

    public init(excludedKinds: Set<BackupKind> = [], excludedAccounts: Set<String> = []) {
        self.excludedKinds = excludedKinds
        self.excludedAccounts = excludedAccounts
    }

    public static let everything = BackupChoice()

    public func includes(_ kind: BackupKind) -> Bool { !excludedKinds.contains(kind) }
    public func includes(account id: String) -> Bool { !excludedAccounts.contains(id) }
}

/// One folder of conversation text and the accounts that write to it.
public struct HistoryFolder: Equatable, Sendable {
    /// In the order of the config, Main first when it is one of them.
    public var accountIds: [String]
    /// `<cli folder>/projects`, as configured.
    public var source: URL
    /// Where below the destination its `projects` goes. Empty for Main's.
    public var subfolder: [String]

    public init(accountIds: [String], source: URL, subfolder: [String]) {
        self.accountIds = accountIds
        self.source = source
        self.subfolder = subfolder
    }
}

/// The history folders of `accounts`, each real folder once. Main's command line folder is `~/.claude` when the
/// config names none; another account without one has no history of its own. Folders that do not exist yet are
/// listed too.
public func historyFolders(accounts: [AccountCopy], home: URL = Paths.home) -> [HistoryFolder] {
    let main = accounts.first(where: \.isDefault)
    let ordered = accounts.filter { $0.id == main?.id } + accounts.filter { $0.id != main?.id }
    var folders: [HistoryFolder] = []
    var indexByPath: [String: Int] = [:]
    var usedNames = Set<String>()
    for copy in ordered {
        let cli: URL
        if let dir = copy.cliConfigDir, !dir.isEmpty {
            cli = URL(fileURLWithPath: Paths.expandTilde(dir, home: home), isDirectory: true)
        } else if copy.id == main?.id {
            cli = home.appendingPathComponent(".claude", isDirectory: true)
        } else {
            continue
        }
        let source = cli.appendingPathComponent("projects", isDirectory: true)
        let key = RunningCopies.normalized(resolvedPath(source.path))
        if let index = indexByPath[key] {
            folders[index].accountIds.append(copy.id)
            continue
        }
        var subfolder: [String] = []
        if copy.id != main?.id {
            var name = nameSegment(copy.id)
            var counter = 2
            while !usedNames.insert(name.lowercased()).inserted {
                name = "\(nameSegment(copy.id))-\(counter)"
                counter += 1
            }
            subfolder = ["accounts", name]
        }
        indexByPath[key] = folders.count
        folders.append(HistoryFolder(accountIds: [copy.id], source: source, subfolder: subfolder))
    }
    return folders
}

/// What `runHistoryBackup` would do. Made by `planHistoryBackup`, which writes nothing.
public struct HistoryPlan: Equatable, Sendable {
    public struct Part: Equatable, Sendable {
        public var folder: HistoryFolder
        public var plan: TranscriptPlan
    }

    public var parts: [Part]
    /// The chosen accounts' folders that hold nothing yet.
    public var missing: [HistoryFolder]

    public var totalBytes: Int64 { parts.reduce(0) { $0 + $1.plan.totalBytes } }
    public var newCount: Int { parts.reduce(0) { $0 + $1.plan.newCount } }
    public var changedCount: Int { parts.reduce(0) { $0 + $1.plan.changedCount } }
    public var unchangedCount: Int { parts.reduce(0) { $0 + $1.plan.unchangedCount } }
    public var skippedLinks: Int { parts.reduce(0) { $0 + $1.plan.skippedLinks } }
    public var skippedPartials: Int { parts.reduce(0) { $0 + $1.plan.skippedPartials } }
    public var warnings: [String] { parts.flatMap(\.plan.warnings) }
    public var isEmpty: Bool { parts.allSatisfy { $0.plan.items.isEmpty } }
}

/// Plans the history copy of every chosen account. A folder is taken when any account that writes to it is chosen.
///
/// - Throws: the errors of `planTranscriptBackup`; `.sourceMissing` when accounts are chosen and none of their
///   folders exists; `.destinationInsideSource` when the destination is inside ANY account's history, chosen or
///   not; `.notEnoughSpace` for all the folders together.
public func planHistoryBackup(
    accounts: [AccountCopy],
    choice: BackupChoice = .everything,
    destination: URL,
    home: URL = Paths.home,
    availableSpace: (URL) -> Int64? = availableCapacity
) throws -> HistoryPlan {
    let all = historyFolders(accounts: accounts, home: home)
    let chosen = all.filter { $0.accountIds.contains { choice.includes(account: $0) } }

    let resolvedDestination = RunningCopies.normalized(resolvedPath(destination.path))
    for folder in all where FileManager.default.fileExists(atPath: folder.source.path) {
        let source = RunningCopies.normalized(resolvedPath(folder.source.path))
        if isInside(resolvedDestination, directory: source, normalized: true) { throw TranscriptError.destinationInsideSource }
    }

    var parts: [HistoryPlan.Part] = []
    var missing: [HistoryFolder] = []
    for folder in chosen {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.source.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            missing.append(folder)
            continue
        }
        let plan = try planTranscriptBackup(
            source: folder.source, destination: destination, subfolder: folder.subfolder, availableSpace: { _ in nil }
        )
        parts.append(HistoryPlan.Part(folder: folder, plan: plan))
    }
    if parts.isEmpty, !chosen.isEmpty { throw TranscriptError.sourceMissing }

    let result = HistoryPlan(parts: parts, missing: missing)
    if !result.isEmpty, let available = availableSpace(destination) {
        let needed = result.totalBytes + transcriptSpaceMargin
        if available < needed { throw TranscriptError.notEnoughSpace(needed: needed, available: available) }
    }
    return result
}

/// Copies every part, one folder after the other, and adds up what was done. `progress` counts across all of them.
/// Stops at the first folder that cannot be written at all (see `runTranscriptBackup`); what was copied stays.
@discardableResult
public func runHistoryBackup(
    _ plan: HistoryPlan,
    progress: (Int64, Int64) -> Void,
    isCancelled: () -> Bool,
    options: TranscriptCopyOptions = TranscriptCopyOptions()
) throws -> TranscriptResult {
    var total = TranscriptResult()
    var before: Int64 = 0
    for part in plan.parts {
        if isCancelled() {
            total.cancelled = true
            break
        }
        let result = try runTranscriptBackup(
            part.plan, progress: { done, _ in progress(before + done, plan.totalBytes) },
            isCancelled: isCancelled, options: options
        )
        before += part.plan.totalBytes
        total.copied += result.copied
        total.skippedUnchanged += result.skippedUnchanged
        total.failed += result.failed
        total.bytesCopied += result.bytesCopied
        let prefix = part.folder.subfolder.isEmpty ? "" : part.folder.subfolder.joined(separator: "/") + "/"
        total.errors += result.errors.map { prefix + $0 }
        if result.cancelled {
            total.cancelled = true
            break
        }
    }
    return total
}
