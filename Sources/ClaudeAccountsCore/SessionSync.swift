import Foundation

/// What a sync from one copy to another would do.
public struct SyncPlan {
    /// Source records the destination does not have yet.
    public var adds: [SessionRecord]
    /// Source records the destination has, where the source conversation is newer and different.
    public var refreshes: [SessionRecord]
    /// True when the destination copy is running (or that could not be ruled out), so nothing may be written.
    public var skippedBecauseRunning: Bool
    /// The source sessions folder the plan was made from. Apply reads from exactly this folder.
    public var sourceDir: URL?
    /// The destination sessions folder the plan was made for. Apply writes into exactly this folder.
    public var destinationDir: URL?

    public init(
        adds: [SessionRecord] = [],
        refreshes: [SessionRecord] = [],
        skippedBecauseRunning: Bool = false,
        sourceDir: URL? = nil,
        destinationDir: URL? = nil
    ) {
        self.adds = adds
        self.refreshes = refreshes
        self.skippedBecauseRunning = skippedBecauseRunning
        self.sourceDir = sourceDir
        self.destinationDir = destinationDir
    }
}

/// What `applySessionSync` did.
public struct SessionSyncResult: Equatable {
    /// Files written: adds plus refreshes.
    public var written: Int
    /// Items that threw (a vanished source file, a failed copy or write). The run continued after each.
    public var failed: Int
    /// One message per failure.
    public var errors: [String]
    /// Items left alone on purpose at apply time (no transcript any more, source not a regular file).
    public var skipped: [String]

    public init(written: Int = 0, failed: Int = 0, errors: [String] = [], skipped: [String] = []) {
        self.written = written
        self.failed = failed
        self.errors = errors
        self.skipped = skipped
    }
}

/// The only keys a refresh copies from the source record; everything else in the destination stays.
private let pointerFields = ["cliSessionId", "priorCliSessionIds", "lastAssistantCliSessionId", "lastActivityAt"]

private func isRegularFile(_ url: URL) -> Bool {
    // attributesOfItem does not follow symlinks, so a symlink reports `.typeSymbolicLink`.
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeRegular
}

/// Works out what `to` needs so it lists the sessions `from` has. Reads only; never writes.
///
/// A copy that is not signed in (no sessions folder) on either side gives an empty plan with nil folders.
/// The folders it resolved are pinned in the plan.
public func planSessionSync(
    from: AccountCopy,
    to: AccountCopy,
    ctx: EligibilityContext,
    running: RunningCopies
) -> SyncPlan {
    var plan = SyncPlan(skippedBecauseRunning: running.isRunning(to))
    plan.sourceDir = resolveSessionsDir(for: from)
    plan.destinationDir = resolveSessionsDir(for: to)
    guard let sourceDir = plan.sourceDir, let destinationDir = plan.destinationDir else { return plan }
    let source = readRecords(in: sourceDir).records
    let destination = Dictionary(
        readRecords(in: destinationDir).records.map { ($0.fileName, $0) },
        uniquingKeysWith: { first, _ in first }
    )
    let wanted = wantedSet(source, ctx)
    let fm = FileManager.default
    for record in source where wanted.contains(record.fileName) {
        guard isRegularFile(sourceDir.appendingPathComponent(record.fileName)) else { continue }
        if let existing = destination[record.fileName] {
            if record.cliSessionId != existing.cliSessionId && record.lastActivityAt > existing.lastActivityAt {
                plan.refreshes.append(record)
            }
        } else if !fm.fileExists(atPath: destinationDir.appendingPathComponent(record.fileName).path) {
            // A file that exists but could not be read is left alone too.
            plan.adds.append(record)
        }
    }
    return plan
}

/// Writes a plan into the folders pinned in it and returns what happened.
///
/// - Throws `SessionSyncError.notSignedIn` when the plan has no source or destination folder, or one no
///   longer exists. Per-item problems never throw; they are counted in the result.
/// - The destination's running state is checked again right before writing; when it is running (or the
///   check fails) nothing is written. The source may be running.
/// - Every item is re-checked against the current disk: the source record is read again, an item whose
///   transcript is gone or whose source is not a regular file is skipped, and a refresh only happens
///   while the destination still has an older, different conversation.
/// - An add copies the source file byte for byte, and only when the destination file does not exist.
/// - A refresh backs the destination file up first, then rewrites it with only the four pointer fields
///   taken from the current source record.
/// - Crash safety: the manifest is rewritten with `backup.finish()` after each recorded item (after the
///   copy for an add, before the write for a refresh), so everything written so far can be undone even if
///   the process dies mid-run. The caller must still call `finish()` in a `defer` at the end of the run.
public func applySessionSync(
    _ plan: SyncPlan,
    from: AccountCopy,
    to: AccountCopy,
    ctx: EligibilityContext,
    backup: BackupSession,
    running: RunningCopies
) throws -> SessionSyncResult {
    let fm = FileManager.default
    func existingDirectory(_ url: URL?) -> URL? {
        guard let url else { return nil }
        var isDirectory: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue ? url : nil
    }
    guard let sourceDir = existingDirectory(plan.sourceDir) else { throw SessionSyncError.notSignedIn(from.label) }
    guard let destinationDir = existingDirectory(plan.destinationDir) else { throw SessionSyncError.notSignedIn(to.label) }
    var result = SessionSyncResult()
    if plan.skippedBecauseRunning || running.isRunning(to) { return result }

    func fail(_ name: String, _ error: Error) {
        result.failed += 1
        result.errors.append("\(name): \(error.localizedDescription)")
    }

    /// The current source record, or nil (with a note in `skipped`) when it must be left alone.
    func currentSource(_ name: String) throws -> [String: Any]? {
        let url = sourceDir.appendingPathComponent(name)
        // Throws when the file is gone, which counts as a failure rather than a skip.
        let type = try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        guard type == .typeRegular else {
            result.skipped.append("\(name): source is not a regular file")
            return nil
        }
        let data = try Data(contentsOf: url)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cli = object["cliSessionId"] as? String, !cli.isEmpty
        else { throw SessionSyncError.unusableSource(name) }
        guard ctx.transcriptExists(cli) else {
            result.skipped.append("\(name): transcript no longer exists")
            return nil
        }
        return object
    }

    for record in plan.adds {
        let name = record.fileName
        guard isPlainFileName(name) else { continue }
        let target = destinationDir.appendingPathComponent(name)
        do {
            if fm.fileExists(atPath: target.path) { continue }
            guard try currentSource(name) != nil else { continue }
            try fm.copyItem(at: sourceDir.appendingPathComponent(name), to: target)
            backup.recordAdded(target)
            result.written += 1
            try backup.finish()
        } catch {
            fail(name, error)
        }
    }

    for record in plan.refreshes {
        let name = record.fileName
        guard isPlainFileName(name) else { continue }
        let target = destinationDir.appendingPathComponent(name)
        do {
            guard let source = try currentSource(name) else { continue }
            guard let data = try? Data(contentsOf: target),
                  var current = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { continue }
            let sourceCli = source["cliSessionId"] as? String
            let sourceActivity = (source["lastActivityAt"] as? NSNumber)?.intValue ?? 0
            let currentActivity = (current["lastActivityAt"] as? NSNumber)?.intValue ?? 0
            guard current["cliSessionId"] as? String != sourceCli, sourceActivity > currentActivity else { continue }

            for key in pointerFields {
                if let value = source[key] { current[key] = value }
            }
            let updated = try JSONSerialization.data(
                withJSONObject: current,
                options: [.sortedKeys, .withoutEscapingSlashes]
            )
            try backup.backupAndRecordRefresh(target)
            try backup.finish()
            try updated.write(to: target, options: .atomic)
            result.written += 1
        } catch {
            fail(name, error)
        }
    }
    return result
}

public enum SessionSyncError: Error, Equatable, LocalizedError {
    case notSignedIn(String)
    case unusableSource(String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn(let label):
            return "\(label) has no sessions folder yet. Sign in to that copy first."
        case .unusableSource(let name):
            return "\(name) in the source is not a readable session record any more."
        }
    }
}

/// A record file name taken from a plan must stay inside the sessions folder.
private func isPlainFileName(_ name: String) -> Bool {
    !name.isEmpty && !name.contains("/") && name != "." && name != ".."
}
