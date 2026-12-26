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
