import Foundation

// Around a reorganization: a copy made before it, what will still say an old path after it, and what to tell
// whoever does the moving.

/// Everything of Claude's that a reconnect may rewrite or move.
private func safetyCopyItems(_ notes: Preparation, in world: RenameWorld) -> [String] {
    let fm = FileManager.default
    var out = world.projectStores
    for config in world.configFolders {
        out += [config.settings, config.path + "/settings.json", config.path + "/history.jsonl",
                config.path + "/plugins/installed_plugins.json"]
    }
    for data in world.dataFolders { out += world.appFiles(in: data.path) }
    for folder in notes.folders {
        out += ["/.claude/settings.json", "/.claude/settings.local.json", "/.mcp.json"].map { folder.path + $0 }
    }
    var seen: Set<String> = []
    return out.filter { fm.fileExists(atPath: $0) && seen.insert(realPath($0)).inserted }
}

/// Bytes the copy holds. A disk that can share them takes much less.
public func safetyCopySize(_ notes: Preparation, in world: RenameWorld) -> Int64 {
    let fm = FileManager.default
    func size(_ path: String) -> Int64 {
        ((try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
    }
    return safetyCopyItems(notes, in: world).reduce(0) { total, item in
        var isDirectory: ObjCBool = false
        fm.fileExists(atPath: item, isDirectory: &isDirectory)
        guard isDirectory.boolValue else { return total + size(item) }
        return total + ((try? fm.subpathsOfDirectory(atPath: item)) ?? []).reduce(0) { $0 + size(item + "/" + $1) }
    }
}

/// Copies them under the app's own folder, each at its full path. Returns where. The copy has its name only once it
/// holds everything.
public func makeSafetyCopy(_ notes: Preparation, in world: RenameWorld) throws -> URL {
    let fm = FileManager.default
    let root = safetyCopiesFolder(world.supportDir).appendingPathComponent(String(Int(notes.date.timeIntervalSince1970)), isDirectory: true)
    let partial = URL(fileURLWithPath: root.path + ".partial", isDirectory: true)
    // Both are this function's own, left by an earlier try.
    for old in [partial, root] where fm.fileExists(atPath: old.path) { try fm.removeItem(at: old) }
    try fm.createDirectory(at: partial, withIntermediateDirectories: true)
    for item in safetyCopyItems(notes, in: world) {
        let target = partial.path + item
        try fm.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if fm.fileExists(atPath: target) { continue }
        // A link to a file is followed, so that the copy holds what was in it.
        try fm.copyItem(atPath: realPath(item), toPath: target)
    }
    try fm.moveItem(at: partial, to: root)
    return root
}

public func safetyCopiesFolder(_ supportDir: URL) -> URL {
    supportDir.appendingPathComponent("reorganize/copies", isDirectory: true)
}

/// Skills, agents, commands, instructions and memory notes that name an old path, and links beside the moved folders
/// that lead into one. Nothing of these is changed.
public func mentions(of batch: [RenameRequest], in world: RenameWorld) -> [String] {
    let fm = FileManager.default
    let home = world.home.path
    let olds = batch.map(\.old)
    var needles = olds
    needles += olds.filter { $0.hasPrefix(home + "/") }.map { "~" + $0.dropFirst(home.count) }
    // The path itself or something in it, not a longer name that begins with it.
    let patterns = needles.map { NSRegularExpression.escapedPattern(for: $0) + "(?![A-Za-z0-9_-])" }
    guard !patterns.isEmpty, let any = try? NSRegularExpression(pattern: patterns.joined(separator: "|")) else { return [] }

    var candidates: [String] = []
    func markdown(in folder: String) {
        candidates += ((try? fm.subpathsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".md") }.map { folder + "/" + $0 }
    }
    for config in world.configFolders {
        for name in ["skills", "agents", "commands"] { markdown(in: config.path + "/" + name) }
        candidates.append(config.path + "/CLAUDE.md")
    }
    for store in world.projectStores {
        for name in (try? fm.contentsOfDirectory(atPath: store)) ?? [] { markdown(in: store + "/" + name + "/memory") }
    }
    var out = candidates.filter { path in
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return false }
        let text = String(decoding: data, as: UTF8.self)
        return any.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    var around: Set<String> = []
    for request in batch {
        around.insert(request.new)
        around.insert((request.new as NSString).deletingLastPathComponent)
    }
    for folder in around {
        for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] {
            let path = folder + "/" + name
            guard let target = try? fm.destinationOfSymbolicLink(atPath: path),
                  olds.contains(where: { isFolder(target, orInside: $0) }) else { continue }
            out.append(path)
        }
    }
    return Set(out).sorted()
}

extension RenameWorld {
    /// Whether Claude keeps conversations or memory under this path.
    public func hasHistory(_ path: String) -> Bool {
        let name = encodedFolderName(path)
        return projectStores.contains { store in
            let folder = store + "/" + name
            let files = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            if files.contains(where: { $0.hasSuffix(".jsonl") }) { return true }
            return !((try? FileManager.default.contentsOfDirectory(atPath: folder + "/memory")) ?? []).isEmpty
        }
    }
}

/// What to paste into the Claude session that does the moving.
public func moveInstructions(_ notes: Preparation, home: URL) -> String {
    var parents: [String: Int] = [:]
    for folder in notes.folders { parents[(folder.path as NSString).deletingLastPathComponent, default: 0] += 1 }
    var root = parents.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? home.path
    if root == home.path || root.hasPrefix(home.path + "/") { root = "~" + root.dropFirst(home.path.count) }
    return """
    Help me reorganize the folders in \(root). Claudock has noted where each one is, and it can follow them only if \
    they are moved, not copied.

    Rules:
    - Move and rename with mv, on the same disk. Do not copy, clone again, delete or merge any folder.
    - Run from \(root) itself. Do not move it, or the folder you are running in.
    - Do not start work inside a project you are moving.
    - Leave ~/.claude and Claude's other data alone, history folders named after a path included. Claudock moves it.
    - Show me the new layout first, and move nothing until I say yes.
    - When you are done, list every old path and its new one.
    """
}
