import Foundation

// Snapshot and restore of the small, hand-built state: session records, the desktop config (layout), each
// CLI `settings.json`, `CLAUDE.md`, `agents`, `commands`, `skills`, and the app's own `config.json`. A
// `BackupChoice` can leave accounts and kinds out; `config.json` is always taken.
//
// A snapshot is a dated folder `<destination>/snapshot-<yyyyMMdd-HHmmss>[-n]`:
//
//     manifest.json
//     files/<relativeName>      e.g. accounts/<id>/sessions/local_x.json, shared/CLAUDE.md, app/config.json
//
// Never included: transcripts (`projects`), caches, browser data, `.DS_Store`, the `synced` skills entry, and
// any file over the size limit (those are listed in the manifest's `skipped`).

/// Files larger than this are left out of a snapshot (100 MiB).
public let snapshotMaxFileBytes: Int64 = 100 * 1024 * 1024

public enum SnapshotError: Error, Equatable, LocalizedError {
    case destinationNotWritable(String)
    case cannotCreateSnapshot(String)
    case snapshotUnreadable(path: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .destinationNotWritable(let path):
            "Cannot write a snapshot to \(path): it is not a writable folder, or its parent folder does not exist."
        case .cannotCreateSnapshot(let reason):
            "The snapshot could not be created, nothing was kept: \(reason)"
        case .snapshotUnreadable(let path, let reason):
            "The snapshot at \(path) cannot be read: \(reason)"
        }
    }
}

/// One file that goes into a snapshot.
public struct SnapshotItem: Equatable, Sendable {
    /// Where the file lives now. It may be a symlink; the snapshot then holds the target's content.
    public let source: URL
    /// The unique, slash-separated, `..`-free name under `files/`.
    public let relativeName: String
    public let accountId: String?
    public let kind: SnapshotManifest.Kind

    public init(source: URL, relativeName: String, accountId: String? = nil, kind: SnapshotManifest.Kind = .file) {
        self.source = source
        self.relativeName = relativeName
        self.accountId = accountId
        self.kind = kind
    }
}

/// `manifest.json` of a snapshot.
public struct SnapshotManifest: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A single named file (`CLAUDE.md`, `settings.json`, a desktop config).
        case file
        /// A file found by walking a folder (session records, `agents`, `skills`).
        case directoryFile
    }

    public struct Entry: Codable, Equatable, Sendable {
        public var relativeName: String
        /// The absolute path the file had when it was snapshotted; restore writes back here.
        public var originalPath: String
        public var size: Int64
        public var accountId: String?
        public var kind: Kind

        public init(relativeName: String, originalPath: String, size: Int64, accountId: String? = nil, kind: Kind = .file) {
            self.relativeName = relativeName
            self.originalPath = originalPath
            self.size = size
            self.accountId = accountId
            self.kind = kind
        }
    }

    public var version: Int
    /// The snapshot folder's name, such as `snapshot-20261211-183629`.
    public var stamp: String
    public var createdAt: Date
    public var items: [Entry]
    public var totalBytes: Int64
    /// One line per file that was left out on purpose (too large, symlink to a folder outside, ...).
    public var skipped: [String]
    /// The snapshot folder on disk. Not stored in the manifest; set by `createSnapshot`, `loadSnapshot`
    /// and `listSnapshots`.
    public var folder: URL?

    private enum CodingKeys: String, CodingKey {
        case version, stamp, createdAt, items, totalBytes, skipped
    }

    public init(
        version: Int = 1, stamp: String, createdAt: Date, items: [Entry], totalBytes: Int64,
        skipped: [String] = [], folder: URL? = nil
    ) {
        self.version = version
        self.stamp = stamp
        self.createdAt = createdAt
        self.items = items
        self.totalBytes = totalBytes
        self.skipped = skipped
        self.folder = folder
    }
}

// MARK: - What goes in

struct SnapshotCollection {
    var items: [SnapshotItem] = []
    var skipped: [String] = []
}

/// The files a snapshot of `accounts` would hold, sorted by name. Reads the disk, writes nothing.
///
/// Per account: every `local_*.json` of its session records folder, `<dataDir>/claude_desktop_config.json`, and
/// `<cliConfigDir>/settings.json`. The default account's CLI folder gives the shared `CLAUDE.md`, `agents/` and
/// `skills/` (as `shared/...`); another account's own `CLAUDE.md`, `agents` or `skills` are kept under
/// `accounts/<id>/cli/` only when they are not links to something already included. Plus `config.json` from
/// `supportDir`. Files are de-duplicated by real path, so a symlinked item is stored once.
public func snapshotItems(
    for accounts: [AccountCopy],
    supportDir: URL = Paths.supportDir,
    home: URL = Paths.home,
    choice: BackupChoice = .everything
) -> [SnapshotItem] {
    collectSnapshotItems(
        for: accounts, supportDir: supportDir, home: home, maxFileBytes: snapshotMaxFileBytes, choice: choice
    ).items
}

private func fileType(_ url: URL) -> FileAttributeType? {
    // attributesOfItem does not follow a final symlink, so a link reports `.typeSymbolicLink`.
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
}

private func fileSize(_ url: URL) -> Int64? {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size].flatMap { ($0 as? NSNumber)?.int64Value }
}

/// A name that is safe as one path component of a relative name.
func nameSegment(_ id: String) -> String {
    let cleaned = String(id.unicodeScalars.map { scalar -> Character in
        let ok = scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" || scalar == ".")
        return ok ? Character(scalar) : "_"
    })
    if cleaned.isEmpty || cleaned.allSatisfy({ $0 == "." }) { return "_" }
    return cleaned
}

private func limitText(_ bytes: Int64) -> String {
    let mebibyte: Int64 = 1024 * 1024
    return bytes % mebibyte == 0 && bytes > 0 ? "\(bytes / mebibyte) MiB" : "\(bytes) bytes"
}

private struct Collector {
    let limit: Int64
    /// Real, normalised paths of the CLI folders; a symlinked folder is only followed when it lands in one.
    let allowedFolders: [String]
    /// Real, normalised paths of every folder this account set owns (data dirs, CLI folders, support folder);
    /// a symlinked file is only stored when its target is inside one.
    let ownedRoots: [String]
    var result = SnapshotCollection()
    private var seenFiles = Set<String>()
    private var seenFolders = Set<String>()
    private var usedNames = Set<String>()

    init(limit: Int64, allowedFolders: [String], ownedRoots: [String]) {
        self.limit = limit
        self.allowedFolders = allowedFolders
        self.ownedRoots = ownedRoots
    }

    private mutating func skip(_ path: URL, _ reason: String) {
        result.skipped.append("\(path.path): \(reason)")
    }

    /// Adds one file. A symlink is followed only when its target is a regular file inside a folder this account
    /// set owns. A file reached through a link (itself, or a linked folder above it) is stored under its RESOLVED
    /// real path, so a restore writes the real file instead of replacing a link.
    mutating func addFile(_ url: URL, name: String, accountId: String?, kind: SnapshotManifest.Kind, viaLink: Bool = false) {
        guard let type = fileType(url) else { return }
        var real = url
        var linked = viaLink
        if type == .typeSymbolicLink {
            real = url.resolvingSymlinksInPath()
            linked = true
            guard let targetType = fileType(real) else {
                skip(url, "symlink target is missing")
                return
            }
            guard targetType == .typeRegular else {
                skip(url, "symlink target is not a regular file")
                return
            }
        } else if type != .typeRegular {
            return
        } else if linked {
            real = url.resolvingSymlinksInPath()
        }
        if linked {
            let path = RunningCopies.normalized(real.path)
            guard ownedRoots.contains(where: { isInside(path, directory: $0, normalized: true) }) else {
                skip(url, "symlink target \(real.path) is outside the folders this app owns")
                return
            }
        }
        if let size = fileSize(real), size > limit {
            skip(url, "larger than \(limitText(limit)) (\(size) bytes)")
            return
        }
        guard seenFiles.insert(RunningCopies.normalized(real.path)).inserted else { return }
        guard usedNames.insert(name.lowercased()).inserted else {
            skip(url, "another file already has the snapshot name \(name)")
            return
        }
        result.items.append(SnapshotItem(source: linked ? real : url, relativeName: name, accountId: accountId, kind: kind))
    }

    /// Walks a folder (`agents`, `skills`) that may itself be a symlink into one of the CLI folders.
    mutating func walkRoot(_ url: URL, name: String, accountId: String?, skipSynced: Bool) {
        guard let type = fileType(url) else { return }
        if type == .typeDirectory {
            walk(url, name: name, accountId: accountId, skipSynced: skipSynced, depth: 0, viaLink: false)
        } else if type == .typeSymbolicLink {
            let real = url.resolvingSymlinksInPath()
            guard fileType(real) == .typeDirectory else { return }
            if isAllowed(real) {
                walk(url, name: name, accountId: accountId, skipSynced: skipSynced, depth: 0, viaLink: true)
            } else {
                skip(url, "symlinked folder points outside the Claude folders")
            }
        }
    }

    private func isAllowed(_ real: URL) -> Bool {
        let path = RunningCopies.normalized(real.path)
        return allowedFolders.contains { isInside(path, directory: $0, normalized: true) }
    }

    private mutating func walk(_ dir: URL, name: String, accountId: String?, skipSynced: Bool, depth: Int, viaLink: Bool) {
        guard depth < 32 else {
            skip(dir, "folders are nested too deeply")
            return
        }
        // A folder reached twice (links, loops) is read once.
        guard seenFolders.insert(RunningCopies.normalized(dir.resolvingSymlinksInPath().path)).inserted else { return }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        for entry in names {
            if entry == ".DS_Store" { continue }
            if skipSynced && entry == "synced" { continue }
            let child = dir.appendingPathComponent(entry)
            let childName = "\(name)/\(entry)"
            switch fileType(child) {
            case .typeDirectory:
                walk(child, name: childName, accountId: accountId, skipSynced: false, depth: depth + 1, viaLink: viaLink)
            case .typeRegular:
                addFile(child, name: childName, accountId: accountId, kind: .directoryFile, viaLink: viaLink)
            case .typeSymbolicLink:
                let real = child.resolvingSymlinksInPath()
                switch fileType(real) {
                case .typeDirectory:
                    if isAllowed(real) {
                        walk(child, name: childName, accountId: accountId, skipSynced: false, depth: depth + 1, viaLink: true)
                    } else {
                        skip(child, "symlinked folder points outside the Claude folders")
                    }
                case .typeRegular:
                    addFile(child, name: childName, accountId: accountId, kind: .directoryFile)
                case nil:
                    skip(child, "symlink target is missing")
                default:
                    skip(child, "symlink target is not a regular file")
                }
            default:
                break
            }
        }
    }
}

func collectSnapshotItems(
    for accounts: [AccountCopy], supportDir: URL, home: URL, maxFileBytes: Int64, choice: BackupChoice = .everything
) -> SnapshotCollection {
    func dataDir(_ copy: AccountCopy) -> URL {
        URL(fileURLWithPath: Paths.expandTilde(copy.dataDir, home: home), isDirectory: true)
    }
    func cliDir(_ copy: AccountCopy) -> URL? {
        guard let dir = copy.cliConfigDir, !dir.isEmpty else { return nil }
        return URL(fileURLWithPath: Paths.expandTilde(dir, home: home), isDirectory: true)
    }

    let main = accounts.first(where: \.isDefault)
    // The default account goes first, so shared items are filed under it and links elsewhere are the duplicates.
    let ordered = accounts.filter { $0.id == main?.id } + accounts.filter { $0.id != main?.id }
    var segments: [String: String] = [:]
    var usedSegments = Set<String>()
    for copy in ordered where segments[copy.id] == nil {
        var candidate = nameSegment(copy.id)
        var counter = 2
        while !usedSegments.insert(candidate.lowercased()).inserted {
            candidate = "\(nameSegment(copy.id))-\(counter)"
            counter += 1
        }
        segments[copy.id] = candidate
    }

    let allowed = accounts.compactMap(cliDir).map { RunningCopies.normalized($0.resolvingSymlinksInPath().path) }
    var owned = [RunningCopies.normalized(supportDir.resolvingSymlinksInPath().path)]
    for copy in accounts {
        owned.append(RunningCopies.normalized(dataDir(copy).resolvingSymlinksInPath().path))
        if let cli = cliDir(copy) { owned.append(RunningCopies.normalized(cli.resolvingSymlinksInPath().path)) }
        if let sessions = resolveSessionsDir(for: copy, home: home) {
            owned.append(RunningCopies.normalized(sessions.resolvingSymlinksInPath().path))
        }
    }
    var collector = Collector(limit: maxFileBytes, allowedFolders: allowed, ownedRoots: owned)

    /// `CLAUDE.md`, `agents`, `commands` and `skills` of one command line folder, filed under `base`.
    func addOwn(_ cli: URL, base: String, accountId: String?) {
        if choice.includes(.instructions) {
            collector.addFile(cli.appendingPathComponent("CLAUDE.md"), name: "\(base)/CLAUDE.md", accountId: accountId, kind: .file)
        }
        guard choice.includes(.library) else { return }
        for folder in ["agents", "commands", "skills"] {
            collector.walkRoot(
                cli.appendingPathComponent(folder), name: "\(base)/\(folder)", accountId: accountId,
                skipSynced: folder == "skills"
            )
        }
    }

    if let main, choice.includes(account: main.id), let cli = cliDir(main) {
        addOwn(cli, base: "shared", accountId: nil)
    }

    for copy in ordered where choice.includes(account: copy.id) {
        let segment = segments[copy.id] ?? nameSegment(copy.id)
        let base = "accounts/\(segment)"
        if choice.includes(.sessions), let sessions = resolveSessionsDir(for: copy, home: home) {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: sessions.path)) ?? []).sorted()
            for name in names where name.hasPrefix("local_") && name.hasSuffix(".json") {
                collector.addFile(
                    sessions.appendingPathComponent(name), name: "\(base)/sessions/\(name)", accountId: copy.id, kind: .directoryFile
                )
            }
        }
        if choice.includes(.sidebar) {
            collector.addFile(
                dataDir(copy).appendingPathComponent("claude_desktop_config.json"),
                name: "\(base)/desktop-config/claude_desktop_config.json", accountId: copy.id, kind: .file
            )
        }
        if let cli = cliDir(copy) {
            if choice.includes(.settings) {
                collector.addFile(cli.appendingPathComponent("settings.json"), name: "\(base)/cli/settings.json", accountId: copy.id, kind: .file)
            }
            if copy.id != main?.id { addOwn(cli, base: "\(base)/cli", accountId: copy.id) }
        }
    }

    collector.addFile(supportDir.appendingPathComponent("config.json"), name: "app/config.json", accountId: nil, kind: .file)

    var result = collector.result
    result.items.sort { $0.relativeName < $1.relativeName }
    return result
}

// MARK: - Create, load, list

private let manifestFileName = "manifest.json"
private let snapshotPrefix = "snapshot-"

private func manifestEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    return encoder
}

private func manifestDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
}

/// Fails before anything is copied when `destination` cannot hold a snapshot. A missing destination is created
/// when its parent exists; a missing parent is an error (the tool does not invent folder trees).
private func prepareDestination(_ destination: URL) throws {
    let fm = FileManager.default
    var isDirectory: ObjCBool = false
    if fm.fileExists(atPath: destination.path, isDirectory: &isDirectory) {
        guard isDirectory.boolValue, fm.isWritableFile(atPath: destination.path) else {
            throw SnapshotError.destinationNotWritable(destination.path)
        }
        return
    }
    let parent = destination.deletingLastPathComponent()
    var parentIsDirectory: ObjCBool = false
    guard fm.fileExists(atPath: parent.path, isDirectory: &parentIsDirectory), parentIsDirectory.boolValue,
          fm.isWritableFile(atPath: parent.path)
    else { throw SnapshotError.destinationNotWritable(destination.path) }
    do {
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
    } catch {
        throw SnapshotError.destinationNotWritable(destination.path)
    }
}

private func stampBase(for date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .current
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return snapshotPrefix + formatter.string(from: date)
}

/// Creates a snapshot of `accounts` under `destination` and returns its manifest.
///
/// The snapshot is built in a hidden temp folder next to the final one and renamed when complete, so a
/// reader never sees half a snapshot. On failure the temp folder is removed and the error thrown. An earlier
/// snapshot is never touched: a name clash gets `-2`, `-3`, ...
/// - Parameters:
///   - now: Injectable for tests. Truncated to whole seconds, which is what the manifest stores.
///   - maxFileBytes: Files above this size are left out and listed in `skipped`.
/// - Throws: `SnapshotError.destinationNotWritable` before copying anything, `cannotCreateSnapshot` otherwise.
public func createSnapshot(
    accounts: [AccountCopy],
    to destination: URL,
    supportDir: URL = Paths.supportDir,
    home: URL = Paths.home,
    now: Date = Date(),
    maxFileBytes: Int64 = snapshotMaxFileBytes,
    choice: BackupChoice = .everything
) throws -> SnapshotManifest {
    let fm = FileManager.default
    try prepareDestination(destination)
    let collection = collectSnapshotItems(
        for: accounts, supportDir: supportDir, home: home, maxFileBytes: maxFileBytes, choice: choice
    )

    let temp = destination.appendingPathComponent(".snapshot-tmp-\(UUID().uuidString)", isDirectory: true)
    let filesFolder = temp.appendingPathComponent("files", isDirectory: true)
    do {
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
    } catch {
        throw SnapshotError.destinationNotWritable(destination.path)
    }

    do {
        var skipped = collection.skipped
        var entries: [SnapshotManifest.Entry] = []
        var total: Int64 = 0
        for item in collection.items {
            let target = filesFolder.appendingPathComponent(item.relativeName)
            // A file that vanished since it was listed is noted and left out; any other failure ends the snapshot.
            let real = item.source.resolvingSymlinksInPath()
            guard fm.fileExists(atPath: real.path) else {
                skipped.append("\(item.source.path): disappeared while the snapshot was made")
                continue
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            // copyItem clones on APFS, so a big snapshot costs little space or time.
            try fm.copyItem(at: real, to: target)
            let size = fileSize(target) ?? 0
            total += size
            entries.append(SnapshotManifest.Entry(
                relativeName: item.relativeName, originalPath: item.source.path, size: size,
                accountId: item.accountId, kind: item.kind
            ))
        }
        // Make sure `files` exists even for an empty snapshot.
        try fm.createDirectory(at: filesFolder, withIntermediateDirectories: true)

        let created = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        var manifest = SnapshotManifest(
            stamp: "", createdAt: created, items: entries, totalBytes: total, skipped: skipped
        )
        let base = stampBase(for: created)
        var attempt = 1
        while true {
            // The cap is checked first, so every path back to the top of the loop is bounded.
            guard attempt <= 1000 else { throw SnapshotError.cannotCreateSnapshot("no free snapshot name for \(base)") }
            let name = attempt == 1 ? base : "\(base)-\(attempt)"
            let final = destination.appendingPathComponent(name, isDirectory: true)
            if fm.fileExists(atPath: final.path) {
                attempt += 1
                continue
            }
            manifest.stamp = name
            try manifestEncoder().encode(manifest).write(to: temp.appendingPathComponent(manifestFileName), options: .atomic)
            do {
                try fm.moveItem(at: temp, to: final)
            } catch where isNameCollision(error) {
                // Another snapshot took the name in the meantime; try the next one.
                attempt += 1
                continue
            }
            manifest.folder = final
            return manifest
        }
    } catch {
        // Only the temp folder this call made is removed.
        try? fm.removeItem(at: temp)
        if let known = error as? SnapshotError { throw known }
        throw SnapshotError.cannotCreateSnapshot(error.localizedDescription)
    }
}

/// True when a rename failed because the target name is taken: "file exists" or "directory not empty".
func isNameCollision(_ error: Error) -> Bool {
    if let cocoa = error as? CocoaError, cocoa.code == .fileWriteFileExists { return true }
    let nsError = error as NSError
    let posix = nsError.domain == NSPOSIXErrorDomain ? nsError : nsError.userInfo[NSUnderlyingErrorKey] as? NSError
    guard let posix, posix.domain == NSPOSIXErrorDomain else { return false }
    return posix.code == Int(EEXIST) || posix.code == Int(ENOTEMPTY)
}

/// Reads `<folder>/manifest.json`.
public func loadSnapshot(at folder: URL) throws -> SnapshotManifest {
    let url = folder.appendingPathComponent(manifestFileName)
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw SnapshotError.snapshotUnreadable(path: folder.path, reason: "there is no manifest.json")
    }
    var manifest: SnapshotManifest
    do {
        manifest = try manifestDecoder().decode(SnapshotManifest.self, from: Data(contentsOf: url))
    } catch {
        throw SnapshotError.snapshotUnreadable(path: folder.path, reason: error.localizedDescription)
    }
    guard manifest.version == 1 else {
        throw SnapshotError.snapshotUnreadable(path: folder.path, reason: "unsupported snapshot version \(manifest.version)")
    }
    manifest.folder = folder
    return manifest
}

/// The snapshots under `directory`, newest first. Folders that are not snapshots, or whose manifest cannot
/// be read, are left out.
public func listSnapshots(in directory: URL) -> [SnapshotManifest] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    let manifests = names
        .filter { $0.hasPrefix(snapshotPrefix) }
        .compactMap { name -> SnapshotManifest? in
            let folder = directory.appendingPathComponent(name, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return nil
            }
            return try? loadSnapshot(at: folder)
        }
    return manifests.sorted {
        $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.stamp > $1.stamp
    }
}

// MARK: - Restore plan

public enum RestoreAction: Equatable, Sendable {
    case add
    case replace
    case unchanged
    case blocked(String)
}

public struct RestoreChange: Equatable, Sendable {
    public private(set) var entry: SnapshotManifest.Entry
    /// Where the file would be written (the entry's `originalPath`).
    public private(set) var destination: URL
    /// The file inside the snapshot.
    public private(set) var snapshotFile: URL
    public private(set) var action: RestoreAction
    /// The account whose folder the destination is in. Nil for the app's own config.
    public private(set) var account: AccountCopy?
    /// The copies whose desktop data folder holds the destination: any of them running blocks the write.
    public private(set) var desktopOwners: [AccountCopy]

    init(
        entry: SnapshotManifest.Entry, destination: URL, snapshotFile: URL, action: RestoreAction,
        account: AccountCopy?, desktopOwners: [AccountCopy]
    ) {
        self.entry = entry
        self.destination = destination
        self.snapshotFile = snapshotFile
        self.action = action
        self.account = account
        self.desktopOwners = desktopOwners
    }
}

/// What a restore would do. Read-only: building it changes nothing. A caller cannot change a plan, and
/// `applyRestore` checks everything again before each write anyway.
public struct RestorePlan: Equatable, Sendable {
    public private(set) var stamp: String
    public private(set) var snapshotFolder: URL?
    public private(set) var changes: [RestoreChange]
    /// The places a restore may write, kept so `applyRestore` can check each destination again.
    private(set) var targets: [RestoreTarget]

    init(stamp: String, snapshotFolder: URL?, changes: [RestoreChange], targets: [RestoreTarget]) {
        self.stamp = stamp
        self.snapshotFolder = snapshotFolder
        self.changes = changes
        self.targets = targets
    }

    public var adds: [RestoreChange] { changes.filter { $0.action == .add } }
    public var replaces: [RestoreChange] { changes.filter { $0.action == .replace } }
    public var unchanged: [RestoreChange] { changes.filter { $0.action == .unchanged } }
    public var blocked: [RestoreChange] {
        changes.filter { if case .blocked = $0.action { true } else { false } }
    }
    /// What a real run would write: the adds and the replaces.
    public var pending: [RestoreChange] { changes.filter { $0.action == .add || $0.action == .replace } }
    public var bytesToWrite: Int64 { pending.reduce(0) { $0 + $1.entry.size } }
    public var hasBlockers: Bool { !blocked.isEmpty }
}

struct RestoreTarget: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case file
        case folder
        /// `local_*.json` files exactly `depth` folders below `path`.
        case records(depth: Int)
    }

    /// Normalised, symlink-resolved path.
    var path: String
    var kind: Kind
    var owner: AccountCopy?
    /// True for files in a desktop data folder.
    var desktop: Bool

    func matches(_ resolved: String) -> Bool {
        switch kind {
        case .file:
            return resolved == path
        case .folder:
            return isInside(resolved, directory: path, normalized: true)
        case .records(let depth):
            guard resolved.hasPrefix(path + "/") else { return false }
            let parts = resolved.dropFirst(path.count + 1).split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == depth + 1, let name = parts.last else { return false }
            return name.hasPrefix("local_") && name.hasSuffix(".json")
        }
    }
}

/// The only places a restore may write, derived from the account set and the support folder, never from the
/// snapshot. A folder's own name is not resolved through links, so swapping `agents` for a link that leaves
/// the CLI folder does not widen what is allowed.
private func restoreTargets(accounts: [AccountCopy], supportDir: URL, home: URL) -> [RestoreTarget] {
    var targets: [RestoreTarget] = []
    func root(_ path: String) -> String { resolvedPath(path) }
    func add(_ path: String, _ kind: RestoreTarget.Kind, owner: AccountCopy?, desktop: Bool) {
        targets.append(RestoreTarget(path: RunningCopies.normalized(path), kind: kind, owner: owner, desktop: desktop))
    }
    for copy in accounts {
        let data = root(Paths.expandTilde(copy.dataDir, home: home))
        // Session records only: `<dataDir>/claude-code-sessions/<account>/<org>/local_*.json`, or directly in an
        // explicit or discovered sessions folder.
        add(data + "/claude-code-sessions", .records(depth: 2), owner: copy, desktop: true)
        add(data + "/claude_desktop_config.json", .file, owner: copy, desktop: true)
        if let sessions = resolveSessionsDir(for: copy, home: home) {
            add(root(sessions.path), .records(depth: 0), owner: copy, desktop: true)
        }
        if let cli = copy.cliConfigDir, !cli.isEmpty {
            let base = root(Paths.expandTilde(cli, home: home))
            add(base + "/settings.json", .file, owner: copy, desktop: false)
            add(base + "/CLAUDE.md", .file, owner: copy, desktop: false)
            add(base + "/agents", .folder, owner: copy, desktop: false)
            add(base + "/commands", .folder, owner: copy, desktop: false)
            add(base + "/skills", .folder, owner: copy, desktop: false)
        }
    }
    add(root(supportDir.path) + "/config.json", .file, owner: nil, desktop: false)
    return targets
}

private func isSafeRelativeName(_ name: String) -> Bool {
    guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\0") else { return false }
    return !name.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0 == "" }
}

private enum DestinationCheck {
    case ok([RestoreTarget])
    case blocked(String)
}

/// The full destination check, run when planning and again right before each write: an absolute path without
/// `..`, not itself a symlink, not a folder, and, with the symlinks of its existing parents resolved, matching
/// an owned target. A file target needs its parent folder to exist; a folder target may be created together
/// with the folders below it, never anything above it.
private func checkDestination(_ path: String, targets: [RestoreTarget]) -> DestinationCheck {
    guard path.hasPrefix("/") else { return .blocked("path is not absolute") }
    if path.split(separator: "/", omittingEmptySubsequences: true).contains("..") {
        return .blocked("unsafe path (contains ..)")
    }
    let url = URL(fileURLWithPath: path)
    let type = fileType(url)
    if type == .typeSymbolicLink { return .blocked("destination is a symlink") }
    let resolved = RunningCopies.normalized(resolvedPath(path))
    let matches = targets.filter { $0.matches(resolved) }
    guard !matches.isEmpty else { return .blocked("destination is outside the folders this app owns") }
    if type == .typeDirectory { return .blocked("destination is a folder") }
    // Missing folders are only created inside an owned folder (or the owned folder itself): the nearest folder
    // that exists must be inside the matched target or be the target's parent. A file target needs its parent.
    var ancestor = URL(fileURLWithPath: resolvedPath(path)).deletingLastPathComponent()
    while ancestor.path != "/", fileType(ancestor) == nil { ancestor.deleteLastPathComponent() }
    let nearest = RunningCopies.normalized(ancestor.path)
    let creatable = matches.filter { target in
        switch target.kind {
        case .file:
            return nearest == RunningCopies.normalized(URL(fileURLWithPath: resolvedPath(path)).deletingLastPathComponent().path)
        case .folder, .records:
            let parent = RunningCopies.normalized(URL(fileURLWithPath: target.path).deletingLastPathComponent().path)
            return isInside(nearest, directory: target.path, normalized: true) || nearest == parent
        }
    }
    if creatable.isEmpty { return .blocked("parent folder is missing") }
    return .ok(matches)
}

/// Every desktop-owning copy among the matched targets, once each.
private func desktopOwners(of matches: [RestoreTarget]) -> [AccountCopy] {
    var seen = Set<String>()
    var owners: [AccountCopy] = []
    for target in matches where target.desktop {
        if let owner = target.owner, seen.insert(owner.id).inserted { owners.append(owner) }
    }
    return owners
}

private let escapesSnapshot = "snapshot file escapes the snapshot"

/// Checks the snapshot-side file: no link anywhere from `files/` down to it, its real path inside the real
/// `files/` folder, and a regular file of the recorded size. Returns the reason it must not be used, or nil.
private func snapshotSourceProblem(folder: URL?, entry: SnapshotManifest.Entry) -> String? {
    guard let folder else { return "snapshot file changed" }
    let filesRoot = folder.appendingPathComponent("files", isDirectory: true)
    var current = filesRoot
    if fileType(current) == .typeSymbolicLink { return escapesSnapshot }
    for part in entry.relativeName.split(separator: "/") {
        current.appendPathComponent(String(part))
        if fileType(current) == .typeSymbolicLink { return escapesSnapshot }
    }
    let file = filesRoot.appendingPathComponent(entry.relativeName)
    let realRoot = RunningCopies.normalized(resolvedPath(filesRoot.path))
    let realFile = RunningCopies.normalized(resolvedPath(file.path))
    guard realFile != realRoot, isInside(realFile, directory: realRoot, normalized: true) else { return escapesSnapshot }
    guard fileType(file) == .typeRegular, fileSize(file) == entry.size else { return "snapshot file changed" }
    return nil
}

/// Works out, without writing anything, what restoring `manifest` would do.
///
/// For each entry the destination is its `originalPath`, accepted only through `checkDestination`: absolute,
/// no `..`, not a symlink, and (symlinks resolved) a session record (`local_*.json` directly in a sessions
/// folder), `claude_desktop_config.json`, a CLI folder's `settings.json`, `CLAUDE.md`, `agents/`, `commands/` or `skills/`
/// content, or `config.json` in `supportDir`. Anything else is `blocked`. Further blocks: the snapshot file is
/// reached through a link or leaves `files/` ("snapshot file escapes the snapshot"), is missing or has another
/// size than recorded ("snapshot file changed"), or a write would land in the data folder of a running copy
/// ("copy is running"; an unreadable process list counts as running, and ANY matching running copy blocks). An
/// entry whose bytes already match is `unchanged`, even for a running copy, because nothing is written.
public func planRestore(
    _ manifest: SnapshotManifest,
    accounts: [AccountCopy],
    running: RunningCopies,
    supportDir: URL = Paths.supportDir,
    home: URL = Paths.home
) -> RestorePlan {
    let fm = FileManager.default
    let targets = restoreTargets(accounts: accounts, supportDir: supportDir, home: home)
    var runningCache: [String: Bool] = [:]
    func isRunning(_ copy: AccountCopy) -> Bool {
        if let known = runningCache[copy.id] { return known }
        let value = running.isRunning(copy)
        runningCache[copy.id] = value
        return value
    }

    let changes = manifest.items.map { entry -> RestoreChange in
        let destination = URL(fileURLWithPath: entry.originalPath)
        let snapshotFile = (manifest.folder ?? URL(fileURLWithPath: "/nonexistent-snapshot"))
            .appendingPathComponent("files/\(entry.relativeName)")
        func make(_ action: RestoreAction, _ matches: [RestoreTarget] = []) -> RestoreChange {
            RestoreChange(
                entry: entry, destination: destination, snapshotFile: snapshotFile, action: action,
                account: matches.first?.owner, desktopOwners: desktopOwners(of: matches)
            )
        }

        guard isSafeRelativeName(entry.relativeName) else { return make(.blocked("unsafe name in the snapshot")) }
        let matches: [RestoreTarget]
        switch checkDestination(entry.originalPath, targets: targets) {
        case .blocked(let reason): return make(.blocked(reason))
        case .ok(let found): matches = found
        }
        if let problem = snapshotSourceProblem(folder: manifest.folder, entry: entry) {
            return make(.blocked(problem), matches)
        }

        let action: RestoreAction
        if fm.fileExists(atPath: destination.path) {
            action = fm.contentsEqual(atPath: destination.path, andPath: snapshotFile.path) ? .unchanged : .replace
        } else {
            action = .add
        }
        if action != .unchanged, desktopOwners(of: matches).contains(where: isRunning) {
            return make(.blocked("copy is running"), matches)
        }
        return make(action, matches)
    }
    return RestorePlan(stamp: manifest.stamp, snapshotFolder: manifest.folder, changes: changes, targets: targets)
}

// MARK: - Apply

public struct RestoreResult: Equatable, Sendable {
    public var restored: Int
    /// Blocked and unchanged entries, plus entries given up on at apply time (a copy started, the snapshot changed).
    public var skipped: Int
    public var failed: Int
    /// One line per failure.
    public var errors: [String]
    /// One line per entry that was skipped for a reason other than "unchanged".
    public var notes: [String]

    public init(restored: Int = 0, skipped: Int = 0, failed: Int = 0, errors: [String] = [], notes: [String] = []) {
        self.restored = restored
        self.skipped = skipped
        self.failed = failed
        self.errors = errors
        self.notes = notes
    }
}

/// Writes the plan. Blocked and unchanged entries are never written.
///
/// Before every write the state is read again, so a plan that went stale is still safe:
/// - the destination goes through the full check again (absolute, no `..`, not a symlink, symlinks of its parents
///   resolved and still inside an owned target), so a parent folder swapped for a link writes nothing;
/// - every copy that owns the file must still be closed (`running.isRunning`, which fails closed);
/// - the snapshot file must still be inside the snapshot, unlinked, and match the manifest;
/// - a file that now matches is skipped; a file that now exists is treated as a replace and a missing one as an add.
///
/// A replace calls `backup.backupAndRecordRefresh` and `backup.finish()` BEFORE writing, so an undo knows the
/// original. An add writes, then `recordAdded` and `finish()`. Writes copy to a temp sibling and rename.
/// One failing entry is counted and the run goes on.
/// - Throws: `SnapshotError.snapshotUnreadable` when there is something to write but the snapshot folder is gone.
public func applyRestore(_ plan: RestorePlan, backup: BackupSession, running: RunningCopies) throws -> RestoreResult {
    let fm = FileManager.default
    if !plan.pending.isEmpty {
        var isDirectory: ObjCBool = false
        guard let folder = plan.snapshotFolder,
              fm.fileExists(atPath: folder.appendingPathComponent("files").path, isDirectory: &isDirectory), isDirectory.boolValue
        else {
            throw SnapshotError.snapshotUnreadable(
                path: plan.snapshotFolder?.path ?? plan.stamp, reason: "the snapshot's files folder is missing"
            )
        }
    }

    var result = RestoreResult()
    for change in plan.changes {
        let entry = change.entry
        let path = entry.originalPath
        switch change.action {
        case .blocked(let reason):
            result.skipped += 1
            result.notes.append("blocked \(path): \(reason)")
            continue
        case .unchanged:
            result.skipped += 1
            continue
        case .add, .replace:
            break
        }

        func skip(_ reason: String) {
            result.skipped += 1
            result.notes.append("skipped \(path): \(reason)")
        }
        guard isSafeRelativeName(entry.relativeName) else {
            skip("unsafe name in the snapshot")
            continue
        }
        let matches: [RestoreTarget]
        switch checkDestination(path, targets: plan.targets) {
        case .blocked(let reason):
            skip(reason)
            continue
        case .ok(let found):
            matches = found
        }
        if let owner = desktopOwners(of: matches).first(where: { running.isRunning($0) }) {
            skip("\(owner.label) is running")
            continue
        }
        if let problem = snapshotSourceProblem(folder: plan.snapshotFolder, entry: entry) {
            skip(problem)
            continue
        }
        // Built from the snapshot folder here, not taken from the plan.
        guard let folder = plan.snapshotFolder else { continue }
        let snapshotFile = folder.appendingPathComponent("files/\(entry.relativeName)")
        let destination = URL(fileURLWithPath: path)

        let exists = fileType(destination) != nil
        if exists, fm.contentsEqual(atPath: path, andPath: snapshotFile.path) {
            result.skipped += 1
            continue
        }
        if exists {
            do {
                try backup.backupAndRecordRefresh(destination)
                try backup.finish()
                try restore(backup: snapshotFile, over: destination)
                result.restored += 1
            } catch {
                result.failed += 1
                result.errors.append("\(path): \(error.localizedDescription)")
            }
        } else {
            do {
                try restore(backup: snapshotFile, over: destination)
            } catch {
                result.failed += 1
                result.errors.append("\(path): \(error.localizedDescription)")
                continue
            }
            backup.recordAdded(destination)
            do {
                try backup.finish()
                result.restored += 1
            } catch {
                result.failed += 1
                result.errors.append("\(path): restored, but the undo record could not be saved: \(error.localizedDescription)")
            }
        }
    }
    return result
}
