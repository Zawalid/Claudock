import Darwin
import Foundation

// Performing a rename. Every step is written to the run's record before it is done, so a failure, or a crash, can be
// walked back. Nothing is deleted.

/// One thing a rename did.
public enum RenameStep: Codable, Equatable, Sendable {
    case moved(from: String, to: String)
    /// Text added at the end of a file.
    case appended(file: String, line: String)
    /// A file whose paths were changed; `backup` is the copy taken before.
    case rewrote(file: String, backup: String)
    case removedMember(file: String, path: [String], key: String, raw: String)
    case added(file: String, path: [String], key: String?, raw: String)
}

public struct RenameRecord: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case running, done, undone }

    public var stamp: String
    public var date: Date
    public var request: RenameRequest
    public var state: State
    public var steps: [RenameStep]
    /// Kept to walk the steps back.
    public var mapping: PathMapping
    public var worktrees: [String]
}

public struct RenameOutcome: Equatable, Sendable {
    public var record: RenameRecord
    /// Files that still hold the old path.
    public var leftBehind: [String]
    /// The command to run by hand when git could not be told.
    public var gitProblem: String?
    /// Memory notes of a reconnected folder kept under another name.
    public var keptBeside: [String]
}

/// A rename that stopped, and what became of it.
public struct RenameFailure: Error, LocalizedError {
    public var reason: String
    /// What could not be put back.
    public var left: [String]
    /// Where the copies of the changed files are.
    public var copies: String

    public var errorDescription: String? {
        left.isEmpty
            ? "\(reason). Everything was put back as it was."
            : "\(reason). Some of it could not be put back: \(left.joined(separator: ", ")). Copies of the changed files are in \(copies)."
    }
}

public func performRename(_ plan: RenamePlan, world: RenameWorld, now: Date = Date(), git: GitRunner = systemGit) throws -> RenameOutcome {
    let session = try BackupSession(root: renamesRoot(world.supportDir), label: "rename", now: now)
    var run = RenameRun(
        session: session, mapping: plan.mapping,
        record: RenameRecord(
            stamp: session.stamp, date: now, request: plan.request, state: .running, steps: [],
            mapping: plan.mapping, worktrees: plan.worktrees
        )
    )
    do {
        try run.save()
        try run.perform(plan)
    } catch {
        let left = walkBack(run.record.steps, mapping: plan.mapping)
        // Nothing left to do: the record is not listed, and its copies stay.
        if left.isEmpty { try? FileManager.default.removeItem(at: recordURL(world.supportDir, run.record.stamp)) }
        throw RenameFailure(reason: error.localizedDescription, left: left, copies: session.directory.path)
    }

    var gitProblem: String?
    if !plan.worktrees.isEmpty {
        let inner = innerWorktrees(plan.worktrees, of: plan.request.old).map { plan.mapping.map($0) ?? $0 }
        gitProblem = repairWorktrees(at: URL(fileURLWithPath: plan.request.new, isDirectory: true), worktrees: inner, git: git)
    }
    let left = leftovers(plan, world: world)
    run.record.state = .done
    try run.save()
    return RenameOutcome(record: run.record, leftBehind: left, gitProblem: gitProblem, keptBeside: [])
}

private func innerWorktrees(_ worktrees: [String], of folder: String) -> [String] {
    worktrees.filter { $0 != folder && isFolder($0, orInside: folder) }
}

// MARK: - Undoing

/// The record with `stamp`, when it can be undone.
private func undoable(_ stamp: String, world: RenameWorld) throws -> RenameRecord {
    let records = renameRecords(in: world.supportDir)
    guard let record = records.first(where: { $0.stamp == stamp }) else { throw RenameRefusal.unreadable(stamp) }
    switch record.state {
    case .undone: throw RenameRefusal.alreadyUndone
    case .running: throw RenameRefusal.unfinished
    case .done: break
    }
    let renamed = records.contains {
        $0.state == .done && ($0.date, $0.stamp) > (record.date, record.stamp) && isFolder(record.request.new, orInside: $0.request.old)
    }
    if renamed { throw RenameRefusal.renamedSince(record.request.new) }
    return record
}

/// What undoing would change, so that what has to be closed can be asked for first.
public func undoPlan(stamp: String, world: RenameWorld, git: GitRunner = systemGit) throws -> RenamePlan {
    let record = try undoable(stamp, world: world)
    return try planRename(RenameRequest(kind: .rename, old: record.request.new, new: record.request.old), in: world, git: git)
}

/// Renames the folder back, so that what was made since goes back with it.
public func undoRename(stamp: String, world: RenameWorld, git: GitRunner = systemGit) throws -> RenameOutcome {
    var record = try undoable(stamp, world: world)
    var outcome = try performRename(try undoPlan(stamp: stamp, world: world, git: git), world: world, git: git)
    // Settings entries that the rename folded into the renamed one come back.
    for case .removedMember(let file, let path, let key, let raw) in record.steps {
        let target = record.mapping.reversed.map(file) ?? file
        try rewriteFile(target) { try JSONText($0).adding(raw, key: key, at: path) }
    }
    // The rename back is how this is done, not a rename of its own to list.
    try FileManager.default.removeItem(at: recordURL(world.supportDir, outcome.record.stamp))
    record.state = .undone
    try writeJSONAtomically(record, to: recordURL(world.supportDir, record.stamp))
    outcome.record = record
    return outcome
}

/// Walks back a rename that was interrupted.
public func putBack(stamp: String, world: RenameWorld, git: GitRunner = systemGit) throws {
    guard let record = renameRecords(in: world.supportDir).first(where: { $0.stamp == stamp }), record.state == .running else {
        throw RenameRefusal.alreadyUndone
    }
    let left = walkBack(record.steps, mapping: record.mapping)
    guard left.isEmpty else {
        throw RenameFailure(reason: "The rename could not be put back", left: left,
                            copies: recordURL(world.supportDir, stamp).deletingLastPathComponent().path)
    }
    if !record.worktrees.isEmpty {
        _ = repairWorktrees(at: URL(fileURLWithPath: record.request.old, isDirectory: true),
                            worktrees: innerWorktrees(record.worktrees, of: record.request.old), git: git)
    }
    try FileManager.default.removeItem(at: recordURL(world.supportDir, stamp))
}

/// The records of the renames made, newest first.
public func renameRecords(in supportDir: URL) -> [RenameRecord] {
    let root = renamesRoot(supportDir)
    let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    return names.compactMap { name -> RenameRecord? in
        guard let data = try? Data(contentsOf: recordURL(supportDir, name)) else { return nil }
        return try? JSONDecoder().decode(RenameRecord.self, from: data)
    }.sorted { ($0.date, $0.stamp) > ($1.date, $1.stamp) }
}

func renamesRoot(_ supportDir: URL) -> URL { supportDir.appendingPathComponent("renames", isDirectory: true) }

func recordURL(_ supportDir: URL, _ stamp: String) -> URL {
    renamesRoot(supportDir).appendingPathComponent(stamp, isDirectory: true).appendingPathComponent("record.json")
}

/// One rename being performed.
struct RenameRun {
    let session: BackupSession
    let mapping: PathMapping
    var record: RenameRecord

    func save() throws {
        try writeJSONAtomically(record, to: session.directory.appendingPathComponent("record.json"))
    }

    /// Writes `step` to the record. Call it before doing what it says.
    mutating func note(_ step: RenameStep) throws {
        record.steps.append(step)
        try save()
    }

    mutating func perform(_ plan: RenamePlan) throws {
        if plan.request.kind == .rename { try move(plan.request.old, to: plan.request.new) }
        for folder in plan.moves where !folder.merges { try move(folder.from, to: folder.to) }
        for transcript in plan.transcripts { try relocate(mapping.map(transcript) ?? transcript) }
        for file in plan.files { try rewrite(mapping.map(file) ?? file, collisions: .replaceExisting) }
        for history in plan.histories { try rewriteLines(history) }
    }

    /// Moves a file or folder. A change of capitals only goes through another name, as the disk may see one item.
    mutating func move(_ from: String, to: String) throws {
        guard from != to else { return }
        if from.lowercased() == to.lowercased() {
            let between = to + ".renaming-\(UUID().uuidString.prefix(8))"
            try step(from, to: between)
            try step(between, to: to)
        } else {
            try step(from, to: to)
        }
    }

    private mutating func step(_ from: String, to: String) throws {
        try note(.moved(from: from, to: to))
        try FileManager.default.moveItem(atPath: from, toPath: to)
    }

    /// Tells a moved conversation where it is now, in the line Claude writes for that itself.
    mutating func relocate(_ transcript: String) throws {
        let url = URL(fileURLWithPath: transcript)
        guard let folder = recordedFolder(of: url).flatMap(mapping.map) else { return }
        let id = url.deletingPathExtension().lastPathComponent
        try append(relocationLine(folder, id: id), to: transcript)
    }

    mutating func append(_ line: String, to file: String) throws {
        let handle = try FileHandle(forUpdating: URL(fileURLWithPath: file))
        defer { try? handle.close() }
        var text = line
        let size = try handle.seekToEnd()
        if size > 0 {
            try handle.seek(toOffset: size - 1)
            if try handle.read(upToCount: 1) != Data([0x0A]) { text = "\n" + text }
        }
        try note(.appended(file: file, line: text))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    mutating func rewrite(_ file: String, collisions: KeyCollision) throws {
        let target = realPath(file)
        var removed: [RemovedMember] = []
        let mapping = self.mapping
        func text(_ data: Data) throws -> Data {
            let result = try JSONText(data).rewriting(mapping, collisions: collisions)
            removed = result.removed
            return result.data
        }
        let before = try Data(contentsOf: URL(fileURLWithPath: target))
        guard try text(before) != before else { return }
        try note(.rewrote(file: target, backup: try session.copy(URL(fileURLWithPath: target))))
        try rewriteFile(target, transform: text)
        for member in removed {
            try note(.removedMember(file: target, path: member.path, key: member.key, raw: member.raw))
        }
    }

    mutating func rewriteLines(_ file: String) throws {
        let target = realPath(file)
        try note(.rewrote(file: target, backup: try session.copy(URL(fileURLWithPath: target))))
        try rewriteFile(target) { rewritingLines($0, mapping).data }
    }
}

func relocationLine(_ folder: String, id: String) -> String {
    let quoted = { String(decoding: JSONText.encoded($0), as: UTF8.self) }
    return "{\"type\":\"relocated\",\"relocatedCwd\":\(quoted(folder)),\"sessionId\":\(quoted(id))}\n"
}

/// Replaces a file's content with what `transform` makes of it, keeping its permissions, and starting over when the
/// file changed meanwhile. `file` must not be a link.
func rewriteFile(_ file: String, transform: (Data) throws -> Data) throws {
    let url = URL(fileURLWithPath: file)
    for _ in 0..<5 {
        let before = try Data(contentsOf: url)
        let after = try transform(before)
        if try replace(url, with: after, ifStill: before) { return }
    }
    throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "\(file) kept changing while it was being rewritten"])
}

private func replace(_ url: URL, with data: Data, ifStill before: Data) throws -> Bool {
    let fm = FileManager.default
    let temporary = url.path + ".renaming-\(UUID().uuidString.prefix(8))"
    let permissions = try fm.attributesOfItem(atPath: url.path)[.posixPermissions]
    guard fm.createFile(atPath: temporary, contents: data, attributes: permissions.map { [.posixPermissions: $0] }) else {
        throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "\(url.path) cannot be written"])
    }
    // The temporary file is this function's own.
    var keep = true
    defer { if keep { try? fm.removeItem(atPath: temporary) } }
    guard try Data(contentsOf: url) == before else { return false }
    guard rename(temporary, url.path) == 0 else {
        throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "\(url.path) cannot be written: \(String(cString: strerror(errno)))"])
    }
    keep = false
    return true
}

// MARK: - Putting back

/// Walks the steps backwards. Returns what could not be put back; a step that was never done is not one.
func walkBack(_ steps: [RenameStep], mapping: PathMapping) -> [String] {
    let fm = FileManager.default
    var left: [String] = []
    for step in steps.reversed() {
        do {
            switch step {
            case .moved(let from, let to):
                if fm.fileExists(atPath: to), !fm.fileExists(atPath: from) { try fm.moveItem(atPath: to, toPath: from) }
            case .appended(let file, let line):
                try takeBack(line, from: file, mapping: mapping)
            case .rewrote(let file, let backup):
                try restore(file, from: backup, mapping: mapping)
            case .added(let file, let path, let key, let raw):
                try rewriteFile(file) { try JSONText($0).removing(raw, key: key, at: path) }
            case .removedMember:
                break
            }
        } catch {
            switch step {
            case .moved(_, let to): left.append(to)
            case .appended(let file, _), .rewrote(let file, _), .added(let file, _, _, _): left.append(file)
            case .removedMember: break
            }
        }
    }
    return left
}

private func takeBack(_ line: String, from file: String, mapping: PathMapping) throws {
    let url = URL(fileURLWithPath: file)
    let data = try Data(contentsOf: url)
    let added = Data(line.utf8)
    if data.suffix(added.count) == added {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(data.count - added.count))
    } else if data.range(of: added) != nil, let folder = lastRelocation(in: data).flatMap(mapping.reversed.map) {
        // Written to since: the old folder is said again rather than cutting what came after.
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(relocationLine(folder, id: url.deletingPathExtension().lastPathComponent).utf8))
    }
}

/// The copy taken before, unless the file has been written since; then only its paths are turned back.
private func restore(_ file: String, from backup: String, mapping: PathMapping) throws {
    let now = try Data(contentsOf: URL(fileURLWithPath: file))
    let before = try Data(contentsOf: URL(fileURLWithPath: backup))
    guard now != before else { return }
    let lines = file.hasSuffix(".jsonl")
    let written = lines
        ? rewritingLines(before, mapping).data
        : try JSONText(before).rewriting(mapping, collisions: .replaceExisting).data
    try rewriteFile(file) { data in
        if data == written { return before }
        return lines
            ? rewritingLines(data, mapping.reversed).data
            : try JSONText(data).rewriting(mapping.reversed, collisions: .replaceExisting).data
    }
}

// MARK: - Checking

/// Files that still hold an old path: those the rename changed, and the other JSON files directly in each Claude and
/// app folder, which are read only.
func leftovers(_ plan: RenamePlan, world: RenameWorld) -> [String] {
    let fm = FileManager.default
    var out: [String] = []
    var checked: Set<String> = []
    func check(_ path: String) {
        guard checked.insert(realPath(path)).inserted, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return }
        let held = path.hasSuffix(".jsonl")
            ? rewritingLines(data, plan.mapping).changed
            : (try? JSONText(data).rewriting(plan.mapping, collisions: .replaceExisting).changed) ?? 0
        if held > 0 { out.append(path) }
    }
    for path in plan.files { check(plan.mapping.map(path) ?? path) }
    for path in plan.histories { check(path) }
    for folder in world.configFolders.map(\.path) + world.dataFolders.map(\.path) {
        for name in ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).sorted() where name.hasSuffix(".json") {
            check(folder + "/" + name)
        }
    }
    for move in plan.moves where fm.fileExists(atPath: move.from) && move.from.lowercased() != move.to.lowercased() {
        out.append(move.from)
    }
    return out
}
