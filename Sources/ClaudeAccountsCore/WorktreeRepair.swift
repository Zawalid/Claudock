import Foundation

// A git repository and its worktrees point at each other by full path, so both need telling after a rename.

public typealias GitRunner = @Sendable (_ arguments: [String], _ folder: URL) throws -> String

public struct GitFailure: Error, Equatable, LocalizedError {
    public var message: String
    public var errorDescription: String? { message }
}

public let systemGit: GitRunner = { arguments, folder in
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.currentDirectoryURL = folder
    let output = Pipe()
    let errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let out = output.fileHandleForReading.readDataToEndOfFile()
    let problem = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw GitFailure(message: String(decoding: problem, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return String(decoding: out, as: UTF8.self)
}

/// Every worktree of the repository `folder` is the root or a worktree of; empty when it is not one. Git is only
/// started for a folder that has a `.git`, so a Mac without developer tools is never asked to install them.
public func worktreePaths(of folder: URL, git: GitRunner) -> [String] {
    guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path),
          let list = try? git(["worktree", "list", "--porcelain"], folder)
    else { return [] }
    return list.split(separator: "\n").filter { $0.hasPrefix("worktree ") }.map { String($0.dropFirst("worktree ".count)) }
}

/// Tells the repository where `folder` and the worktrees inside it are now. Nil when done; otherwise the command to
/// run by hand.
public func repairWorktrees(at folder: URL, worktrees: [String], git: GitRunner) -> String? {
    guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) else { return nil }
    let arguments = ["worktree", "repair"] + worktrees
    do {
        _ = try git(arguments, folder)
        return nil
    } catch {
        let quoted = ([folder.path] + worktrees).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return "git -C \(quoted[0]) worktree repair" + quoted.dropFirst().map { " " + $0 }.joined()
    }
}

// MARK: - Repositories inside a project

private let builtFolders: Set<String> = [
    ".git", ".build", "node_modules", "build", "target", "dist", "DerivedData", "Pods", ".venv", "venv", ".next",
]

/// The folders at or inside `folder` whose git links are full paths: its own repository, repositories nested in it
/// that have worktrees, and worktrees in it of a repository kept elsewhere. `mapping` turns a link not yet
/// repaired into where that is now.
func linkedRepositories(in folder: String, mapping: PathMapping?) -> [String] {
    let fm = FileManager.default
    var out: [String] = []
    func look(_ path: String, depth: Int) {
        let dot = path + "/.git"
        var directory: ObjCBool = false
        if fm.fileExists(atPath: dot, isDirectory: &directory) {
            if depth == 0 {
                out.append(path)
            } else if directory.boolValue {
                if fm.fileExists(atPath: dot + "/worktrees") { out.append(path) }
            } else if let owner = owner(of: dot), !isFolder(mapping?.map(owner) ?? owner, orInside: folder) {
                out.append(path)
            }
        }
        guard depth < 4 else { return }
        for name in ((try? fm.contentsOfDirectory(atPath: path)) ?? []).sorted() where !builtFolders.contains(name) {
            let child = path + "/" + name
            guard (try? fm.attributesOfItem(atPath: child))?[.type] as? FileAttributeType == .typeDirectory else { continue }
            look(child, depth: depth + 1)
        }
    }
    look(folder, depth: 0)
    return out
}

/// The repository a `.git` file says it is a worktree of; nil when it says something else, as a submodule's does.
private func owner(of dot: String) -> String? {
    guard let text = try? String(contentsOfFile: dot, encoding: .utf8), text.hasPrefix("gitdir: "),
          let end = text.range(of: "/.git/worktrees/")
    else { return nil }
    let path = String(text[text.index(text.startIndex, offsetBy: 8)..<end.lowerBound])
    if path.hasPrefix("/") { return path }
    let base = URL(fileURLWithPath: (dot as NSString).deletingLastPathComponent, isDirectory: true)
    return URL(fileURLWithPath: path, relativeTo: base).standardizedFileURL.path
}

/// Every worktree a rename of `folder` touches, its own repository's first. A session in one has to be closed.
func projectWorktrees(in folder: String, git: GitRunner) -> [String] {
    var out = worktreePaths(of: URL(fileURLWithPath: folder, isDirectory: true), git: git)
    for repository in linkedRepositories(in: folder, mapping: nil) where repository != folder {
        // The first one listed is the repository itself. A worktree of one kept elsewhere lists that one's.
        guard FileManager.default.fileExists(atPath: repository + "/.git/worktrees") else { continue }
        for path in worktreePaths(of: URL(fileURLWithPath: repository, isDirectory: true), git: git).dropFirst()
        where !out.contains(path) {
            out.append(path)
        }
    }
    return out
}

/// Tells every repository in `folder`, which has just moved, where it and its worktrees are. Nil when done;
/// otherwise the commands to run by hand.
func repairRepositories(in folder: String, mapping: PathMapping, git: GitRunner) -> String? {
    repairRepositories(in: [folder], mapping: mapping, git: git)
}

/// The same for many folders moved at once. Every list is read before anything is repaired: a repaired one already
/// gives new paths, and where one folder took another's old place those would be mapped a second time.
func repairRepositories(in folders: [String], mapping: PathMapping, git: GitRunner) -> String? {
    var seen: Set<String> = []
    let jobs = folders.flatMap { linkedRepositories(in: $0, mapping: mapping) }.filter { seen.insert($0).inserted }
        .map { repository -> (url: URL, worktrees: [String]) in
            let url = URL(fileURLWithPath: repository, isDirectory: true)
            // One deleted by hand is still listed, and naming it makes git fail. One beside the repository, moved
            // with it, needs telling as much as one inside.
            let others = worktreePaths(of: url, git: git)
                .map { mapping.map($0) ?? $0 }
                .filter { $0 != repository && FileManager.default.fileExists(atPath: $0) }
            return (url, others)
        }
    let commands = jobs.compactMap { repairWorktrees(at: $0.url, worktrees: $0.worktrees, git: git) }
    return commands.isEmpty ? nil : commands.joined(separator: "\n")
}
