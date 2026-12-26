import Foundation

/// The manifest written to `<root>/<stamp>/manifest.json`. The shape is identical to the one the old
/// Python tool wrote, so backups made by either engine can be undone by this one:
/// `{"stamp": ..., "added": [path, ...], "refreshed": [{"path": ..., "backup": ...}, ...]}`.
public struct BackupManifest: Codable, Equatable, Sendable {
    public struct Refreshed: Codable, Equatable, Sendable {
        /// The file that was changed.
        public var path: String
        /// The copy of that file taken before the change, under `<root>/<stamp>/files/`.
        public var backup: String

        public init(path: String, backup: String) {
            self.path = path
            self.backup = backup
        }
    }

    public var stamp: String
    public var added: [String]
    public var refreshed: [Refreshed]

    public init(stamp: String, added: [String], refreshed: [Refreshed]) {
        self.stamp = stamp
        self.added = added
        self.refreshed = refreshed
    }
}

public enum BackupError: Error, Equatable, LocalizedError {
    case cannotCreateSession(String)
    case cannotBackUp(path: String, reason: String)
    case invalidStamp(String)
    case manifestMissing(stamp: String)
    case manifestUnreadable(stamp: String, reason: String)
    case copyRunning(copy: String, path: String)
    case backupFileMissing(path: String)
    case unsafeManifestPath(path: String, reason: String)
    case alreadyUndone(stamp: String)

    public var errorDescription: String? {
        switch self {
        case .cannotCreateSession(let reason):
            "Could not create the backup folder: \(reason)"
        case .cannotBackUp(let path, let reason):
            "Could not back up \(path): \(reason)"
        case .invalidStamp(let stamp):
            "\"\(stamp)\" is not a valid backup name."
        case .manifestMissing(let stamp):
            "Backup \(stamp) has no manifest.json, so it cannot be undone."
        case .manifestUnreadable(let stamp, let reason):
            "The manifest of backup \(stamp) could not be read: \(reason)"
        case .copyRunning(let copy, let path):
            "Cannot undo while \(copy) is running (or its state cannot be checked); quit it first. Affected: \(path)"
        case .backupFileMissing(let path):
            "The backed-up file is missing, nothing was changed: \(path)"
        case .unsafeManifestPath(let path, let reason):
            "The manifest has an unsafe path (\(reason)), nothing was changed: \(path)"
        case .alreadyUndone(let stamp):
            "Backup \(stamp) was already undone; undoing it again would overwrite newer changes, so nothing was changed."
        }
    }
}

/// One backup session: a timestamped folder under `root` that collects pre-change copies of files plus
/// a manifest of everything the run did, so the run can be undone later.
///
/// Layout: `<root>/<stamp>/manifest.json` and `<root>/<stamp>/files/<name>`.
///
/// Decisions:
/// - The folder (and `files/`) is created at init. Creation is atomic, so two sessions started in the
///   same second can never share a folder: the second one gets a numeric suffix (`...-2`, `...-3`, ...).
/// - `finish()` always writes a manifest, with empty lists for a run that recorded nothing, so every
///   stamp folder is undoable and a folder without a manifest means the run crashed.
/// - Not thread-safe; use one session from one task.
public final class BackupSession {
    public let stamp: String
    public let directory: URL
    private let filesDirectory: URL
    private var added: [String] = []
    private var refreshed: [BackupManifest.Refreshed] = []

    /// Creates the session folder. `now` is injectable for tests.
    /// - Parameter label: Optional suffix such as `macapps`, giving `20261211-183629-macapps`.
    ///   Characters other than letters, digits, `-` and `_` become `-`, so it cannot escape `root`.
    /// - Throws: `BackupError.cannotCreateSession` when the folder cannot be created.
    public init(root: URL, label: String?, now: Date = Date()) throws {
        let base = Self.baseStamp(label: label, now: now)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            throw BackupError.cannotCreateSession(error.localizedDescription)
        }

        var attempt = 1
        while true {
            let candidate = attempt == 1 ? base : "\(base)-\(attempt)"
            let dir = root.appendingPathComponent(candidate, isDirectory: true)
            do {
                // withIntermediateDirectories: false fails when the folder exists, which is the uniqueness test.
                try fm.createDirectory(at: dir, withIntermediateDirectories: false)
                try fm.createDirectory(
                    at: dir.appendingPathComponent("files", isDirectory: true),
                    withIntermediateDirectories: false
                )
                self.stamp = candidate
                self.directory = dir
                self.filesDirectory = dir.appendingPathComponent("files", isDirectory: true)
                return
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                attempt += 1
                if attempt > 1000 {
                    throw BackupError.cannotCreateSession("no free backup name for \(base)")
                }
            } catch {
                throw BackupError.cannotCreateSession(error.localizedDescription)
            }
        }
    }

    /// Records a file this run created. Undo moves it to the Trash.
    public func recordAdded(_ path: URL) {
        let value = path.path
        if !added.contains(value) { added.append(value) }
    }

    /// Copies the CURRENT content of `path` into `files/` and records the pair. Call it before changing the file.
    ///
    /// A path already recorded (as refreshed or as added) in this session is not copied again: the first
    /// backup holds the true original, and a file the run created has no original to keep.
    /// - Throws: `BackupError.cannotBackUp` when the file does not exist or cannot be copied.
    public func backupAndRecordRefresh(_ path: URL) throws {
        let value = path.path
        if refreshed.contains(where: { $0.path == value }) || added.contains(value) { return }
        let fm = FileManager.default
        // A symbolic link is backed up as the link itself, even when what it points at is gone.
        guard pathItem(path) != .none else {
            throw BackupError.cannotBackUp(path: value, reason: "the file does not exist")
        }
        let target = uniqueBackupURL(for: path.lastPathComponent)
        do {
            try fm.copyItem(at: path, to: target)
        } catch {
            throw BackupError.cannotBackUp(path: value, reason: error.localizedDescription)
        }
        refreshed.append(BackupManifest.Refreshed(path: value, backup: target.path))
    }

    /// Copies `path` as `backupAndRecordRefresh` does and says where the copy is.
    func copy(_ path: URL) throws -> String {
        try backupAndRecordRefresh(path)
        guard let entry = refreshed.first(where: { $0.path == path.path }) else {
            throw BackupError.cannotBackUp(path: path.path, reason: "it was not copied")
        }
        return entry.backup
    }

    /// Writes `manifest.json` atomically. Safe to call more than once; the last call wins.
    public func finish() throws {
        let manifest = BackupManifest(stamp: stamp, added: added, refreshed: refreshed)
        try writeJSONAtomically(manifest, to: directory.appendingPathComponent("manifest.json"))
    }

    private func uniqueBackupURL(for name: String) -> URL {
        let fm = FileManager.default
        var candidate = filesDirectory.appendingPathComponent(name)
        var counter = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = filesDirectory.appendingPathComponent("\(counter)-\(name)")
            counter += 1
        }
        return candidate
    }

    private static func baseStamp(label: String?, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let time = formatter.string(from: now)
        guard let label else { return time }
        let cleaned = String(label.unicodeScalars.map { scalar -> Character in
            let ok = (scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar)))
                || scalar == "-" || scalar == "_"
            return ok ? Character(scalar) : "-"
        })
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? time : "\(time)-\(trimmed)"
    }
}

/// What an undo did. `notes` has one line per item that was skipped or failed.
public struct UndoReport: Equatable, Sendable {
    public var removed: Int
    public var restored: Int
    public var skipped: Int
    public var failed: Int
    public var notes: [String]
    /// The backup this undo took of the content it overwrote (label `undo-<stamp>`), so the undo itself can be
    /// undone. Nil when the undo overwrote nothing (it only moved added files to the Trash).
    public var safetyStamp: String?

    public init(
        removed: Int = 0, restored: Int = 0, skipped: Int = 0, failed: Int = 0, notes: [String] = [],
        safetyStamp: String? = nil
    ) {
        self.removed = removed
        self.restored = restored
        self.skipped = skipped
        self.failed = failed
        self.notes = notes
        self.safetyStamp = safetyStamp
    }
}

/// The label of the backup an undo takes before it overwrites anything: `undo-<stamp of the undone run>`.
public func undoSafetyLabel(for stamp: String) -> String { "undo-\(stamp)" }

/// True when `stamp` names the backup an undo took of what it overwrote (`yyyyMMdd-HHmmss-undo-...`).
public func isUndoSafetyStamp(_ stamp: String) -> Bool {
    // A base stamp is 15 characters (`yyyyMMdd-HHmmss`); the label follows after one `-`.
    stamp.count > 15 && stamp.dropFirst(15).hasPrefix("-undo-")
}

/// Moves a file to the Trash. The default `remover` of `undo`.
public func trashItem(_ url: URL) throws {
    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
}

/// Moves a file to the Trash and says where it went, so it can be put back.
public func trashItemLocating(_ url: URL) throws -> URL? {
    var result: NSURL?
    try FileManager.default.trashItem(at: url, resultingItemURL: &result)
    return result as URL?
}

/// The file an undo writes next to `manifest.json` once every item was undone, so the same run is never
/// undone twice (a second undo would restore old content over newer changes).
public let undoneMarkerName = "undone.json"

private struct UndoneMarker: Codable {
    var undoneAt: String
}

/// True when `<root>/<stamp>` holds the marker of a completed undo.
public func isUndone(stamp: String, root: URL) -> Bool {
    FileManager.default.fileExists(
        atPath: root.appendingPathComponent(stamp, isDirectory: true).appendingPathComponent(undoneMarkerName).path
    )
}

/// Undoes the run `stamp` under `root`: added files go to the Trash (a file already gone is skipped),
/// refreshed files are restored from their backups (the backups stay). When no item failed, `undone.json` is
/// written next to the manifest and any later undo of the same stamp is refused with `.alreadyUndone`; an undo
/// with failures leaves no marker, so it can be run again.
///
/// The caller must pass EVERY configured copy in `copies`: only the copies listed are guarded against
/// running, so a copy left out can be modified while it is open.
///
/// Refuses (throws, changes nothing) when:
/// - the stamp is not a plain folder name, or the manifest is missing or unreadable;
/// - the run was already undone (`undone.json` is present);
/// - any manifest path is relative or has a `..` component, or any backup path is not under
///   `<root>/<stamp>/files/` (derived from the arguments, so legacy manifests work with the legacy root);
/// - any manifest path lies inside the data directory of a copy, or is an ancestor of it, with symlinks
///   resolved (raw and resolved forms are both compared), and that copy is running or its running state
///   cannot be determined (`RunningCopies.isRunning` fails closed);
/// - any backup file named by the manifest no longer exists.
///
/// After those checks, a failure on one item is recorded in the report (`failed`, `notes`) and the
/// remaining items are still processed.
///
/// Before a refreshed file is restored, its CURRENT content is copied into a new backup session labelled
/// `undo-<stamp>` (a file the restore recreates is recorded there as added), so the undo can itself be undone
/// (`UndoReport.safetyStamp`). An item whose current content cannot be copied is not restored. Each undo marks
/// its own stamp undone, so undoing the undo restores the newer content once and nothing loops. A marker that
/// cannot be written counts as a failure.
public func undo(
    stamp: String,
    root: URL,
    running: RunningCopies,
    copies: [AccountCopy],
    remover: (URL) throws -> Void = trashItem
) throws -> UndoReport {
    guard !stamp.isEmpty, stamp != ".", stamp != "..", !stamp.contains("/"), !stamp.contains("\0") else {
        throw BackupError.invalidStamp(stamp)
    }
    let folder = root.appendingPathComponent(stamp, isDirectory: true)
    let manifestURL = folder.appendingPathComponent("manifest.json")
    guard FileManager.default.fileExists(atPath: manifestURL.path) else {
        throw BackupError.manifestMissing(stamp: stamp)
    }
    if isUndone(stamp: stamp, root: root) {
        throw BackupError.alreadyUndone(stamp: stamp)
    }
    let manifest: BackupManifest
    do {
        manifest = try JSONDecoder().decode(BackupManifest.self, from: Data(contentsOf: manifestURL))
    } catch {
        throw BackupError.manifestUnreadable(stamp: stamp, reason: error.localizedDescription)
    }

    // Preflight, in order, before anything is touched: validate paths, check every copy, check backups.
    try validateManifestPaths(manifest, filesFolder: folder.appendingPathComponent("files", isDirectory: true))

    let paths = manifest.added + manifest.refreshed.map(\.path)
    for copy in copies {
        let dir = Paths.expandTilde(copy.dataDir)
        guard let hit = paths.first(where: { areRelated($0, dataDir: dir) }) else { continue }
        if running.isRunning(copy) {
            throw BackupError.copyRunning(copy: copy.label, path: hit)
        }
    }
    for item in manifest.refreshed where pathItem(URL(fileURLWithPath: item.backup)) == .none {
        throw BackupError.backupFileMissing(path: item.backup)
    }

    var report = UndoReport()

    // Every content this undo overwrites is copied first into its own backup session, so the undo can itself be
    // undone. Created before anything is touched: no session, no change.
    let safety: BackupSession? = manifest.refreshed.isEmpty
        ? nil : try BackupSession(root: root, label: undoSafetyLabel(for: stamp))

    for path in manifest.added {
        let url = URL(fileURLWithPath: path)
        // pathItem does not follow links, so a dangling link the run created is still removed.
        guard pathItem(url) != .none else {
            report.skipped += 1
            report.notes.append("skipped, already gone: \(path)")
            continue
        }
        do {
            try remover(url)
            report.removed += 1
        } catch {
            report.failed += 1
            report.notes.append("could not remove \(path): \(error.localizedDescription)")
        }
    }

    for item in manifest.refreshed {
        let target = URL(fileURLWithPath: item.path)
        let existed = pathItem(target) != .none
        if existed, let safety {
            do {
                try safety.backupAndRecordRefresh(target)
            } catch {
                report.failed += 1
                report.notes.append("not restored, its current content could not be backed up first: \(item.path): \(error.localizedDescription)")
                continue
            }
        }
        do {
            try restore(backup: URL(fileURLWithPath: item.backup), over: target)
            report.restored += 1
            if !existed { safety?.recordAdded(target) }
        } catch {
            report.failed += 1
            report.notes.append("could not restore \(item.path): \(error.localizedDescription)")
        }
    }
    if let safety {
        do {
            try safety.finish()
            report.safetyStamp = safety.stamp
        } catch {
            report.failed += 1
            report.notes.append(
                "the backup of the overwritten content has no manifest (\(error.localizedDescription)); "
                    + "the copies are in \(safety.directory.path)"
            )
        }
    }
    if report.failed == 0 {
        let stampFormat = ISO8601DateFormatter()
        do {
            try writeJSONAtomically(
                UndoneMarker(undoneAt: stampFormat.string(from: Date())),
                to: folder.appendingPathComponent(undoneMarkerName)
            )
        } catch {
            // Counted as a failure: without the marker the same run could be offered for undo again.
            report.failed += 1
            report.notes.append("could not mark \(stamp) as undone: \(error.localizedDescription)")
        }
    }
    return report
}

/// Every path must be absolute and free of `..`; every backup must sit under `filesFolder`.
private func validateManifestPaths(_ manifest: BackupManifest, filesFolder: URL) throws {
    func check(_ path: String) throws {
        guard path.hasPrefix("/") else {
            throw BackupError.unsafeManifestPath(path: path, reason: "not an absolute path")
        }
        if path.split(separator: "/", omittingEmptySubsequences: true).contains("..") {
            throw BackupError.unsafeManifestPath(path: path, reason: "contains a .. component")
        }
    }
    for path in manifest.added { try check(path) }
    for item in manifest.refreshed {
        try check(item.path)
        try check(item.backup)
    }
    let rawFolder = RunningCopies.normalized(filesFolder.path)
    let resolvedFolder = RunningCopies.normalized(resolvedPath(filesFolder.path))
    for item in manifest.refreshed {
        let raw = RunningCopies.normalized(item.backup)
        let resolved = RunningCopies.normalized(resolvedPath(item.backup))
        let inside = isInside(raw, directory: rawFolder, normalized: true)
            || isInside(resolved, directory: resolvedFolder, normalized: true)
        if !inside {
            throw BackupError.unsafeManifestPath(
                path: item.backup, reason: "backup is not under \(filesFolder.path)"
            )
        }
    }
}

/// Resolves symlinks in the longest existing prefix of `path` and appends the rest unchanged, so a path
/// that no longer exists still resolves through its existing parents (e.g. `/var` to `/private/var`).
func resolvedPath(_ path: String) -> String {
    let fm = FileManager.default
    // Walk up as a string: `URL.deletingLastPathComponent()` appends another `..` to a path that ends in
    // one, so it never reaches an existing folder and the loop would not end.
    var existing = URL(fileURLWithPath: path).path as NSString
    var rest: [String] = []
    while existing != "/", !fm.fileExists(atPath: existing as String) {
        rest.insert(existing.lastPathComponent, at: 0)
        existing = existing.deletingLastPathComponent as NSString
    }
    var result = URL(fileURLWithPath: existing as String).resolvingSymlinksInPath()
    for part in rest { result.appendPathComponent(part) }
    return result.path
}

/// True when `path` is inside `dataDir`, or `dataDir` is inside `path` (an ancestor of it), comparing the
/// raw and the symlink-resolved forms of both sides; a match on any combination counts.
private func areRelated(_ path: String, dataDir: String) -> Bool {
    let pathForms = [path, resolvedPath(path)].map(RunningCopies.normalized)
    let dirForms = [dataDir, resolvedPath(dataDir)].map(RunningCopies.normalized)
    for p in pathForms {
        for d in dirForms where isInside(p, directory: d, normalized: true) || isInside(d, directory: p, normalized: true) {
            return true
        }
    }
    return false
}

/// True when `path` is `directory` itself or below it. With `normalized: true` both are already normalised.
func isInside(_ path: String, directory: String, normalized: Bool = false) -> Bool {
    let p = normalized ? path : RunningCopies.normalized(path)
    let d = normalized ? directory : RunningCopies.normalized(directory)
    return p == d || p.hasPrefix(d == "/" ? "/" : d + "/")
}

/// Copies `backup` over `target` via a temp file in the same folder, so the target is replaced in one step.
/// Recreates missing parent folders and always cleans the temp file up on failure.
func restore(backup: URL, over target: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    let temp = target.deletingLastPathComponent()
        .appendingPathComponent(".restore-\(UUID().uuidString)-\(target.lastPathComponent)")
    do {
        try fm.copyItem(at: backup, to: temp)
        func isLink(_ url: URL) -> Bool {
            if case .link = pathItem(url) { return true }
            return false
        }
        if isLink(temp) || isLink(target) {
            // replaceItemAt cannot handle links; rename can, and it replaces a link at the target itself rather
            // than the file it points at.
            guard rename(temp.path, target.path) == 0 else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path])
            }
        } else if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: temp)
        } else {
            try fm.moveItem(at: temp, to: target)
        }
    } catch {
        try? fm.removeItem(at: temp)
        throw error
    }
}
