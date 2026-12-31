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
}

public struct NotedFolder: Codable, Equatable, Sendable {
    public var path: String
    /// Nil when the folder was already gone, so that it can only go with a folder it was in.
    public var number: FolderNumber?
    /// The conversations Claude had for it then, and the memory notes. What is made later is not the folder's own
    /// if something else is at the path by then.
    public var conversations: [String]
    public var memory: [String]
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

/// Every folder under the home that Claude knows: from its conversations, its settings and the apps' records.
public func noteFolders(in world: RenameWorld, now: Date = Date()) throws -> Preparation {
    var conversations: [String: Set<String>] = [:]
    var memory: [String: Set<String>] = [:]
    let fm = FileManager.default
    // Claude records folders with no link left in them, so the home is looked for both ways.
    let homes = Set([world.home.path, realPath(world.home.path)])
    let owned = (world.configFolders.map(\.path) + world.dataFolders.map(\.path) + [world.supportDir.path]
        + homes.map { $0 + "/Library" }).flatMap { [$0, realPath($0)] }

    func note(_ path: String) -> Bool {
        guard homes.contains(where: { path.hasPrefix($0 + "/") }), !owned.contains(where: { isFolder(path, orInside: $0) }) else { return false }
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
    let folders = conversations.keys.sorted().map { path in
        NotedFolder(path: path, number: folderNumber(path), conversations: conversations[path, default: []].sorted(),
                    memory: memory[path, default: []].sorted())
    }
    return Preparation(date: now, folders: folders)
}

private func memoryFiles(in store: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: store + "/memory")) ?? []).filter { $0.hasSuffix(".md") }
}

private func folderNumber(_ path: String) -> FolderNumber? {
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
    let born = info.st_birthtimespec
    return FolderNumber(device: info.st_dev, inode: info.st_ino, created: Double(born.tv_sec) + Double(born.tv_nsec) / 1e9)
}

/// Where the folder with `number` is now. Nil when it is deleted, or is in a Trash, or the number is another's.
private func currentPath(_ number: FolderNumber) -> String? {
    let descriptor = open("/.vol/\(number.device)/\(number.inode)", O_RDONLY)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
    let path = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    let parts = path.split(separator: "/")
    guard !parts.contains(".Trash"), !parts.contains(".Trashes"), let found = folderNumber(path),
          found == number else { return nil }
    return path
}

// MARK: - Following

public func followFolders(_ notes: Preparation, in world: RenameWorld) -> [FollowedFolder] {
    var found: [String: String] = [:]
    for folder in notes.folders {
        if let number = folder.number, let path = currentPath(number) { found[folder.path] = path }
    }
    // Shortest first, so that a parent is settled before what is in it.
    var moved: [String: String] = [:]
    var out: [FollowedFolder] = []
    for folder in notes.folders.sorted(by: { $0.path.utf8.count < $1.path.utf8.count }) {
        let parent = moved.keys.filter { folder.path.hasPrefix($0 + "/") }.max { $0.utf8.count < $1.utf8.count }
        let along = parent.map { moved[$0]! + folder.path.dropFirst($0.utf8.count) }
        let fate: FolderFate
        if let now = found[folder.path] {
            if now == folder.path {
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
    for index in followed.indices {
        guard case .moved(let new, _) = followed[index].fate else { continue }
        let folder = followed[index].folder
        let old = folder.path
        if let other = sharing[encodedFolderName(old)]?.first(where: { $0 != old }) {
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
public func reopenNotes(for stamp: String, in supportDir: URL) throws {
    guard let data = try? Data(contentsOf: keptNotes(stamp, in: supportDir)),
          var notes = try? JSONDecoder().decode(Preparation.self, from: data) else { return }
    if let open = savedNotes(in: supportDir) {
        let held = Set(open.folders.map(\.path))
        notes = Preparation(date: open.date, folders: open.folders + notes.folders.filter { !held.contains($0.path) })
    }
    try saveNotes(notes, in: supportDir)
}

