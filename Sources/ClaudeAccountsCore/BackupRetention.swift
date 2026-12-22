import Foundation

// MARK: - Keeping the newest snapshots

/// The fewest snapshots a retention may leave, whatever number is asked for.
public let minimumKeptSnapshots = 3

/// The snapshots under `directory` that a retention of `keep` clears (never fewer than `minimumKeptSnapshots` are
/// kept). What stays is the newest snapshot, whatever it holds, and the newest `keep` snapshots that hold at least
/// one file: a snapshot that holds nothing (every kind switched off, or folders that could not be read) never takes
/// the place of a full one. Only folders `listSnapshots` accepts as snapshots are named, so nothing else in the
/// folder is ever a candidate. Reads only.
public func snapshotsBeyondNewest(_ keep: Int, in directory: URL) -> [SnapshotManifest] {
    let all = listSnapshots(in: directory)
    let kept = max(keep, minimumKeptSnapshots)
    var fullKept = 0
    var clear: [SnapshotManifest] = []
    for (index, manifest) in all.enumerated() {
        if !manifest.items.isEmpty, fullKept < kept {
            fullKept += 1
        } else if index != 0 {
            clear.append(manifest)
        }
    }
    return clear
}

// MARK: - Restoring conversation text

/// One conversation file in a backup that the account's own folder does not have.
public struct ConversationFile: Equatable, Sendable {
    /// Below the `projects` folder, with `/`.
    public var relativePath: String
    public var size: Int64

    public init(relativePath: String, size: Int64) {
        self.relativePath = relativePath
        self.size = size
    }
}

/// What a restore of conversation text would copy back. Made by `planConversationRestore`, which writes nothing.
public struct ConversationRestorePlan: Equatable, Sendable {
    public struct Part: Equatable, Sendable {
        public var folder: HistoryFolder
        /// `<backup>/<subfolder>/projects`.
        public var backupProjects: URL
        public var files: [ConversationFile]
        /// Files of the backup the account's folder already has; they are never touched.
        public var alreadyHere: Int

        public var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
    }

    public var parts: [Part]
    public var warnings: [String]

    public var fileCount: Int { parts.reduce(0) { $0 + $1.files.count } }
    public var totalBytes: Int64 { parts.reduce(0) { $0 + $1.bytes } }
    public var alreadyHere: Int { parts.reduce(0) { $0 + $1.alreadyHere } }
    public var isEmpty: Bool { fileCount == 0 }
}

public struct ConversationRestoreResult: Equatable, Sendable {
    public var restored = 0
    /// Files that appeared in the account's folder after the plan was made, so were left alone.
    public var skippedExisting = 0
    public var failed = 0
    public var bytes: Int64 = 0
    public var cancelled = false
    public var errors: [String] = []

    public init() {}
}

/// Lists the conversation files of the text backup in `destination` that the accounts' own folders lack.
///
/// A file the account's folder already has is never a candidate, whatever its date or size: restoring only brings
/// back what is missing. Links, half copied files and unsafe paths in the backup are left out. A backup folder
/// that holds the account's folder, or sits inside it, is left out with a warning.
public func planConversationRestore(
    accounts: [AccountCopy], from destination: URL, home: URL = Paths.home
) -> ConversationRestorePlan {
    let fm = FileManager.default
    var parts: [ConversationRestorePlan.Part] = []
    var warnings: [String] = []
    for folder in historyFolders(accounts: accounts, home: home) {
        let backupProjects = ([destination.path] + folder.subfolder + [transcriptFolderName]).joined(separator: "/")
        guard realKind(backupProjects) == .typeDirectory else { continue }
        let backupResolved = RunningCopies.normalized(resolvedPath(backupProjects))
        let liveResolved = RunningCopies.normalized(resolvedPath(folder.source.path))
        if isInside(backupResolved, directory: liveResolved, normalized: true)
            || isInside(liveResolved, directory: backupResolved, normalized: true) {
            warnings.append("\(abbreviatedHome(folder.source.path, home: home)) and its backup overlap, so it was left out.")
            continue
        }
        var files: [ConversationFile] = []
        var alreadyHere = 0
        let names = fm.enumerator(atPath: backupProjects)
        while let relative = names?.nextObject() as? String {
            let path = backupProjects + "/" + relative
            guard realKind(path) == .typeRegular, isSafeConversationPath(relative) else { continue }
            if realKind(folder.source.path + "/" + relative) != nil {
                alreadyHere += 1
                continue
            }
            let size = ((try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
            files.append(ConversationFile(relativePath: relative, size: size))
        }
        files.sort { $0.relativePath < $1.relativePath }
        parts.append(.init(
            folder: folder, backupProjects: URL(fileURLWithPath: backupProjects, isDirectory: true),
            files: files, alreadyHere: alreadyHere
        ))
    }
    return ConversationRestorePlan(parts: parts, warnings: warnings)
}

/// Copies the planned files back. Each file is written beside its place under a temporary name, then moved into
/// place only when nothing is there, so a file that exists is never replaced. A folder on the way that is a link
/// or not a folder stops that file. Stops after the file it is on when `isCancelled` says so.
public func runConversationRestore(
    _ plan: ConversationRestorePlan, isCancelled: () -> Bool = { false }
) -> ConversationRestoreResult {
    var result = ConversationRestoreResult()
    for part in plan.parts {
        for file in part.files {
            if isCancelled() {
                result.cancelled = true
                return result
            }
            do {
                if try restoreOne(file, from: part.backupProjects, into: part.folder.source) {
                    result.restored += 1
                    result.bytes += file.size
                } else {
                    result.skippedExisting += 1
                }
            } catch {
                result.failed += 1
                if result.errors.count < 5 { result.errors.append("\(file.relativePath): \(error.localizedDescription)") }
            }
        }
    }
    return result
}

private struct RestoreFailure: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// True when the file was put in place, false when something was already there.
private func restoreOne(_ file: ConversationFile, from backup: URL, into live: URL) throws -> Bool {
    let fm = FileManager.default
    guard isSafeConversationPath(file.relativePath) else { throw RestoreFailure(message: "the path is not safe") }
    let source = backup.path + "/" + file.relativePath
    guard realKind(source) == .typeRegular else { throw RestoreFailure(message: "the backup file is gone or not a file") }

    // The account's projects folder is made only when its own folder is there; every folder below is made one at a time.
    var current = live.path
    if realKind(current) == nil {
        guard realKind(live.deletingLastPathComponent().path) == .typeDirectory else {
            throw RestoreFailure(message: "the account's folder is missing")
        }
        try makeFolder(current)
    }
    guard realKind(current) == .typeDirectory else { throw RestoreFailure(message: "the projects folder is a link or not a folder") }
    let parts = file.relativePath.split(separator: "/").map(String.init)
    for name in parts.dropLast() {
        current += "/" + name
        try makeFolder(current)
        guard realKind(current) == .typeDirectory else { throw RestoreFailure(message: "a folder on the way is a link or not a folder") }
    }
    let target = live.path + "/" + file.relativePath
    if realKind(target) != nil { return false }

    let temporary = target + ".partial-" + UUID().uuidString
    do {
        try fm.copyItem(atPath: source, toPath: temporary)
    } catch {
        try? fm.removeItem(atPath: temporary)
        throw error
    }
    if renamex_np(temporary, target, UInt32(RENAME_EXCL)) != 0 {
        let code = errno
        try? fm.removeItem(atPath: temporary)
        if code == EEXIST { return false }
        throw RestoreFailure(message: String(cString: strerror(code)))
    }
    return true
}

private func makeFolder(_ path: String) throws {
    if mkdir(path, 0o755) != 0, errno != EEXIST { throw RestoreFailure(message: String(cString: strerror(errno))) }
}

/// The kind of what is at `path`, without following a link; nil when nothing is there.
private func realKind(_ path: String) -> FileAttributeType? {
    (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
}

private func isSafeConversationPath(_ relative: String) -> Bool {
    guard !relative.isEmpty, !relative.hasPrefix("/"), relative != transcriptLockName else { return false }
    let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
    guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }
    return !isPartialName(String(parts.last ?? ""))
}

private func abbreviatedHome(_ path: String, home: URL) -> String {
    path.hasPrefix(home.path) ? "~" + path.dropFirst(home.path.count) : path
}
