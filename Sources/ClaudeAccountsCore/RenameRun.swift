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
    /// Every folder, when many were reconnected at once.
    public var batch: [RenameRequest]? = nil
    /// What was left for the person to do, kept so that Activity can still say it.
    public var leftBehind: [String]? = nil
    public var gitProblem: String? = nil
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
    let collisions = KeyCollision.for(plan.request.kind)
    var run = RenameRun(
        session: session, mapping: plan.mapping,
        record: RenameRecord(
            stamp: session.stamp, date: now, request: plan.request, state: .running, steps: [],
            mapping: plan.mapping, worktrees: plan.worktrees, batch: plan.batch.isEmpty ? nil : plan.batch
        )
    )
    var kept: [String] = []
    do {
        try run.save()
        kept = try plan.batch.isEmpty ? run.perform(plan) : run.performBatch(plan)
    } catch {
        var stopped = run.record
        let (left, remaining, kept) = walkBack(run.record.steps, mapping: plan.mapping, collisions: collisions) { remaining, kept in
            stopped.steps = remaining
            stopped.stayed(kept)
            try? writeJSONAtomically(stopped, to: recordURL(world.supportDir, stopped.stamp))
        }
        // Nothing left to do: the record is not listed, and its copies stay.
        if left.isEmpty {
            try? FileManager.default.removeItem(at: recordURL(world.supportDir, run.record.stamp))
        } else {
            run.record.steps = remaining
            run.record.stayed(kept)
            try? run.save()
        }
        throw RenameFailure(reason: error.localizedDescription, left: left + kept, copies: session.directory.path)
    }

    let folders = plan.batch.isEmpty ? [plan.request.new] : plan.batch.map(\.new)
    // Repositories before the worktrees moved on their own, which need theirs to be found.
    func isRepository(_ folder: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder + "/.git", isDirectory: &directory) && directory.boolValue
    }
    let gitProblem = repairRepositories(
        in: folders.filter(isRepository) + folders.filter { !isRepository($0) }, mapping: plan.mapping, git: git
    )
    // With many, a new path can be another's old one, so only what was put aside and left is looked for.
    let left = plan.batch.isEmpty ? leftovers(plan, world: world) : run.stayed + leftAside(plan)
    run.record.state = .done
    run.record.leftBehind = left.isEmpty ? nil : left
    run.record.gitProblem = gitProblem
    try run.save()
    return RenameOutcome(record: run.record, leftBehind: left, gitProblem: gitProblem, keptBeside: kept)
}

/// A rename that stopped part way over either path has to be put back before anything else touches them.
func checkNothingStopped(_ request: RenameRequest, world: RenameWorld) throws {
    func overlap(_ one: String, _ other: String) -> Bool { isFolder(one, orInside: other) || isFolder(other, orInside: one) }
    for record in renameRecords(in: world.supportDir) where record.state == .running {
        let theirs = (record.batch ?? [record.request]).flatMap { [$0.old, $0.new] }
        if [request.old, request.new].contains(where: { path in theirs.contains { overlap(path, $0) } }) {
            throw RenameRefusal.interrupted((record.request.old as NSString).lastPathComponent)
        }
    }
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
    let moved = record.batch ?? [record.request]
    for request in moved { try checkNothingStopped(request, world: world) }
    let later = records.filter { $0.state == .done && ($0.date, $0.stamp) > (record.date, record.stamp) }
        .flatMap { $0.batch ?? [$0.request] }
    if let request = moved.first(where: { one in later.contains { isFolder(one.new, orInside: $0.old) } }) {
        throw RenameRefusal.renamedSince(request.new)
    }
    return record
}

/// What undoing would change, so that what has to be closed can be asked for first.
public func undoPlan(stamp: String, world: RenameWorld, git: GitRunner = systemGit) throws -> RenamePlan {
    let record = try undoable(stamp, world: world)
    // Nothing is worked out again for a reconnect: the old folder is not there, and the record says what to take back.
    if record.request.kind == .reconnect { return takingBack(record, world: world) }
    return try planRename(RenameRequest(kind: .rename, old: record.request.new, new: record.request.old), in: world, git: git)
}

/// Renames the folder back, so that what was made since goes back with it. A reconnect has no folder to rename:
/// what it moved goes back, and what was made since stays.
public func undoRename(stamp: String, world: RenameWorld, git: GitRunner = systemGit) throws -> RenameOutcome {
    try undoRename(stamp: stamp, world: world, git: git) { _ in }
}

/// `stepped` is told after each step a reconnect takes back, before that is written down.
func undoRename(
    stamp: String, world: RenameWorld, git: GitRunner, stepped: ([RenameStep]) throws -> Void
) throws -> RenameOutcome {
    var record = try undoable(stamp, world: world)
    if record.request.kind == .reconnect {
        if let name = taken(record.steps) { throw RenameRefusal.takenSince(name) }
        // Said before anything moves, and after each step, so that dying part way leaves only Put it back to do.
        let url = recordURL(world.supportDir, record.stamp)
        var going = record
        going.state = .running
        try writeJSONAtomically(going, to: url)
        going.leftBehind = nil
        let (left, remaining, kept) = try walkBack(record.steps, mapping: record.mapping, collisions: .keepExisting) { remaining, kept in
            try stepped(remaining)
            going.steps = remaining
            going.stayed(kept)
            try? writeJSONAtomically(going, to: url)
        }
        guard left.isEmpty else {
            // Part of it is back: the rest is what Put it back has to do.
            record.state = .running
            record.steps = remaining
            record.leftBehind = going.leftBehind
            record.stayed(kept)
            try writeJSONAtomically(record, to: recordURL(world.supportDir, record.stamp))
            throw RenameFailure(reason: "The reconnect could not be fully undone", left: left,
                                copies: recordURL(world.supportDir, stamp).deletingLastPathComponent().path)
        }
        record.state = .undone
        record.leftBehind = kept.isEmpty ? nil : kept
        try writeJSONAtomically(record, to: url)
        return RenameOutcome(record: record, leftBehind: kept, gitProblem: nil, keptBeside: [])
    }
    var outcome = try performRename(try undoPlan(stamp: stamp, world: world, git: git), world: world, git: git)
    // The folder is back: from here nothing may stop the record saying so.
    record.state = .undone
    record.leftBehind = outcome.record.leftBehind
    record.gitProblem = outcome.record.gitProblem
    try writeJSONAtomically(record, to: recordURL(world.supportDir, record.stamp))
    // The rename back is how this is done, not a rename of its own to list.
    try? FileManager.default.removeItem(at: recordURL(world.supportDir, outcome.record.stamp))
    // Settings entries that the rename folded into the renamed one come back, and what that one gained goes. One
    // that has since been removed is left alone.
    let back = record.mapping.reversed
    func settle(_ file: String, _ change: (JSONText, Data) throws -> Data) {
        guard FileManager.default.fileExists(atPath: file) else { return }
        do {
            try rewriteFile(file) { try change(try JSONText($0), $0) }
        } catch {
            outcome.leftBehind.append(file)
        }
    }
    for step in record.steps.reversed() {
        guard case .added(let file, let path, let key, let raw) = step else { continue }
        let target = path.map { back.map($0) ?? $0 }
        settle(back.map(file) ?? file) { text, data in
            guard text.value(at: target) != nil else { return data }
            let was = try JSONText(Data(raw.utf8)).rewriting(back, collisions: .replaceExisting).data
            return try text.removing(String(decoding: was, as: UTF8.self), key: key, at: target)
        }
    }
    for case .removedMember(let file, let path, let key, let raw) in record.steps {
        settle(back.map(file) ?? file) { text, data in
            guard text.value(at: path) != nil, text.value(at: path + [key]) == nil else { return data }
            return try text.adding(raw, key: key, at: path)
        }
    }
    // Only a note: the undo itself is already recorded.
    if outcome.leftBehind != (record.leftBehind ?? []) {
        record.leftBehind = outcome.leftBehind
        try? writeJSONAtomically(record, to: recordURL(world.supportDir, record.stamp))
    }
    outcome.record = record
    return outcome
}

/// Walks back a rename that was interrupted.
/// What has to be closed before an interrupted rename is put back: the folder may be under either name.
public func putBackPlan(stamp: String, world: RenameWorld) throws -> RenamePlan {
    guard let record = renameRecords(in: world.supportDir).first(where: { $0.stamp == stamp }), record.state == .running else {
        throw RenameRefusal.alreadyUndone
    }
    return takingBack(record, world: world)
}

/// A plan that only says what would write the old values back while a record is walked back.
private func takingBack(_ record: RenameRecord, world: RenameWorld) -> RenamePlan {
    let files = record.steps.compactMap { step -> String? in
        switch step {
        case .rewrote(let file, _), .added(let file, _, _, _): file
        default: nil
        }
    }
    var plan = RenamePlan(
        request: RenameRequest(kind: .reconnect, old: record.request.new, new: record.request.old),
        mapping: record.mapping.reversed, moves: [], files: files, histories: [], transcripts: [], conversations: 0,
        memoryNotes: 0, worktrees: record.worktrees, rulesLeft: [],
        holdingApps: world.dataFolders.filter { data in files.contains { isFolder($0, orInside: realPath(data.path)) } }.map(\.account)
    )
    plan.batch = record.batch ?? []
    return plan
}

/// Returns the conversations that stayed where they were, newer ones having their names.
@discardableResult
public func putBack(stamp: String, world: RenameWorld, git: GitRunner = systemGit) throws -> [String] {
    guard let record = renameRecords(in: world.supportDir).first(where: { $0.stamp == stamp }), record.state == .running else {
        throw RenameRefusal.alreadyUndone
    }
    var going = record
    let (left, remaining, kept) = walkBack(record.steps, mapping: record.mapping, collisions: .for(record.request.kind)) { remaining, kept in
        going.steps = remaining
        going.stayed(kept)
        try? writeJSONAtomically(going, to: recordURL(world.supportDir, stamp))
    }
    // With what an earlier try left where it was.
    going.stayed(kept)
    let stayed = going.leftBehind ?? []
    guard left.isEmpty else {
        var record = going
        record.steps = remaining
        try writeJSONAtomically(record, to: recordURL(world.supportDir, stamp))
        throw RenameFailure(reason: "The rename could not be put back", left: left,
                            copies: recordURL(world.supportDir, stamp).deletingLastPathComponent().path)
    }
    _ = repairRepositories(in: record.request.old, mapping: record.mapping.reversed, git: git)
    if stayed.isEmpty {
        try FileManager.default.removeItem(at: recordURL(world.supportDir, stamp))
    } else {
        // Kept in Activity, where what stayed can still be read.
        var record = record
        record.state = .undone
        record.leftBehind = stayed
        try writeJSONAtomically(record, to: recordURL(world.supportDir, stamp))
    }
    return stayed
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

extension RenameRecord {
    /// Adds what had to stay, once each.
    mutating func stayed(_ paths: [String]) {
        let all = (leftBehind ?? []) + paths.filter { !(leftBehind ?? []).contains($0) }
        leftBehind = all.isEmpty ? nil : all
    }
}

/// One rename being performed.
struct RenameRun {
    let session: BackupSession
    let mapping: PathMapping
    var record: RenameRecord
    /// What was not moved because the new place had it already.
    var stayed: [String] = []

    func save() throws {
        try writeJSONAtomically(record, to: session.directory.appendingPathComponent("record.json"))
    }

    /// Writes `step` to the record. Call it before doing what it says.
    mutating func note(_ step: RenameStep) throws {
        record.steps.append(step)
        try save()
    }

    mutating func perform(_ plan: RenamePlan) throws -> [String] {
        let fm = FileManager.default
        if plan.request.kind == .rename { try move(plan.request.old, to: plan.request.new) }
        var kept: [String] = []
        let oldName = (plan.request.old as NSString).lastPathComponent
        for folder in plan.moves {
            if folder.merges { kept += try merge(folder, oldName: oldName) } else { try move(folder.from, to: folder.to) }
        }
        for transcript in plan.transcripts {
            let now = mapping.map(transcript) ?? transcript
            // One left in the old folder, its name being taken, is not moved, so not told anything.
            if now != transcript, fm.fileExists(atPath: transcript), !isSameItem(transcript, now) { continue }
            try relocate(now)
        }
        for file in plan.files {
            let now = mapping.map(file) ?? file
            if fm.fileExists(atPath: now) { try rewrite(now, collisions: .for(plan.request.kind)) }
        }
        for history in plan.histories { try rewriteLines(history) }
        return kept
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
        do {
            try FileManager.default.moveItem(atPath: from, toPath: to)
        } catch {
            record.steps.removeLast()
            try? save()
            throw error
        }
    }

    /// Tells a moved conversation where it is now, in the line Claude writes for that itself.
    mutating func relocate(_ transcript: String) throws {
        let url = URL(fileURLWithPath: transcript)
        guard let folder = recordedFolder(of: url).flatMap(mapping.map) else { return }
        let id = url.deletingPathExtension().lastPathComponent
        try keepingDate(of: transcript) { try append(relocationLine(folder, id: id), to: transcript) }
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
        var skipped: [RemovedMember] = []
        let mapping = self.mapping
        func text(_ data: Data) throws -> Data {
            let result = try JSONText(data).rewriting(mapping, collisions: collisions)
            removed = result.removed
            skipped = result.skipped
            return result.data
        }
        let before = try Data(contentsOf: URL(fileURLWithPath: target))
        if try text(before) != before {
            try note(.rewrote(file: target, backup: try session.copy(URL(fileURLWithPath: target))))
            try rewriteFile(target, transform: text)
            for member in removed {
                try note(.removedMember(file: target, path: member.path, key: member.key, raw: member.raw))
            }
        }
        guard (file as NSString).lastPathComponent == ".claude.json" else { return }
        // Where two settings entries become one, the one that stays gains what only the other had.
        switch collisions {
        case .replaceExisting:
            for member in removed where member.path == ["projects"] { try union(member.raw, into: member.key, in: target) }
        case .keepExisting:
            for member in skipped where member.path == ["projects"] { try union(member.raw, into: member.key, in: target) }
        }
    }

    mutating func rewriteLines(_ file: String, skipping: Set<String> = []) throws {
        let target = realPath(file)
        try note(.rewrote(file: target, backup: try session.copy(URL(fileURLWithPath: target))))
        try rewriteFile(target) { rewritingLines($0, mapping, skipping: skipping).data }
    }
}

extension KeyCollision {
    /// Renaming, a settings entry left under the new name gives way. Reconnecting, the folder's own one stays.
    static func `for`(_ kind: RenameRequest.Kind) -> KeyCollision {
        kind == .reconnect ? .keepExisting : .replaceExisting
    }
}

func relocationLine(_ folder: String, id: String) -> String {
    let quoted = { String(decoding: JSONText.encoded($0), as: UTF8.self) }
    return "{\"type\":\"relocated\",\"relocatedCwd\":\(quoted(folder)),\"sessionId\":\(quoted(id))}\n"
}

/// Runs `work` and puts the file's date back. A conversation told where it is now was not carried on, and lists of
/// recent ones go by that date.
private func keepingDate(of file: String, _ work: () throws -> Void) throws {
    let date = try FileManager.default.attributesOfItem(atPath: file)[.modificationDate]
    try work()
    // A date that cannot be put back is no reason to stop part way.
    if let date { try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file) }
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

/// Walks the steps backwards and stops at the first that cannot be taken back, so that what remains is exactly what
/// is still done and another try carries on from there. A step that was never done is not a failure.
///
/// `left` is that step's path and `remaining` the steps still done. `kept` are conversations that stayed where they
/// were because newer ones have their names. `progress` is told what remains and what stayed after each step, so
/// that a crash part way is one more stop to carry on from.
func walkBack(
    _ steps: [RenameStep], mapping: PathMapping, collisions: KeyCollision,
    progress: (_ remaining: [RenameStep], _ kept: [String]) throws -> Void = { _, _ in }
) rethrows -> (left: [String], remaining: [RenameStep], kept: [String]) {
    let fm = FileManager.default
    var asides: Set<String> = []
    var kept: [String] = []
    // Put-aside folders emptied on the way back. `rmdir` only ever removes a folder that holds nothing.
    defer {
        for aside in asides {
            let inner = ((try? fm.subpathsOfDirectory(atPath: aside)) ?? []).sorted { $0.count > $1.count }
            for name in inner { rmdir(aside + "/" + name) }
            rmdir(aside)
        }
    }
    for index in steps.indices.reversed() {
        let step = steps[index]
        var path = ""
        do {
            switch step {
            case .moved(let from, let to):
                path = to
                if let aside = asideFolder(to) { asides.insert(aside) }
                guard fm.fileExists(atPath: to) else { break }
                // What was put aside has a name nothing else takes: still there, it was never moved on.
                if fm.fileExists(atPath: from), asideFolder(from) != nil, asideFolder(to) == nil { break }
                if !fm.fileExists(atPath: from) {
                    try fm.createDirectory(atPath: (from as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    try fm.moveItem(atPath: to, toPath: from)
                } else if !isSameItem(from, to) {
                    // Something new has the name. Claude's history is put together with it, so that none of it is
                    // left where nobody reads it. Anything else is for the person.
                    guard isHistory(from) else { return ([to], Array(steps[...index]), kept) }
                    kept += try fold(to, into: from)
                }
            case .appended(let file, let line):
                path = file
                if fm.fileExists(atPath: file) { try keepingDate(of: file) { try takeBack(line, from: file, mapping: mapping) } }
            case .rewrote(let file, let backup):
                path = file
                if fm.fileExists(atPath: file) { try restore(file, from: backup, mapping: mapping, collisions: collisions) }
            case .added(let file, let at, let key, let raw):
                path = file
                if fm.fileExists(atPath: file) {
                    try rewriteFile(file) { data in
                        let text = try JSONText(data)
                        return text.value(at: at) == nil ? data : try text.removing(raw, key: key, at: at)
                    }
                }
            case .removedMember:
                break
            }
        } catch {
            return ([path], Array(steps[...index]), kept)
        }
        // The last step about a put-aside folder: what is still in it was added to the whole folder since, and goes
        // back under the name Claude reads.
        if case .moved(_, let to) = step, let aside = asideFolder(to), !steps[..<index].contains(where: { earlier in
            if case .moved(_, let to) = earlier { asideFolder(to) == aside } else { false }
        }), fm.fileExists(atPath: aside) {
            do {
                // It was made in the folder's new place, so it goes back there: the old name may be another project's.
                let home = String(aside[..<aside.range(of: ".reorganizing-", options: .backwards)!.lowerBound])
                kept += try fold(aside, into: mapping.map(home) ?? home, leaving: Set(kept)).filter { !kept.contains($0) }
            } catch {
                return ([aside], Array(steps[...index]), kept)
            }
        }
        try progress(Array(steps[..<index]), kept)
    }
    return ([], [], kept)
}

/// Whether `path` is inside a folder Claude files a project's history in, which are named for a full path.
private func isHistory(_ path: String) -> Bool {
    let parts = path.split(separator: "/")
    return zip(parts, parts.dropFirst()).contains { $0 == "projects" && $1.hasPrefix("-") }
}

/// Puts what is at `source` with what is at `target`, replacing nothing. Returns what had to stay.
/// What is in `leaving` was already said to have stayed, and is not moved on.
private func fold(_ source: String, into target: String, leaving: Set<String> = []) throws -> [String] {
    if leaving.contains(source) { return [] }
    let fm = FileManager.default
    var sourceIsFolder: ObjCBool = false, targetIsFolder: ObjCBool = false
    guard fm.fileExists(atPath: source, isDirectory: &sourceIsFolder) else { return [] }
    var made = false
    if !fm.fileExists(atPath: target, isDirectory: &targetIsFolder) {
        // Moved whole, unless something in it has to stay.
        guard leaving.contains(where: { $0.hasPrefix(source + "/") }) else {
            try fm.moveItem(atPath: source, toPath: target)
            return []
        }
        try fm.createDirectory(atPath: target, withIntermediateDirectories: true)
        targetIsFolder = true
        made = true
    }
    // One made here and given nothing goes again; `rmdir` only removes an empty folder.
    defer { if made { rmdir(target) } }
    if sourceIsFolder.boolValue, targetIsFolder.boolValue {
        var kept: [String] = []
        for name in try fm.contentsOfDirectory(atPath: source).sorted() {
            kept += try fold(source + "/" + name, into: target + "/" + name, leaving: leaving)
        }
        rmdir(source)
        return kept
    }
    if fm.contentsEqual(atPath: source, andPath: target) { return [] }
    let name = (source as NSString).lastPathComponent
    guard name.hasSuffix(".md") else { return [source] }
    if name == "MEMORY.md" {
        // Claude's index of the notes: it gains the lines it does not have.
        let now = try String(contentsOfFile: target, encoding: .utf8)
        let have = Set(now.split(separator: "\n").map(String.init))
        let more = try String(contentsOfFile: source, encoding: .utf8).split(separator: "\n").map(String.init)
            .filter { !have.contains($0) }
        if !more.isEmpty {
            let text = now + (now.isEmpty || now.hasSuffix("\n") ? "" : "\n") + more.joined(separator: "\n") + "\n"
            try rewriteFile(target) { _ in Data(text.utf8) }
        }
        return []
    }
    let stem = (target as NSString).deletingPathExtension
    var count = 1
    while fm.fileExists(atPath: "\(stem)-kept-\(count).md") { count += 1 }
    try fm.moveItem(atPath: source, toPath: "\(stem)-kept-\(count).md")
    return []
}

/// The put-aside folder `path` is, or is in.
private func asideFolder(_ path: String) -> String? {
    guard let mark = path.range(of: ".reorganizing-") else { return nil }
    let end = path[mark.upperBound...].firstIndex(of: "/") ?? path.endIndex
    return String(path[..<end])
}

/// What would be in the way of walking all the steps back, found by walking them on paper first: a name that was
/// given up and has something in it again.
private func taken(_ steps: [RenameStep]) -> String? {
    var done: [(from: String, to: String)] = []
    // Where on disk a path of the walked-back state is now; nil when nothing would be there.
    func now(_ path: String) -> String? {
        var path = path
        for move in done.reversed() {
            if isFolder(path, orInside: move.to) { path = move.from + path.dropFirst(move.to.count) }
            else if isFolder(path, orInside: move.from) { return nil }
        }
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }
    for step in steps.reversed() {
        guard case .moved(let from, let to) = step, let source = now(to) else { continue }
        if let other = now(from), !isSameItem(other, source) { return from }
        // Walked back, what was at `to` is at `from`.
        done.append((from: to, to: from))
    }
    return nil
}

private func takeBack(_ line: String, from file: String, mapping: PathMapping) throws {
    let url = URL(fileURLWithPath: file)
    let data = try Data(contentsOf: url)
    let added = Data(line.utf8)
    if data.suffix(added.count) == added {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(data.count - added.count))
    } else if !file.hasSuffix(".jsonl") {
        // A memory index written to since: the added lines go, wherever they are now.
        var gone = line.split(separator: "\n").map(String.init)
        try rewriteFile(file) { now in
            Data(String(decoding: now, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
                .filter { current in
                    guard let index = gone.firstIndex(of: String(current)) else { return true }
                    gone.remove(at: index)
                    return false
                }
                .joined(separator: "\n").utf8)
        }
    } else if data.range(of: added) != nil, lastRelocation(in: data) == lastRelocation(in: added),
              let folder = lastRelocation(in: data).flatMap(mapping.reversed.map) {
        // Written to since: the old folder is said again rather than cutting what came after.
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(relocationLine(folder, id: url.deletingPathExtension().lastPathComponent).utf8))
    }
}

/// The copy taken before, unless the file has been written since. Then only the paths the rename changed are turned
/// back, so that what was added since stays as it is.
private func restore(_ file: String, from backup: String, mapping: PathMapping, collisions: KeyCollision) throws {
    let now = try Data(contentsOf: URL(fileURLWithPath: file))
    let before = try Data(contentsOf: URL(fileURLWithPath: backup))
    guard now != before else { return }
    if file.hasSuffix(".jsonl") {
        func lines(_ data: Data) -> [Data] { data.split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) } }
        let written = rewritingLines(before, mapping).data
        let pairs = zip(lines(written), lines(before)).filter { $0.0 != $0.1 }
        let originals = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
        try rewriteFile(file) { data in
            data == written ? before : Data(lines(data).map { originals[$0] ?? $0 }.joined(separator: [0x0A]))
        }
    } else {
        let written = try JSONText(before).rewriting(mapping, collisions: collisions)
        try rewriteFile(file) { data in
            data == written.data
                ? before
                : try JSONText(data).rewriting(mapping.reversed, collisions: .keepExisting, only: written.places).data
        }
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
            // Reconnecting keeps the old settings entry, so it is not something left behind.
            : (try? JSONText(data).rewriting(plan.mapping, collisions: .for(plan.request.kind)).changed) ?? 0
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
