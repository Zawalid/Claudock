import Foundation

// One plan for every folder that was moved. It is a reconnect of many at once: the paths are mapped in one pass, so
// that names that are traded or reused come out right.

/// What reconnecting the moved folders would change. `leaving` are old paths the person left out; what moved along
/// with one is left out too. An empty `batch` means there is nothing to do.
public func planReorganize(
    _ notes: Preparation, leaving: Set<String> = [], in world: RenameWorld, git: GitRunner = systemGit
) throws -> RenamePlan {
    let fm = FileManager.default
    let followed = followFolders(notes, in: world)
    let fates = Dictionary(followed.map { ($0.folder.path, $0.fate) }, uniquingKeysWith: { first, _ in first })
    // Left out by the person, or moved along with one that was.
    func leftOut(_ path: String) -> Bool {
        if leaving.contains(path) { return true }
        if case .moved(_, let parent?) = fates[path] { return leftOut(parent) }
        return false
    }
    var moving: [String: (new: String, folder: NotedFolder)] = [:]
    for one in followed {
        guard case .moved(let new, _) = one.fate, !leftOut(one.folder.path) else { continue }
        moving[one.folder.path] = (new, one.folder)
    }
    // One that stays keeps its history where it is, so nothing else can be brought under a name it is filed by. So
    // does one that was there when noted and is missing now: it is another project. One already missing then is
    // different: what comes to its path joins its history.
    var held: [String] = []
    // What moved along with a folder that waits, waits with it.
    func waits(_ path: String) -> Bool {
        if case .moved(_, let parent?) = fates[path] { return held.contains(parent) || waits(parent) }
        return false
    }
    var settled = false
    while !settled {
        settled = true
        let staying = Set(followed.filter { one in
            guard moving[one.folder.path] == nil else { return false }
            switch one.fate {
            case .unchanged: return false
            case .gone: return one.folder.number != nil && !(one.folder.conversations.isEmpty && one.folder.memory.isEmpty)
            case .moved, .refused: return true
            }
        }.map { encodedFolderName($0.folder.path).lowercased() })
        for (old, move) in moving where staying.contains(encodedFolderName(move.new).lowercased()) {
            moving[old] = nil
            held.append(old)
            settled = false
        }
        for old in Array(moving.keys) where waits(old) {
            moving[old] = nil
            settled = false
        }
    }
    let olds = moving.keys.sorted()
    let batch = olds.map { RenameRequest(kind: .reconnect, old: $0, new: moving[$0]!.new) }
    for request in batch { try checkNothingStopped(request, world: world) }

    var pairs = batch.map { PathMapping.Pair(old: $0.old, new: $0.new) }
    // A noted folder inside a moved one that does not move with it keeps its own path.
    for one in followed where moving[one.folder.path] == nil {
        let path = one.folder.path
        if olds.contains(where: { path.hasPrefix($0 + "/") }) { pairs.append(.init(old: path, new: path)) }
    }
    let folders = PathMapping(pairs: pairs, home: world.home.path)

    var moves: [FolderMove] = []
    var transcripts: [String] = []
    var strangers: Set<String> = []
    var strangerFolders: Set<String> = []
    var notesCount = 0
    var clashing: [String] = []
    var said: [(path: String, folder: String)] = []
    let noted = Dictionary(notes.folders.map { (encodedFolderName($0.path), $0) }, uniquingKeysWith: { first, _ in first })
    for store in world.projectStores {
        let vacated = Set(olds.map { store + "/" + encodedFolderName($0) })
        for name in ((try? fm.contentsOfDirectory(atPath: store)) ?? []).sorted() {
            let from = store + "/" + name
            let files = ((try? fm.contentsOfDirectory(atPath: from)) ?? []).filter { $0.hasSuffix(".jsonl") }.sorted()
            let recorded = files.map { (file: $0, folder: recordedFolder(of: URL(fileURLWithPath: from + "/" + $0))) }
            said += recorded.compactMap { one in one.folder.map { (from + "/" + one.file, $0) } }
            let folder: NotedFolder
            let old: String
            let new: String
            if let known = noted[name] {
                guard let move = moving[known.path] else { continue }
                (folder, old, new) = (move.folder, known.path, move.new)
            } else {
                // Made since the notes, in a folder that was inside a moved one.
                guard let cwd = recorded.compactMap(\.folder).first, encodedFolderName(cwd) == name,
                      let mapped = folders.map(cwd), mapped != cwd else { continue }
                // There is a folder there now, so what was said in it was said there and stays.
                if fm.fileExists(atPath: cwd) {
                    strangers.formUnion(recorded.map { String($0.file.dropLast(6)) })
                    strangerFolders.insert(cwd)
                    continue
                }
                (folder, old, new) = (NotedFolder(path: cwd, conversations: [], memory: []), cwd, mapped)
            }
            let known = Set(folder.conversations)
            let others = recorded.filter {
                !known.contains(String($0.file.dropLast(6))) && $0.folder == old && fm.fileExists(atPath: old)
            }.map { String($0.file.dropLast(6)) }
            strangers.formUnion(others)
            let to = store + "/" + encodedFolderName(new)
            // Renamed along with the folder: what has the old name now is something else's, and stays with it.
            if fm.fileExists(atPath: old), movedByHand(folder, from: from, to: to) { continue }
            // Another folder's history, renamed to this name by hand, is already where it belongs.
            let landed = Set(recorded.filter { one in
                guard let cwd = one.folder, encodedFolderName(cwd).lowercased() != name.lowercased(),
                      let mapped = folders.map(cwd), mapped != cwd else { return false }
                return encodedFolderName(mapped).lowercased() == name.lowercased()
            }.map { String($0.file.dropLast(6)) })
            var only: [String]?
            if !others.isEmpty {
                only = folder.conversations.flatMap { [$0 + ".jsonl", $0] } + folder.memory.map { "memory/" + $0 }
                only = only?.filter { fm.fileExists(atPath: from + "/" + $0) }
            }
            if !landed.isEmpty {
                // What is kept beside them is theirs too, so only this folder's own conversations move on.
                only = folder.conversations.filter { !landed.contains($0) }
                    .flatMap { [$0 + ".jsonl", $0] }.filter { fm.fileExists(atPath: from + "/" + $0) }
            }
            let coming = files.filter { !others.contains(String($0.dropLast(6))) && !landed.contains(String($0.dropLast(6))) }
            transcripts += coming.map { from + "/" + $0 }
            notesCount += ((try? fm.contentsOfDirectory(atPath: from + "/memory")) ?? [])
                .filter { $0.hasSuffix(".md") && $0 != "MEMORY.md" && (only?.contains("memory/" + $0) ?? true) }.count
            guard from != to, only?.isEmpty != true else { continue }
            let merges = fm.fileExists(atPath: to) && !isSameItem(from, to) && !vacated.contains(to)
            if merges { clashing += clashingNotes(from + "/memory", to + "/memory") }
            moves.append(FolderMove(from: from, to: to, merges: merges, only: only))
        }
    }

    // Whoever moved the folders may have renamed their history too. It is under a new name then, which the loop above
    // passes by, and its conversations still have to be told where they are. One noted is known by its id; another
    // only while nothing is at the folder it names.
    let notedComing = Set(moving.values.flatMap(\.folder.conversations))
    let taken = Set(transcripts)
    for one in said where !taken.contains(one.path) {
        let id = String((one.path as NSString).lastPathComponent.dropLast(6))
        // Filed under its new folder's name. One filed under any other is not history that was renamed.
        let store = ((one.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        guard !strangers.contains(id), let mapped = folders.map(one.folder), mapped != one.folder,
              store.lowercased() == encodedFolderName(mapped).lowercased(),
              notedComing.contains(id) || !fm.fileExists(atPath: one.folder) else { continue }
        transcripts.append(one.path)
    }
    for (old, move) in moving {
        for store in world.projectStores {
            let to = store + "/" + encodedFolderName(move.new)
            guard !fm.fileExists(atPath: store + "/" + encodedFolderName(old)), fm.fileExists(atPath: to) else { continue }
            notesCount += move.folder.memory.filter { $0 != "MEMORY.md" && fm.fileExists(atPath: to + "/memory/" + $0) }.count
        }
    }

    // The same conversation folders, however a config folder reaches them.
    for move in moves {
        for config in world.configFolders {
            let store = (move.from as NSString).deletingLastPathComponent
            guard realPath(config.path + "/projects") == store else { continue }
            let pair = PathMapping.Pair(old: config.path + "/projects/" + (move.from as NSString).lastPathComponent,
                                        new: config.path + "/projects/" + (move.to as NSString).lastPathComponent)
            if !pairs.contains(where: { $0.old == pair.old }) { pairs.append(pair) }
            if !pairs.contains(where: { $0.old == move.from }) { pairs.append(.init(old: move.from, new: move.to)) }
        }
    }
    for path in strangerFolders where !pairs.contains(where: { $0.old == path }) {
        pairs.append(.init(old: path, new: path))
    }
    let mapping = PathMapping(pairs: pairs, home: world.home.path)

    let needles = Needles(mapping)
    var files: [String] = []
    var holding: [String] = []
    // `strict` for what Claude is run by. What is only kept with a conversation may be anything.
    func add(_ path: String, strict: Bool = true) throws -> Bool {
        guard !files.contains(path), fm.fileExists(atPath: path) else { return false }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { throw RenameRefusal.unreadable(path) }
        guard needles.appear(in: data) else { return false }
        guard let text = try? JSONText(data) else {
            if strict { throw RenameRefusal.unreadable(path) }
            return false
        }
        let id = parseLine(data)?["cliSessionId"] as? String
        if let id, strangers.contains(id) { return false }
        // A settings entry that keeps its old name still gives the other what it has.
        let result = text.rewriting(mapping, collisions: .keepExisting)
        guard result.changed > 0 || !result.skipped.isEmpty else { return false }
        files.append(path)
        return true
    }
    for config in world.configFolders {
        for path in [config.settings, config.path + "/settings.json", config.path + "/plugins/installed_plugins.json"] {
            _ = try add(path)
        }
    }
    for request in batch {
        for name in ["/.claude/settings.json", "/.claude/settings.local.json", "/.mcp.json"] { _ = try add(request.new + name) }
    }
    for move in moves {
        for name in ((try? fm.subpathsOfDirectory(atPath: move.from)) ?? []).sorted()
        where name.hasSuffix(".json") && !name.hasPrefix("memory/") {
            _ = try add(move.from + "/" + name, strict: false)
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
        guard seen.insert(realPath(path)).inserted, fm.fileExists(atPath: path) else { continue }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { throw RenameRefusal.unreadable(path) }
        if needles.appear(in: data), rewritingLines(data, mapping, skipping: strangers).changed > 0 { histories.append(path) }
    }

    // What moved along with a parent is found through it.
    let tops = batch.filter { request in !olds.contains { request.old.hasPrefix($0 + "/") } }
    var worktrees: [String] = []
    var rules: [String] = []
    for request in tops {
        worktrees += projectWorktrees(in: request.new, git: git).filter { !worktrees.contains($0) }
        rules += permissionRules(naming: request.old, mapping: mapping, project: request.new, world: world)
            .filter { !rules.contains($0) }
    }

    var plan = RenamePlan(
        request: batch.first ?? RenameRequest(kind: .reconnect, old: world.home.path, new: world.home.path),
        mapping: mapping, moves: moves, files: files, histories: histories, transcripts: transcripts,
        conversations: transcripts.count, memoryNotes: notesCount, worktrees: worktrees,
        rulesLeft: rules, holdingApps: holding, clashingNotes: clashing.sorted()
    )
    plan.batch = batch
    plan.strangers = strangers
    plan.held = held.sorted()
    return plan
}

/// Whether `folder`'s history is already under its new name: none of what was noted is left under the old one.
private func movedByHand(_ folder: NotedFolder, from: String, to: String) -> Bool {
    guard from.lowercased() != to.lowercased() else { return false }
    var noted = folder.conversations.map { "/" + $0 + ".jsonl" }
    if noted.isEmpty { noted = folder.memory.filter { $0 != "MEMORY.md" }.map { "/memory/" + $0 } }
    let fm = FileManager.default
    return !noted.contains { fm.fileExists(atPath: from + $0) } && noted.contains { fm.fileExists(atPath: to + $0) }
}
