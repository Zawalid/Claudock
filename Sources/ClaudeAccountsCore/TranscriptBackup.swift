import Foundation

// Incremental backup of the CLI transcripts (`<cli folder>/projects`, about 18 GB of `.jsonl` files on the
// author's machine) to a folder the user picks, such as an external drive.
//
// Rules:
// - Files are mirrored to `<destination>/projects/<path relative to the source>`.
// - Only regular files are copied. Symlinks and other non-regular files are skipped and counted; `.DS_Store`
//   is skipped silently.
// - The source is never written to or deleted from. Nothing is ever deleted in the destination either: the
//   backup only adds and updates files, so a file that is gone from the source stays in the backup.
// - A file is "new" when it is missing at the destination and "changed" when its size differs or the source
//   modification date is newer than the copy's by more than 2 seconds (exFAT and FAT drives round dates).
//   Every copy gets the source's modification date, which makes a second run copy nothing.
// - Each file is written to `<final path>.partial-<uuid>` in the same folder, verified by size, given the
//   source's modification date and renamed into place, so a changed file is replaced atomically and a crash
//   or a full disk never leaves a half-written file under a real name.
// - The destination folder itself must exist and be writable; the tool never creates it. It only creates
//   folders below it, one component at a time, each checked to be a real folder and not a link.
// - A run holds `flock` on `<destination>/projects/.claude-accounts.lock` (never deleted) from before the
//   leftover cleanup to its end; a second run on the same destination throws `.backupAlreadyRunning`.

// MARK: - Errors, plan, result

public enum TranscriptError: Error, Equatable, LocalizedError {
    case sourceMissing
    case destinationMissing
    case destinationInsideSource
    case sourceInsideDestination
    case destinationNotWritable
    case backupAlreadyRunning
    case notEnoughSpace(needed: Int64, available: Int64)

    public var errorDescription: String? {
        switch self {
        case .sourceMissing:
            "The transcripts folder does not exist or is not a folder; nothing was copied."
        case .destinationMissing:
            "The backup destination does not exist or is not a folder (is the drive connected?); nothing was copied."
        case .destinationInsideSource:
            "The backup destination is inside the transcripts folder, which would copy the backup into itself; nothing was copied."
        case .sourceInsideDestination:
            "The transcripts folder is inside the backup destination; choose a destination outside it. Nothing was copied."
        case .destinationNotWritable:
            "The backup destination is not writable, or its \"projects\" folder is a link or not a folder; nothing was copied."
        case .backupAlreadyRunning:
            "Another backup to this destination is already running; nothing was changed."
        case .notEnoughSpace(let needed, let available):
            "Not enough space on the backup destination: \(needed) bytes needed including a 1 GiB margin, \(available) available."
        }
    }
}

public enum TranscriptChange: Equatable, Sendable {
    case new
    case changed
}

/// One file that a run would copy.
public struct TranscriptItem: Equatable, Sendable {
    /// Slash-separated path below the source folder, and below `<destination>/projects`.
    public var relativePath: String
    public var size: Int64
    public var change: TranscriptChange

    public init(relativePath: String, size: Int64, change: TranscriptChange) {
        self.relativePath = relativePath
        self.size = size
        self.change = change
    }
}

/// What `runTranscriptBackup` would do. Made by `planTranscriptBackup`, which writes nothing.
public struct TranscriptPlan: Equatable, Sendable {
    /// The transcripts folder with links resolved.
    public var source: URL
    /// The destination folder with links resolved. Files go to `<destination>/projects/...`.
    public var destination: URL
    /// The new and changed files, sorted by path.
    public var items: [TranscriptItem]
    /// The bytes the items add up to.
    public var totalBytes: Int64
    public var newCount: Int
    public var changedCount: Int
    public var unchangedCount: Int
    /// Symlinks and other non-regular files that were left out.
    public var skippedLinks: Int
    /// Source files named like this tool's own partial files (`*.partial-<uuid>`), which are never copied.
    public var skippedPartials: Int
    /// Things the scan could not read (for example a folder without permission); the plan is then incomplete.
    public var warnings: [String]
    /// Folders below the destination that hold this `projects` folder; empty for Main's.
    public var subfolder: [String]

    public var destinationProjects: URL {
        subfolder.reduce(destination) { $0.appendingPathComponent($1, isDirectory: true) }
            .appendingPathComponent(transcriptFolderName, isDirectory: true)
    }

    public init(
        source: URL, destination: URL, items: [TranscriptItem], totalBytes: Int64, newCount: Int,
        changedCount: Int, unchangedCount: Int, skippedLinks: Int, warnings: [String], skippedPartials: Int = 0,
        subfolder: [String] = []
    ) {
        self.source = source
        self.destination = destination
        self.items = items
        self.totalBytes = totalBytes
        self.newCount = newCount
        self.changedCount = changedCount
        self.unchangedCount = unchangedCount
        self.skippedLinks = skippedLinks
        self.skippedPartials = skippedPartials
        self.warnings = warnings
        self.subfolder = subfolder
    }
}

public struct TranscriptResult: Equatable, Sendable {
    public var copied: Int
    public var skippedUnchanged: Int
    public var failed: Int
    public var bytesCopied: Int64
    public var cancelled: Bool
    /// One line per failed file, starting with its relative path.
    public var errors: [String]

    public init(
        copied: Int = 0, skippedUnchanged: Int = 0, failed: Int = 0, bytesCopied: Int64 = 0,
        cancelled: Bool = false, errors: [String] = []
    ) {
        self.copied = copied
        self.skippedUnchanged = skippedUnchanged
        self.failed = failed
        self.bytesCopied = bytesCopied
        self.cancelled = cancelled
        self.errors = errors
    }
}

/// Knobs of the copy loop. The defaults are what the tool uses; tests lower the thresholds and replace the writer.
public struct TranscriptCopyOptions {
    /// Files larger than this are copied in chunks, with a cancel check and a progress report after each chunk.
    public var bigFileBytes: Int64 = transcriptBigFileBytes
    /// The read and write size. Also the size of the one buffer a run allocates.
    public var chunkBytes: Int = transcriptChunkBytes
    /// Writes the whole buffer to the file descriptor, or throws. Tests inject failures such as a full disk.
    public var writer: (Int32, UnsafeRawBufferPointer) throws -> Void = writeAll
    /// Makes ONE folder (never parents) and tolerates it already existing. Tests inject failures such as a full disk.
    public var makeFolder: (String) throws -> Void = makeOneFolder

    public init() {}
}

/// The folder name below the destination that holds the mirrored transcripts.
public let transcriptFolderName = "projects"
/// Held with `flock` for the whole run, in `<destination>/projects`. Never deleted, never copied from the source.
public let transcriptLockName = ".claude-accounts.lock"
public let transcriptBigFileBytes: Int64 = 64 * 1024 * 1024
public let transcriptChunkBytes: Int = 8 * 1024 * 1024
/// Free space that must remain after the copy.
let transcriptSpaceMargin: Int64 = 1024 * 1024 * 1024
/// Source dates newer than this many seconds count as changed (FAT and exFAT round dates).
private let transcriptDateTolerance: TimeInterval = 2

// MARK: - Planning

/// Compares `source` with `<destination>/<subfolder>/projects` and lists what a run would copy. Writes nothing.
///
/// - Parameter availableSpace: Free space on the destination volume; nil skips the space check.
/// - Throws: `.sourceMissing`; `.destinationMissing` (the destination folder must already exist);
///   `.destinationInsideSource` and `.sourceInsideDestination` (decided on resolved paths, so links cannot
///   hide a recursive copy); `.destinationNotWritable` (also when `<destination>/projects` exists as a link or
///   a file); `.notEnoughSpace` when the volume has less than the bytes to copy plus 1 GiB.
public func planTranscriptBackup(
    source: URL,
    destination: URL,
    subfolder: [String] = [],
    availableSpace: (URL) -> Int64? = availableCapacity
) throws -> TranscriptPlan {
    let roots = try validateTranscriptRoots(source: source, destination: destination, subfolder: subfolder)
    let destinationProjects = ([roots.destination] + subfolder + [transcriptFolderName]).joined(separator: "/")

    let warnings = WarningList()
    var items: [TranscriptItem] = []
    var totalBytes: Int64 = 0
    var newCount = 0
    var changedCount = 0
    var unchangedCount = 0
    var skippedLinks = 0
    var skippedPartials = 0

    let enumerator = FileManager.default.enumerator(
        at: URL(fileURLWithPath: roots.source, isDirectory: true),
        includingPropertiesForKeys: nil,
        options: [],
        errorHandler: { url, error in
            warnings.add("cannot read \(url.path): \(describe(error))")
            return true
        }
    )
    let prefixLength = roots.source.count + (roots.source == "/" ? 0 : 1)
    while let url = enumerator?.nextObject() as? URL {
        guard let info = lstatInfo(url.path) else {
            warnings.add("cannot read \(url.path)")
            continue
        }
        switch info.kind {
        case .directory:
            continue
        case .regular:
            break
        case .link, .other:
            skippedLinks += 1
            continue
        }
        let name = url.lastPathComponent
        if name == ".DS_Store" || name == transcriptLockName { continue }
        if isPartialName(name) {
            skippedPartials += 1
            continue
        }
        let relative = String(url.path.dropFirst(prefixLength))

        let change: TranscriptChange?
        if let existing = lstatInfo(destinationProjects + "/" + relative) {
            if existing.kind != .regular
                || existing.size != info.size
                || info.modified - existing.modified > transcriptDateTolerance
            {
                change = .changed
            } else {
                change = nil
            }
        } else {
            change = .new
        }
        guard let change else {
            unchangedCount += 1
            continue
        }
        switch change {
        case .new: newCount += 1
        case .changed: changedCount += 1
        }
        totalBytes += info.size
        items.append(TranscriptItem(relativePath: relative, size: info.size, change: change))
    }
    items.sort { $0.relativePath < $1.relativePath }

    if !items.isEmpty, let available = availableSpace(URL(fileURLWithPath: roots.destination, isDirectory: true)) {
        let needed = totalBytes + transcriptSpaceMargin
        if available < needed { throw TranscriptError.notEnoughSpace(needed: needed, available: available) }
    }
    return TranscriptPlan(
        source: URL(fileURLWithPath: roots.source, isDirectory: true),
        destination: URL(fileURLWithPath: roots.destination, isDirectory: true),
        items: items, totalBytes: totalBytes, newCount: newCount, changedCount: changedCount,
        unchangedCount: unchangedCount, skippedLinks: skippedLinks, warnings: warnings.all,
        skippedPartials: skippedPartials, subfolder: subfolder
    )
}

private final class WarningList: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

/// Resolved source and destination paths, after every check that does not depend on the files.
private struct TranscriptRoots {
    var source: String
    var destination: String
}

private func validateTranscriptRoots(source: URL, destination: URL, subfolder: [String]) throws -> TranscriptRoots {
    guard let sourceInfo = statInfo(source.path), sourceInfo.kind == .directory, let sourceReal = resolvedPath(source.path)
    else { throw TranscriptError.sourceMissing }
    guard let destinationInfo = statInfo(destination.path), destinationInfo.kind == .directory,
          let destinationReal = resolvedPath(destination.path)
    else { throw TranscriptError.destinationMissing }
    if path(destinationReal, isInsideOrEqualTo: sourceReal) { throw TranscriptError.destinationInsideSource }
    if path(sourceReal, isInsideOrEqualTo: destinationReal) { throw TranscriptError.sourceInsideDestination }
    guard access(destinationReal, W_OK) == 0 else { throw TranscriptError.destinationNotWritable }
    // `<destination>/<subfolder>/projects` is ours to fill, so each of these must be a real folder when it exists.
    var holder = destinationReal
    for component in subfolder {
        guard isSafeRelativePath(component), !component.contains("/") else { throw TranscriptError.destinationNotWritable }
        holder += "/" + component
        if let info = lstatInfo(holder), info.kind != .directory { throw TranscriptError.destinationNotWritable }
    }
    if let projects = lstatInfo(holder + "/" + transcriptFolderName) {
        guard projects.kind == .directory, access(holder + "/" + transcriptFolderName, W_OK) == 0
        else { throw TranscriptError.destinationNotWritable }
    }
    return TranscriptRoots(source: sourceReal, destination: destinationReal)
}

private func path(_ child: String, isInsideOrEqualTo parent: String) -> Bool {
    if child == parent { return true }
    return child.hasPrefix(parent == "/" ? "/" : parent + "/")
}

// MARK: - Running

/// Copies the plan's items. See the file header for the rules.
///
/// - `isCancelled` is asked before each file and, for files over `options.bigFileBytes`, between chunks.
///   A cancelled run stops, removes the partial file of the file it was in, and returns with `cancelled`.
/// - `progress` receives `(bytesDone, bytesTotal)` after each file and, for big files, after each chunk.
/// - A file that cannot be copied (unreadable, a read or write error, a link inside the destination folders)
///   is counted in `failed` with a line in `errors`; its partial file is removed and the run goes on.
/// - A source that changes size or date while it is being copied (a live session appending to it) is
///   retried once, then counted as failed with a note that the next run will pick it up.
/// - Partial files left by an earlier crash (`*.partial-<uuid>` below `<destination>/projects`) are removed first.
///
/// - Throws: the destination errors of `planTranscriptBackup` (checked again); `.backupAlreadyRunning` when another
///   run holds the lock; `.notEnoughSpace` the moment a write or a folder creation reports that the disk is full.
///   Files already copied stay; the next run continues from there.
@discardableResult
public func runTranscriptBackup(
    _ plan: TranscriptPlan,
    progress: (Int64, Int64) -> Void,
    isCancelled: () -> Bool,
    options: TranscriptCopyOptions = TranscriptCopyOptions()
) throws -> TranscriptResult {
    let roots = try validateTranscriptRoots(source: plan.source, destination: plan.destination, subfolder: plan.subfolder)
    let projects = ([roots.destination] + plan.subfolder + [transcriptFolderName]).joined(separator: "/")
    func diskFullError(done: Int64) -> TranscriptError {
        .notEnoughSpace(
            needed: max(plan.totalBytes - done, 0) + transcriptSpaceMargin,
            available: availableCapacity(at: URL(fileURLWithPath: roots.destination)) ?? 0
        )
    }

    // The projects folder is made below the real destination, one checked level at a time, then the run takes the
    // lock. Both come before the leftover cleanup, so two backups never clean up under each other.
    let lock: Int32
    do {
        var holder = roots.destination
        for component in plan.subfolder {
            holder += "/" + component
            try makeVerifiedFolder(holder, make: options.makeFolder)
        }
        try makeVerifiedFolder(projects, make: options.makeFolder)
        lock = open(projects + "/" + transcriptLockName, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard lock >= 0 else { throw posixFailure() }
    } catch {
        throw isDiskFull(error) ? diskFullError(done: 0) : TranscriptError.destinationNotWritable
    }
    defer { close(lock) }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
        if errno == EWOULDBLOCK { throw TranscriptError.backupAlreadyRunning }
        throw TranscriptError.destinationNotWritable
    }
    removeLeftoverPartials(in: projects)

    var result = TranscriptResult(skippedUnchanged: plan.unchangedCount)
    guard !plan.items.isEmpty else { return result }

    var checkedFolders = Set<String>()
    var done: Int64 = 0
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(options.chunkBytes, 1), alignment: 16)
    defer { buffer.deallocate() }

    for item in plan.items {
        if isCancelled() {
            result.cancelled = true
            break
        }
        let sourcePath = roots.source + "/" + item.relativePath
        let finalPath = projects + "/" + item.relativePath
        var failure: String?
        var copiedBytes: Int64 = 0
        do {
            guard isSafeRelativePath(item.relativePath) else { throw CopyFailure.message("not a path inside the transcripts folder") }
            // Folders are made one component at a time, each checked to be a real folder before the next is made,
            // so a link inside the backup can never lead a mkdir (or the copy) out of the destination.
            var folder = projects
            for component in item.relativePath.split(separator: "/").dropLast() {
                folder += "/" + component
                if checkedFolders.contains(folder) { continue }
                try makeVerifiedFolder(folder, make: options.makeFolder)
                checkedFolders.insert(folder)
            }
            let partialPath = finalPath + ".partial-" + UUID().uuidString
            var attempt = 1
            while true {
                do {
                    copiedBytes = try copyOneFile(
                        from: sourcePath, to: finalPath, via: partialPath, options: options, buffer: buffer,
                        isCancelled: isCancelled,
                        report: { progress(done + $0, plan.totalBytes) }
                    )
                    break
                } catch CopyFailure.sourceChanged where attempt == 1 {
                    attempt += 1
                } catch CopyFailure.sourceChanged {
                    throw CopyFailure.message(
                        "the file changed while it was being copied; it will be picked up by the next run"
                    )
                }
            }
        } catch CopyFailure.cancelled {
            result.cancelled = true
            break
        } catch {
            if isDiskFull(error) { throw diskFullError(done: done) }
            failure = describe(error)
        }
        if let failure {
            result.failed += 1
            result.errors.append("\(item.relativePath): \(failure)")
            done += item.size
        } else {
            result.copied += 1
            result.bytesCopied += copiedBytes
            done += copiedBytes
        }
        progress(done, plan.totalBytes)
    }
    return result
}

private enum CopyFailure: Error {
    case cancelled
    case sourceChanged
    case message(String)
}

/// Copies one file through its partial path and renames it into place. Removes the partial file on any failure.
/// Returns the number of bytes copied.
private func copyOneFile(
    from sourcePath: String,
    to finalPath: String,
    via partialPath: String,
    options: TranscriptCopyOptions,
    buffer: UnsafeMutableRawPointer,
    isCancelled: () -> Bool,
    report: (Int64) -> Void
) throws -> Int64 {
    let input = open(sourcePath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard input >= 0 else { throw posixFailure() }
    defer { close(input) }
    var before = stat()
    guard fstat(input, &before) == 0 else { throw posixFailure() }
    guard before.st_mode & S_IFMT == S_IFREG else { throw CopyFailure.message("not a regular file any more") }

    let output = open(partialPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
    guard output >= 0 else { throw posixFailure() }
    var outputOpen = true
    var finished = false
    defer {
        if outputOpen { close(output) }
        if !finished { unlink(partialPath) }
    }

    let isBig = Int64(before.st_size) > options.bigFileBytes
    var total: Int64 = 0
    // Read no more than the size seen at the start, so a file that a live session keeps appending to cannot
    // keep the loop going; the check after the loop notices the growth and the file is retried.
    let expected = Int64(before.st_size)
    while total < expected {
        if isBig, total > 0, isCancelled() { throw CopyFailure.cancelled }
        let count = read(input, buffer, Int(min(Int64(max(options.chunkBytes, 1)), expected - total)))
        if count < 0 {
            if errno == EINTR { continue }
            throw posixFailure()
        }
        if count == 0 { break }
        try options.writer(output, UnsafeRawBufferPointer(start: buffer, count: count))
        total += Int64(count)
        if isBig { report(total) }
    }
    guard fsync(output) == 0 else { throw posixFailure() }

    // The source must be exactly what was read: same size and date as when the copy began.
    var after = stat()
    guard fstat(input, &after) == 0 else { throw posixFailure() }
    if total != Int64(before.st_size) || after.st_size != before.st_size
        || after.st_mtimespec.tv_sec != before.st_mtimespec.tv_sec
        || after.st_mtimespec.tv_nsec != before.st_mtimespec.tv_nsec
    {
        throw CopyFailure.sourceChanged
    }
    var written = stat()
    guard fstat(output, &written) == 0 else { throw posixFailure() }
    guard Int64(written.st_size) == total else {
        throw CopyFailure.message("the copy is \(written.st_size) bytes but the source is \(total)")
    }

    // The copy keeps the source's date and permissions; that is what makes the next run see it as unchanged.
    let times = [before.st_mtimespec, before.st_mtimespec]
    guard futimens(output, times) == 0 else { throw posixFailure() }
    guard fchmod(output, before.st_mode & 0o777) == 0 else { throw posixFailure() }
    outputOpen = false
    guard close(output) == 0 else { throw posixFailure() }
    guard rename(partialPath, finalPath) == 0 else { throw posixFailure() }
    finished = true
    return total
}

/// Writes the whole buffer, repeating on short writes and interrupted calls.
func writeAll(_ descriptor: Int32, _ buffer: UnsafeRawBufferPointer) throws {
    var offset = 0
    while offset < buffer.count {
        let count = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
        if count < 0 {
            if errno == EINTR { continue }
            throw posixFailure()
        }
        offset += count
    }
}

private func removeLeftoverPartials(in projects: String) {
    guard let info = lstatInfo(projects), info.kind == .directory else { return }
    let enumerator = FileManager.default.enumerator(
        at: URL(fileURLWithPath: projects, isDirectory: true), includingPropertiesForKeys: nil, options: [],
        errorHandler: { _, _ in true }
    )
    while let url = enumerator?.nextObject() as? URL {
        guard isPartialName(url.lastPathComponent), let entry = lstatInfo(url.path), entry.kind == .regular else { continue }
        unlink(url.path)
    }
}

/// `<something>.partial-<uuid>`, exactly what a run names its temporary files.
func isPartialName(_ name: String) -> Bool {
    guard let range = name.range(of: ".partial-", options: .backwards), range.lowerBound > name.startIndex else { return false }
    return UUID(uuidString: String(name[range.upperBound...])) != nil
}

private func isSafeRelativePath(_ relative: String) -> Bool {
    guard !relative.isEmpty, !relative.hasPrefix("/"), relative != transcriptLockName else { return false }
    return !relative.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
}

/// `mkdir` of exactly one folder; an existing one is fine.
func makeOneFolder(_ path: String) throws {
    if mkdir(path, 0o755) != 0, errno != EEXIST { throw posixFailure() }
}

/// Makes the one folder at `path` (its parent is already verified) and requires it to be a real folder, not a link.
private func makeVerifiedFolder(_ path: String, make: (String) throws -> Void) throws {
    try make(path)
    guard let info = lstatInfo(path), info.kind == .directory else {
        throw CopyFailure.message("a folder in the destination is a link or not a folder, so nothing was written below it")
    }
}

// MARK: - Low level helpers

private enum EntryKind { case regular, directory, link, other }

private struct EntryInfo {
    var kind: EntryKind
    var size: Int64
    /// Seconds since 1970, with the fraction.
    var modified: TimeInterval
}

private func entryInfo(from st: stat) -> EntryInfo {
    let kind: EntryKind
    switch st.st_mode & S_IFMT {
    case S_IFREG: kind = .regular
    case S_IFDIR: kind = .directory
    case S_IFLNK: kind = .link
    default: kind = .other
    }
    return EntryInfo(
        kind: kind, size: Int64(st.st_size),
        modified: TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000
    )
}

/// What is at `path` itself, not following a final link. Nil when there is nothing.
private func lstatInfo(_ path: String) -> EntryInfo? {
    var st = stat()
    return lstat(path, &st) == 0 ? entryInfo(from: st) : nil
}

/// What `path` leads to, following links.
private func statInfo(_ path: String) -> EntryInfo? {
    var st = stat()
    return stat(path, &st) == 0 ? entryInfo(from: st) : nil
}

private func resolvedPath(_ path: String) -> String? {
    guard let pointer = realpath(path, nil) else { return nil }
    defer { free(pointer) }
    return String(cString: pointer)
}

private func posixFailure() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}

/// A full disk in any of its forms: a POSIX error, or the Cocoa and NSPOSIX errors Foundation wraps it in.
func isDiskFull(_ error: Error) -> Bool {
    if let posix = error as? POSIXError { return posix.code == .ENOSPC || posix.code == .EDQUOT }
    let ns = error as NSError
    if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteOutOfSpaceError { return true }
    if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOSPC) || ns.code == Int(EDQUOT) { return true }
    if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isDiskFull(underlying) }
    return false
}

private func describe(_ error: Error) -> String {
    if let posix = error as? POSIXError { return String(cString: strerror(posix.code.rawValue)) }
    if case CopyFailure.message(let text) = error { return text }
    return error.localizedDescription
}
