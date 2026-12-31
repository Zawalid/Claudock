import Foundation

// Working out what a rename would change, or why it cannot be done. Nothing here writes.

public struct FolderMove: Codable, Equatable, Sendable {
    public var from: String
    public var to: String
    /// The destination already exists, so the two are merged.
    public var merges: Bool
    /// The names that move, when the rest of the folder belongs to something else now at that path.
    public var only: [String]? = nil
}

public struct RenamePlan: Equatable, Sendable {
    public var request: RenameRequest
    /// The project, plus each conversation folder that moves.
    public var mapping: PathMapping
    /// Conversation folders.
    public var moves: [FolderMove]
    /// Files that hold a matching value.
    public var files: [String]
    public var histories: [String]
    public var transcripts: [String]
    public var conversations: Int
    public var memoryNotes: Int
    public var worktrees: [String]
    /// Permission rules that hold the old path inside a pattern. They are left as they are.
    public var rulesLeft: [String]
    /// Ids of the accounts whose app data is among `files`.
    public var holdingApps: [String]
    /// Memory notes that both folders have under one name: reconnecting keeps the incoming one under another.
    public var clashingNotes: [String] = []
    /// Every folder of a reorganization. Empty for one folder.
    public var batch: [RenameRequest] = []
    /// Conversations made at a path another folder has taken since, which stay.
    public var strangers: Set<String> = []
    /// Folders that moved and wait, because another that stays is filed under their new name.
    public var held: [String] = []
}

public func planRename(_ request: RenameRequest, in world: RenameWorld, git: GitRunner = systemGit) throws -> RenamePlan {
    var request = request
    // Claude records the folder it really runs in, so one chosen through a link is followed to where it is.
    if request.kind == .reconnect, FileManager.default.fileExists(atPath: request.new) { request.new = realPath(request.new) }
    let old = request.old
    let new = request.new
    try checkNothingStopped(request, world: world)
    try checkFolders(request, world: world)

    // The project's conversation folders, and what they and it become.
    var pairs = [PathMapping.Pair(old: old, new: new)]
    var moves: [FolderMove] = []
    var adopted: [String] = []
    var transcripts: [String] = []
    var notes = 0
    var clashing: [String] = []
    let oldName = encodedFolderName(old)
    let newName = encodedFolderName(new)
    /// Paths that name a conversation folder, under either of its names, however a config folder reaches it.
    func follow(_ name: String, to renamed: String, in store: String) {
        // The same folder may be named through a link, by each config folder.
        for config in world.configFolders where realPath(config.path + "/projects") == store {
            pairs.append(.init(old: config.path + "/projects/" + name, new: config.path + "/projects/" + renamed))
        }
        let from = store + "/" + name
        if !pairs.contains(where: { $0.old == from }) { pairs.append(.init(old: from, new: store + "/" + renamed)) }
    }
    for store in world.projectStores {
        let projects = URL(fileURLWithPath: store, isDirectory: true)
        // Reconnecting, some may have been moved under the new name already. Those only need telling.
        let moved = request.kind == .reconnect ? handMovedFolders(from: old, to: new, in: projects) : []
        let found = try conversationFolders(for: old, in: projects, leaving: Set(moved.map(\.url.lastPathComponent)))
        let atNewName = store + "/" + newName
        if request.kind == .rename, FileManager.default.fileExists(atPath: atNewName),
           !found.contains(where: { isSameItem($0.url.path, atNewName) }) {
            throw RenameRefusal.historyExists(new)
        }
        for folder in found {
            let name = folder.url.lastPathComponent
            let renamed = newName + name.dropFirst(oldName.count)
            // A longer one is shortened by Claude, with an ending that cannot be worked out here.
            guard name.count <= 200, renamed.count <= 200 else { throw RenameRefusal.tooLong }
            let from = store + "/" + name
            let to = store + "/" + renamed
            let merges = FileManager.default.fileExists(atPath: to) && !isSameItem(from, to)
            if merges, request.kind == .rename { throw RenameRefusal.historyExists(new) }
            if from != to { moves.append(FolderMove(from: from, to: to, merges: merges)) }
            transcripts += folder.transcripts.map { from + "/" + $0.lastPathComponent }
            notes += memoryNotes(in: from)
            if merges { clashing += clashingNotes(from + "/memory", to + "/memory") }
            follow(name, to: renamed, in: store)
        }
        for folder in moved {
            let name = folder.url.lastPathComponent
            let path = store + "/" + name
            adopted.append(path)
            transcripts += folder.transcripts.map { path + "/" + $0.lastPathComponent }
            notes += memoryNotes(in: path)
            follow(oldName + name.dropFirst(newName.count), to: name, in: store)
        }
    }
    // With other characters the folder's name is a guess; finding nothing may only mean the guess was wrong.
    if !old.allSatisfy(\.isASCII), transcripts.isEmpty, moves.isEmpty { throw RenameRefusal.unsupportedCharacters }
    let mapping = PathMapping(pairs: pairs, home: world.home.path)

    try checkKnownConversations(under: old, moving: transcripts, world: world)

    // The files that hold one of those paths.
    let needles = Needles(mapping)
    var files: [String] = []
    var holding: [String] = []
    func holds(_ path: String) throws -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { throw RenameRefusal.unreadable(path) }
        guard needles.appear(in: data) else { return false }
        guard let text = try? JSONText(data) else { throw RenameRefusal.unreadable(path) }
        return text.rewriting(mapping, collisions: .replaceExisting).changed > 0
    }
    func add(_ path: String) throws -> Bool {
        guard !files.contains(path), try holds(path) else { return false }
        files.append(path)
        return true
    }
    let project = request.kind == .rename ? old : new
    for config in world.configFolders {
        for path in [config.settings, config.path + "/settings.json", config.path + "/plugins/installed_plugins.json"] {
            _ = try add(path)
        }
    }
    for name in ["settings.json", "settings.local.json"] { _ = try add(project + "/.claude/" + name) }
    _ = try add(project + "/.mcp.json")
    for folder in moves.map(\.from) + adopted {
        for name in ((try? FileManager.default.subpathsOfDirectory(atPath: folder)) ?? []).sorted()
        where name.hasSuffix(".json") && !name.hasPrefix("memory/") {
            _ = try add(folder + "/" + name)
        }
    }
    for data in world.dataFolders {
        var holdsAny = false
        for path in world.appFiles(in: data.path) where try add(path) { holdsAny = true }
        if holdsAny { holding.append(data.account) }
    }

    var histories: [String] = []
    var seen: Set<String> = []
    for config in world.configFolders {
        let path = config.path + "/history.jsonl"
        guard seen.insert(realPath(path)).inserted, FileManager.default.fileExists(atPath: path) else { continue }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { throw RenameRefusal.unreadable(path) }
        if needles.appear(in: data), rewritingLines(data, mapping).changed > 0 { histories.append(path) }
    }

    return RenamePlan(
        request: request, mapping: mapping, moves: moves, files: files, histories: histories, transcripts: transcripts,
        conversations: transcripts.count, memoryNotes: notes,
        worktrees: projectWorktrees(in: project, git: git),
        rulesLeft: permissionRules(naming: old, mapping: mapping, project: project, world: world), holdingApps: holding,
        clashingNotes: clashing.sorted()
    )
}

func clashingNotes(_ incoming: String, _ kept: String) -> [String] {
    let fm = FileManager.default
    return ((try? fm.subpathsOfDirectory(atPath: incoming)) ?? []).filter { name in
        var isDirectory: ObjCBool = false
        return name != "MEMORY.md" && fm.fileExists(atPath: incoming + "/" + name, isDirectory: &isDirectory)
            && !isDirectory.boolValue && fm.fileExists(atPath: kept + "/" + name)
            && !fm.contentsEqual(atPath: incoming + "/" + name, andPath: kept + "/" + name)
    }
}

// MARK: - What has to be closed

public enum RenameBlocker: Equatable, Sendable {
    case app(accountId: String)
    case session(folder: String, inTerminal: Bool)
}

/// What is running that would write the old path back: the apps whose data holds it, and every Claude Code session
/// in the project, in the folder it became, or in any worktree of its repository.
public func renameBlockers(
    _ plan: RenamePlan, world: RenameWorld, lister: any ProcessLister, processes: any ProcessInspector
) -> [RenameBlocker] {
    let running = RunningCopies(lister: lister)
    var out: [RenameBlocker] = world.accounts
        .filter { plan.holdingApps.contains($0.id) && running.isRunning($0) }
        .map { .app(accountId: $0.id) }
    var folders = [plan.request.old] + plan.worktrees
    if plan.request.kind == .reconnect { folders.append(plan.request.new) }
    folders += plan.batch.flatMap { [$0.old, $0.new] }
    for session in findRunningSessions(accounts: world.accounts, home: world.home, processes: processes) {
        let cwd = session.record.cwd
        guard folders.contains(where: { isFolder(cwd, orInside: $0) || isFolder(realPath(cwd), orInside: realPath($0)) }) else { continue }
        var inTerminal = false
        if case .terminal = session.host { inTerminal = true }
        let blocker = RenameBlocker.session(folder: cwd, inTerminal: inTerminal)
        if !out.contains(blocker) { out.append(blocker) }
    }
    return out
}

// MARK: - Checks

private func checkFolders(_ request: RenameRequest, world: RenameWorld) throws {
    let old = request.old
    let new = request.new
    let fm = FileManager.default
    if request.kind == .rename {
        let parent = (old as NSString).deletingLastPathComponent
        let name = new.hasPrefix(parent + "/") ? String(new.dropFirst(parent.count + 1)) : ""
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":"), new != old else {
            throw RenameRefusal.badName
        }
    } else {
        guard new != old else { throw RenameRefusal.badName }
    }
    guard new.allSatisfy(\.isASCII) else { throw RenameRefusal.unsupportedCharacters }
    // Claude shortens a longer name, and then its conversation folders cannot be told apart from others.
    guard encodedFolderName(old).count <= 200, encodedFolderName(new).count <= 200 else { throw RenameRefusal.tooLong }

    // The folder that is there: the one being renamed, or the one it was renamed to by hand.
    let present = request.kind == .rename ? old : new
    var isDirectory: ObjCBool = false
    let attributes = try? fm.attributesOfItem(atPath: present)
    if attributes?[.type] as? FileAttributeType == .typeSymbolicLink { throw RenameRefusal.link(present) }
    guard fm.fileExists(atPath: present, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw RenameRefusal.missing(present)
    }
    let real = realPath(present)
    let own = [world.home.path, world.supportDir.path] + world.configFolders.map(\.path) + world.dataFolders.map(\.path)
    let parent = (real as NSString).deletingLastPathComponent
    // Nothing kept inside these is a project of the person's own.
    let kept = world.configFolders.flatMap { [$0.path + "/projects", $0.path + "/plugins"] }
        + world.dataFolders.map(\.path) + [world.supportDir.path]
    if real == "/" || parent == "/Volumes" || own.map(realPath).contains(where: { isFolder($0, orInside: real) })
        || kept.map(realPath).contains(where: { isFolder(real, orInside: $0) }) {
        throw RenameRefusal.protectedFolder(present)
    }

    if request.kind == .rename {
        if fm.fileExists(atPath: new), !isSameItem(old, new) { throw RenameRefusal.nameTaken }
    } else if fm.fileExists(atPath: old), !isSameItem(old, new) {
        throw RenameRefusal.stillThere(old)
    }
}

/// A conversation the apps know for this folder that sits in a folder Claudock would not move means the folder's
/// name is not what Claudock computes.
private func checkKnownConversations(under old: String, moving: [String], world: RenameWorld) throws {
    let fm = FileManager.default
    let coming = Set(moving.map { ($0 as NSString).lastPathComponent })
    var elsewhere: [String: String]?
    for data in world.dataFolders {
        for path in world.appFiles(in: data.path) where (path as NSString).lastPathComponent.hasPrefix("local_") {
            guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: path)), let record = parseLine(bytes),
                  let cwd = record["cwd"] as? String, isFolder(cwd, orInside: old),
                  let id = record["cliSessionId"] as? String, !coming.contains(id + ".jsonl")
            else { continue }
            if elsewhere == nil {
                var found: [String: String] = [:]
                for store in world.projectStores {
                    for folder in (try? fm.contentsOfDirectory(atPath: store)) ?? [] {
                        for file in (try? fm.contentsOfDirectory(atPath: store + "/" + folder)) ?? [] where file.hasSuffix(".jsonl") {
                            found[file] = folder
                        }
                    }
                }
                elsewhere = found
            }
            if elsewhere?[id + ".jsonl"] != nil {
                throw RenameRefusal.conversationNotFound((record["title"] as? String) ?? id)
            }
        }
    }
}

private func memoryNotes(in folder: String) -> Int {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder + "/memory")) ?? [])
        .filter { $0.hasSuffix(".md") && $0 != "MEMORY.md" }.count
}

// MARK: - Text

/// What to look for in a file's bytes before reading it as JSON: each old path, as it is, from `~`, and with its
/// slashes escaped.
struct Needles {
    var list: [Data]

    init(_ mapping: PathMapping) {
        var strings: [String] = []
        for pair in mapping.pairs {
            strings.append(pair.old)
            if pair.old.hasPrefix(mapping.home + "/") { strings.append("~" + pair.old.dropFirst(mapping.home.count)) }
        }
        list = strings.flatMap { [Data($0.utf8), Data($0.replacingOccurrences(of: "/", with: "\\/").utf8)] }
    }

    func appear(in data: Data) -> Bool { list.contains { data.range(of: $0) != nil } }
}

/// A JSON Lines file with each line's matching values renamed. A line that is not JSON is left as it is.
func rewritingLines(_ data: Data, _ mapping: PathMapping, skipping: Set<String> = []) -> (data: Data, changed: Int) {
    var out = Data()
    var changed = 0
    var start = data.startIndex
    while start < data.endIndex {
        let stop = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
        let line = Data(data[start..<stop])
        let skipped = !skipping.isEmpty && (parseLine(line)?["sessionId"] as? String).map(skipping.contains) == true
        if !skipped, let text = try? JSONText(line) {
            let result = text.rewriting(mapping, collisions: .replaceExisting)
            out.append(result.data)
            changed += result.changed
        } else {
            out.append(line)
        }
        if stop < data.endIndex { out.append(0x0A) }
        start = stop < data.endIndex ? stop + 1 : data.endIndex
    }
    return (out, changed)
}

/// The permission rules, in every settings file that has them, with the old folder inside a longer pattern.
func permissionRules(naming old: String, mapping: PathMapping, project: String, world: RenameWorld) -> [String] {
    func object(_ path: String) -> [String: Any]? {
        (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap(parseLine)
    }
    var rules: [String] = []
    let settings = world.configFolders.map { $0.path + "/settings.json" }
        + ["settings.json", "settings.local.json"].map { project + "/.claude/" + $0 }
    for path in settings {
        let permissions = object(path)?["permissions"] as? [String: Any]
        for key in ["allow", "deny", "ask"] { rules += permissions?[key] as? [String] ?? [] }
    }
    for config in world.configFolders {
        for entry in (object(config.settings)?["projects"] as? [String: Any] ?? [:]).values {
            rules += (entry as? [String: Any])?["allowedTools"] as? [String] ?? []
        }
    }
    var forms = [old]
    if old.hasPrefix(mapping.home + "/") { forms.append("~" + old.dropFirst(mapping.home.count)) }
    var seen: Set<String> = []
    return rules.filter { rule in
        mapping.map(rule) == nil && forms.contains { mentions(rule, folder: $0) } && seen.insert(rule).inserted
    }
}

/// `folder` appears in `text` as a whole folder, not as the start of a longer name.
private func mentions(_ text: String, folder: String) -> Bool {
    var from = text.startIndex
    while let hit = text.range(of: folder, range: from..<text.endIndex) {
        let next = hit.upperBound < text.endIndex ? text[hit.upperBound] : "/"
        if !(next.isLetter || next.isNumber || next == "-" || next == "_" || next == ".") { return true }
        from = hit.upperBound
    }
    return false
}
