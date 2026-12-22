import Foundation

/// One Desktop session index record (`local_<uuid>.json`).
///
/// Only the fields the sync logic needs are lifted out. A write reads the file again, so it copies the record with
/// every other key untouched.
public struct SessionRecord: Sendable {
    /// File name inside the org folder, for example `local_abc.json`.
    public let fileName: String
    /// `local_...` id of the Desktop session.
    public let sessionId: String
    /// Id of the Claude Code conversation (the transcript file name without `.jsonl`).
    public let cliSessionId: String
    /// Working folder, empty when the record has none.
    public let cwd: String
    public let title: String?
    public let isArchived: Bool
    /// Absent means a local session.
    public let envScopeId: String?
    public let worktreePath: String?
    /// `spawnedFrom.sessionId`: the Desktop session this one was started from.
    public let spawnedFromSessionId: String?
    /// Milliseconds since the epoch, 0 when absent.
    public let lastActivityAt: Int

    public init(
        fileName: String,
        sessionId: String,
        cliSessionId: String,
        cwd: String,
        title: String?,
        isArchived: Bool,
        envScopeId: String?,
        worktreePath: String?,
        spawnedFromSessionId: String?,
        lastActivityAt: Int
    ) {
        self.fileName = fileName
        self.sessionId = sessionId
        self.cliSessionId = cliSessionId
        self.cwd = cwd
        self.title = title
        self.isArchived = isArchived
        self.envScopeId = envScopeId
        self.worktreePath = worktreePath
        self.spawnedFromSessionId = spawnedFromSessionId
        self.lastActivityAt = lastActivityAt
    }
}

private func nonEmptyString(_ value: Any?) -> String? {
    guard let string = value as? String, !string.isEmpty else { return nil }
    return string
}

/// Reads every `local_*.json` directly inside `dir`. Never throws: anything that cannot be used
/// is returned in `skipped` with a reason, sorted by file name.
public func readRecords(
    in dir: URL
) -> (records: [SessionRecord], skipped: [(file: String, reason: String)]) {
    let entries = (try? FileManager.default.contentsOfDirectory(
        at: dir,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
    )) ?? []
    let files = entries
        .filter { $0.lastPathComponent.hasPrefix("local_") && $0.pathExtension == "json" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }

    var records: [SessionRecord] = []
    var skipped: [(file: String, reason: String)] = []
    for file in files {
        let found = recordFile(at: file)
        if let record = found.record { records.append(record) } else { skipped.append((file.lastPathComponent, found.skipped)) }
    }
    return (records, skipped)
}

/// What one record file holds. The app looks at every record several times in one pass, and there are thousands of
/// them, so each is parsed once and remembered while the file stays the same one.
struct RecordFile: Sendable {
    var record: SessionRecord?
    /// Why there is no record.
    var skipped = ""
    /// The file is a JSON object, and which of the two ids it names.
    var isObject = false
    var hasSessionId = false
    var hasCliSessionId = false
}

private let recordFiles = Remembered<RecordFile>()

func recordFile(at url: URL) -> RecordFile {
    recordFiles.value(for: url.path) { autoreleasepool { parseRecord(at: url) } }
}

private func parseRecord(at url: URL) -> RecordFile {
    guard let data = try? Data(contentsOf: url) else { return RecordFile(skipped: "could not read file") }
    guard let object = try? JSONSerialization.jsonObject(with: data) else { return RecordFile(skipped: "not valid JSON") }
    guard let raw = object as? [String: Any] else { return RecordFile(skipped: "JSON is not an object") }
    var found = RecordFile(isObject: true)
    found.hasSessionId = nonEmptyString(raw["sessionId"]) != nil
    found.hasCliSessionId = nonEmptyString(raw["cliSessionId"]) != nil
    guard let sessionId = nonEmptyString(raw["sessionId"]) else {
        found.skipped = "missing sessionId"
        return found
    }
    guard let cliSessionId = nonEmptyString(raw["cliSessionId"]) else {
        found.skipped = "missing cliSessionId"
        return found
    }
    let spawnedFrom = raw["spawnedFrom"] as? [String: Any]
    found.record = SessionRecord(
        fileName: url.lastPathComponent,
        sessionId: sessionId,
        cliSessionId: cliSessionId,
        cwd: (raw["cwd"] as? String) ?? "",
        title: raw["title"] as? String,
        isArchived: (raw["isArchived"] as? Bool) ?? false,
        envScopeId: envScope(raw["envScopeId"]),
        worktreePath: nonEmptyString(raw["worktreePath"]),
        spawnedFromSessionId: nonEmptyString(spawnedFrom?["sessionId"]),
        lastActivityAt: (raw["lastActivityAt"] as? NSNumber)?.intValue ?? 0
    )
    return found
}

/// The record's environment scope. Absent or JSON null reads as nil (local); a value that is present but not a
/// string reads as a scope that is not local, so a record of an unknown shape is never treated as local.
private func envScope(_ value: Any?) -> String? {
    guard let value, !(value is NSNull) else { return nil }
    return (value as? String) ?? "unrecognised envScopeId"
}

/// Answers the two filesystem questions eligibility needs, so tests can stub them.
public struct EligibilityContext: Sendable {
    /// Does a transcript exist for this `cliSessionId`?
    public var transcriptExists: @Sendable (String) -> Bool
    /// Does this working folder exist?
    public var dirExists: @Sendable (String) -> Bool

    public init(
        transcriptExists: @escaping @Sendable (String) -> Bool,
        dirExists: @escaping @Sendable (String) -> Bool
    ) {
        self.transcriptExists = transcriptExists
        self.dirExists = dirExists
    }

    /// Checks the real disk: folders through `FileManager`, transcripts through
    /// `<home>/.claude/projects/*/<cliSessionId>.jsonl`.
    public static func live(home: URL = Paths.home) -> EligibilityContext {
        let projects = home.appendingPathComponent(".claude/projects", isDirectory: true)
        // Listed once and again when something is added or removed: it is asked for every record there is.
        let listed = Remembered<[URL]>()
        return EligibilityContext(
            transcriptExists: { cliSessionId in
                // The id becomes a file name, so refuse anything that could leave the project folder.
                guard !cliSessionId.isEmpty, !cliSessionId.contains("/") else { return false }
                let folders = listed.value(for: projects.resolvingSymlinksInPath().path) {
                    (try? FileManager.default.contentsOfDirectory(
                        at: projects,
                        includingPropertiesForKeys: nil,
                        options: [.skipsHiddenFiles]
                    )) ?? []
                }
                return folders.contains {
                    FileManager.default.fileExists(
                        atPath: $0.appendingPathComponent("\(cliSessionId).jsonl").path
                    )
                }
            },
            dirExists: { path in
                guard !path.isEmpty else { return false }
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
                    && isDirectory.boolValue
            }
        )
    }
}

/// Rules shared by eligible sessions and spawn parents: not archived, local, folder and transcript exist.
private func isUsable(_ record: SessionRecord, _ context: EligibilityContext) -> Bool {
    guard !record.isArchived else { return false }
    guard record.envScopeId == nil || record.envScopeId == "builtin_local" else { return false }
    guard !record.cwd.isEmpty, context.dirExists(record.cwd) else { return false }
    return context.transcriptExists(record.cliSessionId)
}

/// A record the sync mirrors on its own account: usable and not in a scratch folder. A session in a git
/// worktree is mirrored too: its folder is an ordinary folder on this Mac, and `isUsable` already
/// requires it (the session's `cwd`) to exist, so a removed worktree is not mirrored.
public func isEligible(_ record: SessionRecord, _ context: EligibilityContext) -> Bool {
    guard isUsable(record, context) else { return false }
    return !record.cwd.contains("scratch-workspaces")
}

/// File names of every record to mirror: the eligible ones, plus the sessions they were spawned
/// from, transitively. A parent only needs to be usable (it may live in a scratch folder), and a parent
/// that is not usable ends the chain.
public func wantedSet(_ all: [SessionRecord], _ context: EligibilityContext) -> Set<String> {
    var wanted = Set<String>()
    var pending: [SessionRecord] = []
    for record in all where isEligible(record, context) {
        wanted.insert(record.fileName)
        pending.append(record)
    }
    while let record = pending.popLast() {
        guard let parentId = record.spawnedFromSessionId else { continue }
        for parent in all
        where parent.sessionId == parentId && !wanted.contains(parent.fileName) && isUsable(parent, context) {
            wanted.insert(parent.fileName)
            pending.append(parent)
        }
    }
    return wanted
}

/// Values worked out from a file or folder, kept while it is the same one, unchanged: same place on disk, size and time.
final class Remembered<Value: Sendable>: @unchecked Sendable {
    private struct Mark: Equatable {
        var node: UInt64
        var size: Int64
        var seconds: Int
        var nanoseconds: Int
    }

    private let lock = NSLock()
    private var values: [String: (mark: Mark, value: Value)] = [:]

    func value(for path: String, make: () -> Value) -> Value {
        var info = stat()
        guard stat(path, &info) == 0 else { return make() }
        let mark = Mark(
            node: info.st_ino, size: info.st_size, seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec
        )
        if let held = lock.withLock({ values[path] }), held.mark == mark { return held.value }
        let value = make()
        lock.withLock { values[path] = (mark, value) }
        return value
    }
}
