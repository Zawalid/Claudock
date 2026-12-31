import Darwin
import Foundation

// Before many folders are moved by hand, each one Claude knows is noted by the number the disk gives it, which
// stays with a folder that is moved or renamed on the same disk. Afterwards the disk is asked where each number is
// now. Nothing here changes anything of Claude's.

/// What the disk knows a folder by, wherever it is moved to.
public struct FolderNumber: Codable, Equatable, Sendable {
    public var device: Int32
    public var inode: UInt64
    /// Seconds since 1970, to tell a folder made later from the one that was noted.
    public var created: Double
    /// The disk's own identifier: the device number can change when the Mac restarts.
    public var volume: String? = nil
}

public struct NotedFolder: Codable, Equatable, Sendable {
    public var path: String
    /// Nil when the folder was already gone, so that it can only go with a folder it was in.
    public var number: FolderNumber?
    /// The conversations Claude had for it then, and the memory notes. What is made later is not the folder's own
    /// if something else is at the path by then.
    public var conversations: [String]
    public var memory: [String]
    /// The path as the disk spells it, where Claude's differs: through a link, or in other capitals.
    public var real: String? = nil
}

public struct Preparation: Codable, Equatable, Sendable {
    public var date: Date
    public var folders: [NotedFolder]
}

public enum FolderFate: Equatable, Sendable {
    case unchanged
    /// `with` is the noted folder it moved along with, when it did not move by itself.
    case moved(to: String, with: String?)
    case gone
    case refused(RenameRefusal)
}

public struct FollowedFolder: Equatable, Sendable {
    public var folder: NotedFolder
    public var fate: FolderFate
}

/// Every folder Claude knows, from its conversations, its settings and the apps' records, and the git worktrees
/// of those.
public func noteFolders(in world: RenameWorld, now: Date = Date()) throws -> Preparation {
    var conversations: [String: Set<String>] = [:]
    var memory: [String: Set<String>] = [:]
    let fm = FileManager.default
    // Claude records folders with no link left in them, so the home is looked for both ways.
    let homes = Set([world.home.path, realPath(world.home.path)])
    let owned = (world.configFolders.map(\.path) + world.dataFolders.map(\.path) + [world.supportDir.path]
        + homes.map { $0 + "/Library" } + ["/tmp", "/private/tmp"]).flatMap { [$0, realPath($0)] }

    func note(_ path: String) -> Bool {
        // The home and what holds it are not moved.
        guard path.hasPrefix("/"), !homes.contains(where: { isFolder($0, orInside: path) }),
              !owned.contains(where: { isFolder(path, orInside: $0) }) else { return false }
        var info = stat()
        // A link is not the folder; where Claude ran in it, it recorded the folder itself.
        if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK { return false }
        if conversations[path] == nil { conversations[path] = [] }
        return true
    }

    for store in world.projectStores {
        for name in ((try? fm.contentsOfDirectory(atPath: store)) ?? []).sorted() {
            let folder = URL(fileURLWithPath: store + "/" + name, isDirectory: true)
            var named: String?
            for file in ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() where file.hasSuffix(".jsonl") {
                guard let cwd = recordedFolder(of: folder.appendingPathComponent(file)), note(cwd) else { continue }
                conversations[cwd]?.insert(String(file.dropLast(6)))
                if encodedFolderName(cwd) == name { named = cwd }
            }
            if let named { memory[named, default: []].formUnion(memoryFiles(in: folder.path)) }
        }
    }
    for config in world.configFolders {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: config.settings)),
              let text = try? JSONText(data) else { continue }
        for member in text.members(at: ["projects"]) ?? [] { _ = note(member.key) }
    }
    for data in world.dataFolders {
        for path in world.appFiles(in: data.path) where (path as NSString).lastPathComponent.hasPrefix("local_") {
            guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: path)), let record = parseLine(bytes),
                  let cwd = record["cwd"] as? String, note(cwd) else { continue }
            if let id = record["cliSessionId"] as? String { conversations[cwd]?.insert(id) }
            if let origin = record["originCwd"] as? String { _ = note(origin) }
        }
    }
    // A folder with memory and no conversation left is found by the name of its history.
    for store in world.projectStores {
        for path in conversations.keys where memory[path] == nil {
            memory[path] = Set(memoryFiles(in: store + "/" + encodedFolderName(path)))
        }
    }
    for path in Array(conversations.keys) {
        for other in worktreeLinks(of: path) { _ = note(other) }
    }
    let folders = conversations.keys.sorted().map { path in
        let number = folderNumber(path)
        let real = number.flatMap { currentPath($0, near: path, home: world.home.path) }
        return NotedFolder(path: path, number: number, conversations: conversations[path, default: []].sorted(),
                           memory: memory[path, default: []].sorted(), real: real == path ? nil : real)
    }
    return Preparation(date: now, folders: folders)
}

private func memoryFiles(in store: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: store + "/memory")) ?? []).filter { $0.hasSuffix(".md") }
}

/// The repository a worktree belongs to, or a repository's worktrees, as git's own files name them.
private func worktreeLinks(of folder: String) -> [String] {
    let fm = FileManager.default
    let dot = folder + "/.git"
    var directory: ObjCBool = false
    guard fm.fileExists(atPath: dot, isDirectory: &directory) else { return [] }
    func read(_ file: String) -> String? {
        (try? String(contentsOfFile: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func absolute(_ path: String, from base: String) -> String {
        path.hasPrefix("/") ? path
            : URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: base, isDirectory: true)).standardizedFileURL.path
    }
    if directory.boolValue {
        let list = dot + "/worktrees"
        return ((try? fm.contentsOfDirectory(atPath: list)) ?? []).sorted().compactMap { name in
            read(list + "/" + name + "/gitdir").map { (absolute($0, from: list + "/" + name) as NSString).deletingLastPathComponent }
        }
    }
    guard let text = read(dot), text.hasPrefix("gitdir: "), let end = text.range(of: "/.git/worktrees/") else { return [] }
    return [absolute(String(text[text.index(text.startIndex, offsetBy: 8)..<end.lowerBound]), from: folder)]
}

private func volumeID(_ path: String) -> String? {
    (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
}

private func folderNumber(_ path: String) -> FolderNumber? {
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
    let born = info.st_birthtimespec
    return FolderNumber(device: info.st_dev, inode: info.st_ino, created: Double(born.tv_sec) + Double(born.tv_nsec) / 1e9,
                        volume: volumeID(path))
}

/// The number the disk of `number` has now, taken from what still exists of where the folder was.
private func device(of number: FolderNumber, near path: String, home: String) -> Int32 {
    guard let volume = number.volume else { return number.device }
    var candidates: [String] = []
    var above = path
    while above.count > 1 {
        candidates.append(above)
        above = (above as NSString).deletingLastPathComponent
    }
    candidates.append(home)
    for candidate in candidates {
        var info = stat()
        if stat(candidate, &info) == 0, volumeID(candidate) == volume { return info.st_dev }
    }
    return number.device
}

/// Where the folder with `number` is now. Nil when it is deleted, or is in a Trash, or the number is another's.
private func currentPath(_ number: FolderNumber, near old: String, home: String) -> String? {
    let device = device(of: number, near: old, home: home)
    let descriptor = open("/.vol/\(device)/\(number.inode)", O_RDONLY)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
    let path = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    let parts = path.split(separator: "/")
    guard !parts.contains(".Trash"), !parts.contains(".Trashes"), let found = folderNumber(path),
          found.inode == number.inode, found.created == number.created else { return nil }
    return path
}

// MARK: - Following

public func followFolders(_ notes: Preparation, in world: RenameWorld) -> [FollowedFolder] {
    var found: [String: String] = [:]
    for folder in notes.folders {
        if let number = folder.number,
           let path = currentPath(number, near: folder.real ?? folder.path, home: world.home.path) { found[folder.path] = path }
    }
    // Shortest first, so that a parent is settled before what is in it.
    var moved: [String: String] = [:]
    var out: [FollowedFolder] = []
    for folder in notes.folders.sorted(by: { $0.path.utf8.count < $1.path.utf8.count }) {
        let parent = moved.keys.filter { folder.path.hasPrefix($0 + "/") }.max { $0.utf8.count < $1.utf8.count }
        let along = parent.map { moved[$0]! + folder.path.dropFirst($0.utf8.count) }
        let fate: FolderFate
        if let now = found[folder.path] {
            if now == (folder.real ?? folder.path) {
                fate = .unchanged
            } else {
                fate = .moved(to: now, with: now == along ? parent : nil)
                moved[folder.path] = now
            }
        } else if let along, let parent {
            fate = .moved(to: along, with: parent)
        } else {
            fate = .gone
        }
        out.append(FollowedFolder(folder: folder, fate: fate))
    }
    refuse(&out, in: world)
    return out.sorted { $0.folder.path < $1.folder.path }
}

/// The moves that cannot be made, with why.
private func refuse(_ followed: inout [FollowedFolder], in world: RenameWorld) {
    var sharing: [String: [String]] = [:]
    for one in followed { sharing[encodedFolderName(one.folder.path), default: []].append(one.folder.path) }
    let moves = followed.compactMap { one -> (old: String, new: String)? in
        guard case .moved(let new, _) = one.fate else { return nil }
        return (one.folder.path, new)
    }
    // Where each would be filed afterwards, so that two never come to share one history.
    var ending: [String: [String]] = [:]
    for one in followed {
        let path: String? = switch one.fate {
        case .moved(let new, _): new
        case .unchanged: one.folder.path
        case .gone, .refused: nil
        }
        if let path { ending[encodedFolderName(path).lowercased(), default: []].append(path) }
    }
    for index in followed.indices {
        guard case .moved(let new, _) = followed[index].fate else { continue }
        let folder = followed[index].folder
        let old = folder.path
        if let other = sharing[encodedFolderName(old)]?.first(where: { $0 != old })
            ?? ending[encodedFolderName(new).lowercased()]?.first(where: { $0 != new }) {
            followed[index].fate = .refused(.sharedFolder(other))
        } else if !new.allSatisfy(\.isASCII) || (!old.allSatisfy(\.isASCII) && folder.conversations.isEmpty) {
            followed[index].fate = .refused(.unsupportedCharacters)
        } else if encodedFolderName(old).count > 200 || encodedFolderName(new).count > 200 {
            followed[index].fate = .refused(.tooLong)
        } else if moves.contains(where: { isFolder(new, orInside: $0.old) }),
                  hasBeenUsed(at: new, folder.conversations, in: world) {
            followed[index].fate = .refused(.usedSinceMoved(new))
        }
    }
}

/// Noted folders that could not be followed wherever they are moved, so that it can be said before anything is.
public func cannotFollow(_ notes: Preparation) -> [String] {
    let filed = Dictionary(grouping: notes.folders, by: { encodedFolderName($0.path) })
    return notes.folders.filter { folder in
        folder.number != nil && (
            (filed[encodedFolderName(folder.path)]?.count ?? 0) > 1 || encodedFolderName(folder.path).count > 200
                || (!folder.path.allSatisfy(\.isASCII) && folder.conversations.isEmpty))
    }.map(\.path)
}

/// Whether one of these conversations already says it is at `new`.
private func hasBeenUsed(at new: String, _ conversations: [String], in world: RenameWorld) -> Bool {
    let ids = Set(conversations)
    for store in world.projectStores {
        let folder = store + "/" + encodedFolderName(new)
        for id in ids where recordedFolder(of: URL(fileURLWithPath: folder + "/" + id + ".jsonl")) == new { return true }
    }
    for data in world.dataFolders {
        for path in world.appFiles(in: data.path) where (path as NSString).lastPathComponent.hasPrefix("local_") {
            guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: path)), let record = parseLine(bytes),
                  let id = record["cliSessionId"] as? String, ids.contains(id), record["cwd"] as? String == new
            else { continue }
            return true
        }
    }
    return false
}

// MARK: - Keeping the notes

private func notesURL(_ supportDir: URL) -> URL {
    supportDir.appendingPathComponent("reorganize", isDirectory: true).appendingPathComponent("notes.json")
}

public func saveNotes(_ notes: Preparation, in supportDir: URL) throws {
    let url = notesURL(supportDir)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try writeJSONAtomically(notes, to: url)
}

public func savedNotes(in supportDir: URL) -> Preparation? {
    guard let data = try? Data(contentsOf: notesURL(supportDir)) else { return nil }
    return try? JSONDecoder().decode(Preparation.self, from: data)
}

public func discardNotes(in supportDir: URL) {
    try? FileManager.default.removeItem(at: notesURL(supportDir))
}

private func keptNotes(_ stamp: String, in supportDir: URL) -> URL {
    supportDir.appendingPathComponent("reorganize/done/\(stamp).json")
}

/// Kept with the reconnect they were used for, so that undoing it can open them again.
public func keepNotes(_ notes: Preparation, for stamp: String, in supportDir: URL) throws {
    let url = keptNotes(stamp, in: supportDir)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try writeJSONAtomically(notes, to: url)
}

/// Puts back what was noted for a reconnect that was undone. Notes opened since win for the folders they hold.
/// False when the reconnect never finished, so nothing had been kept for it.
@discardableResult
public func reopenNotes(for stamp: String, in supportDir: URL) throws -> Bool {
    guard let data = try? Data(contentsOf: keptNotes(stamp, in: supportDir)),
          var notes = try? JSONDecoder().decode(Preparation.self, from: data) else { return false }
    if let open = savedNotes(in: supportDir) {
        let held = Set(open.folders.map(\.path))
        notes = Preparation(date: open.date, folders: open.folders + notes.folders.filter { !held.contains($0.path) })
    }
    try saveNotes(notes, in: supportDir)
    return true
}

