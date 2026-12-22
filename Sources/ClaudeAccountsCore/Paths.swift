import Foundation

public enum Paths {
    /// Environment variable naming a directory that replaces the real home directory.
    public static let homeOverrideKey = "CLAUDE_ACCOUNTS_HOME_OVERRIDE"
    /// Environment variable naming the exact support directory.
    public static let supportOverrideKey = "CLAUDE_ACCOUNTS_HOME"

    /// The home directory, or the directory named by `CLAUDE_ACCOUNTS_HOME_OVERRIDE`.
    public static var home: URL {
        resolveHome(environment: ProcessInfo.processInfo.environment)
    }

    /// `<home>/Library/Application Support/ClaudeAccounts`, or the directory named by `CLAUDE_ACCOUNTS_HOME`.
    public static var supportDir: URL {
        resolveSupportDir(environment: ProcessInfo.processInfo.environment)
    }

    public static func resolveHome(environment: [String: String]) -> URL {
        if let override = environment[homeOverrideKey], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    public static func resolveSupportDir(environment: [String: String]) -> URL {
        if let override = environment[supportOverrideKey], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return resolveHome(environment: environment)
            .appendingPathComponent("Library/Application Support/ClaudeAccounts", isDirectory: true)
    }

    /// Expands a leading `~` (alone or followed by `/`) using the given home. Other strings are returned unchanged.
    public static func expandTilde(_ s: String, home: URL = Paths.home) -> String {
        if s == "~" { return home.path }
        if s.hasPrefix("~/") { return home.path + String(s.dropFirst(1)) }
        return s
    }
}
