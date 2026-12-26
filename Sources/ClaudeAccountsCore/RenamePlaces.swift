import Darwin
import Foundation

// Where Claude, its desktop apps and a project itself write the project's path. Reading only.

/// Which folder is renamed, or which missing one is found again.
public struct RenameRequest: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case rename, reconnect }

    public var kind: Kind
    public var old: String
    public var new: String

    public init(kind: Kind, old: String, new: String) {
        self.kind = kind
        self.old = old
        self.new = new
    }
}

/// The install a rename works in.
public struct RenameWorld: Sendable {
    public var home: URL
    public var supportDir: URL
    public var accounts: [AccountCopy]

    public init(home: URL, supportDir: URL, accounts: [AccountCopy]) {
        self.home = home
        self.supportDir = supportDir
        self.accounts = accounts
    }
}

/// The path with every link in it followed, or as given when there is nothing there.
func realPath(_ path: String) -> String {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard realpath(path, &buffer) != nil else { return path }
    return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
}

/// Whether two paths name one thing on disk, as two spellings do on a disk that ignores capitals.
func isSameItem(_ one: String, _ other: String) -> Bool {
    var a = stat(), b = stat()
    return lstat(one, &a) == 0 && lstat(other, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino
}

extension RenameWorld {
    /// One Claude Code folder and its settings file.
    struct ConfigFolder {
        var path: String
        var settings: String
    }

    /// `~/.claude` and every account's own, each real folder once.
    var configFolders: [ConfigFolder] {
        let main = home.appendingPathComponent(".claude").path
        var out = [ConfigFolder(path: main, settings: home.appendingPathComponent(".claude.json").path)]
        var seen: Set<String> = [realPath(main)]
        for account in accounts {
            guard let dir = account.cliConfigDir, !dir.isEmpty else { continue }
            let path = Paths.expandTilde(dir, home: home)
            if seen.insert(realPath(path)).inserted { out.append(ConfigFolder(path: path, settings: path + "/.claude.json")) }
        }
        return out
    }

    /// The `projects` folders, each real one once: accounts may share one through a link.
    var projectStores: [String] {
        var seen: Set<String> = []
        return configFolders.map { realPath($0.path + "/projects") }.filter { seen.insert($0).inserted }
    }

    /// The desktop apps' data folders, each real one once.
    var dataFolders: [(account: String, path: String)] {
        var seen: Set<String> = []
        return accounts.compactMap { account in
            let path = Paths.expandTilde(account.dataDir, home: home)
            return seen.insert(realPath(path)).inserted ? (account.id, path) : nil
        }
    }

    /// The desktop app's files that can hold a folder: its session records, its task lists and a few of its own.
    func appFiles(in data: String) -> [String] {
        let fm = FileManager.default
        var out = ["git-worktrees.json", "claude_desktop_config.json", "config.json", "ccd-session-presets.json", "scheduled-tasks.json"]
            .map { data + "/" + $0 }.filter { fm.fileExists(atPath: $0) }
        let sessions = data + "/claude-code-sessions"
        for name in ((try? fm.subpathsOfDirectory(atPath: sessions)) ?? []).sorted() {
            let file = (name as NSString).lastPathComponent
            let wanted = (file.hasPrefix("local_") && file.hasSuffix(".json")) || file == "scheduled-tasks.json"
                || name.hasSuffix("backlog/tasks.json")
            if wanted { out.append(sessions + "/" + name) }
        }
        return out
    }
}
