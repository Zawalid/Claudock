import Foundation

/// Result of checking one copy's data folder against the layout this app assumes.
/// The guard only reports; callers decide what to refuse.
///
/// Callers apply the flags per role:
/// - A source copy is only worth syncing when `sessionCount > 0`.
/// - A target copy needs `sessionsOK` for session sync and `layoutOK` for layout sync.
/// - An empty signed-in sessions folder is neutral (a freshly signed-in target), so it is a
///   warning with `sessionsOK` true. A sessions problem means records exist but fail the check.
/// - Layout is strict: `layoutOK` is false when `claude_desktop_config.json` is missing,
///   unparsable or lacks `preferences.epitaxyPrefs`. A fresh target without it simply cannot be
///   layout-synced yet, so `ok` can be false for a copy that is merely new for layout.
public struct GuardReport: Equatable, Sendable {
    /// True when `problems` is empty.
    public var ok: Bool { problems.isEmpty }
    /// Human-readable reasons the copy does not match the assumed layout.
    public var problems: [String]
    /// Things worth showing that do not fail the check, such as one unreadable record among many.
    public var warnings: [String]
    /// `CFBundleShortVersionString` of the installed Claude app, nil if unreadable.
    public var claudeVersion: String?
    /// Session records look as expected. Callers may sync sessions when true.
    public var sessionsOK: Bool
    /// `claude_desktop_config.json` has the expected sidebar preferences. Callers may sync layout when true.
    public var layoutOK: Bool
    /// Number of `local_*.json` session record files found, readable or not.
    public var sessionCount: Int
    /// The copy has a signed-in folder (`claude-code-sessions/<account>/<org>`).
    public var hasIdentity: Bool

    public init(
        problems: [String] = [],
        warnings: [String] = [],
        claudeVersion: String? = nil,
        sessionsOK: Bool = true,
        layoutOK: Bool = true,
        sessionCount: Int = 0,
        hasIdentity: Bool = false
    ) {
        self.problems = problems
        self.warnings = warnings
        self.claudeVersion = claudeVersion
        self.sessionsOK = sessionsOK
        self.layoutOK = layoutOK
        self.sessionCount = sessionCount
        self.hasIdentity = hasIdentity
    }
}

/// Checks a copy's data folder against the layout assumptions. Reads only, never writes.
public func checkCompatibility(
    copy: AccountCopy,
    claudeAppPlist: URL = URL(fileURLWithPath: "/Applications/Claude.app/Contents/Info.plist")
) -> GuardReport {
    var report = GuardReport(claudeVersion: readClaudeVersion(from: claudeAppPlist))
    let dataDir = URL(fileURLWithPath: copy.dataDir, isDirectory: true)

    let orgDirs = signedInFolders(in: dataDir)
    report.hasIdentity = !orgDirs.isEmpty
    // A copy that was never signed in has nothing to check yet.
    guard report.hasIdentity else { return report }

    checkSessions(in: orgDirs, report: &report)
    checkLayout(in: dataDir, report: &report)
    return report
}

private func readClaudeVersion(from plist: URL) -> String? {
    guard
        let data = try? Data(contentsOf: plist),
        let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
        let dict = object as? [String: Any],
        let version = dict["CFBundleShortVersionString"] as? String,
        !version.isEmpty
    else { return nil }
    return version
}

private func subdirectories(of url: URL) -> [URL] {
    let entries = (try? FileManager.default.contentsOfDirectory(
        at: url,
        includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles]
    )) ?? []
    return entries
        .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        .sorted { $0.path < $1.path }
}

/// Every `claude-code-sessions/<account>/<org>` directory.
private func signedInFolders(in dataDir: URL) -> [URL] {
    let root = dataDir.appendingPathComponent("claude-code-sessions", isDirectory: true)
    return subdirectories(of: root).flatMap { subdirectories(of: $0) }
}

private func nonEmptyString(_ value: Any?) -> Bool {
    guard let string = value as? String else { return false }
    return !string.isEmpty
}

private func checkSessions(in orgDirs: [URL], report: inout GuardReport) {
    var recordFiles: [URL] = []
    for dir in orgDirs {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        recordFiles += entries.filter {
            $0.lastPathComponent.hasPrefix("local_") && $0.pathExtension == "json"
        }
    }
    recordFiles.sort { $0.path < $1.path }

    report.sessionCount = recordFiles.count
    guard !recordFiles.isEmpty else {
        report.warnings.append("No local_*.json session records found under claude-code-sessions.")
        return
    }

    var readable = 0
    var unreadable: [String] = []
    var sessionProblems: [String] = []
    for file in recordFiles {
        let name = file.lastPathComponent
        guard
            let data = try? Data(contentsOf: file),
            let object = try? JSONSerialization.jsonObject(with: data),
            let record = object as? [String: Any]
        else {
            unreadable.append(name)
            continue
        }
        readable += 1
        if !nonEmptyString(record["sessionId"]) {
            sessionProblems.append("Session record \(name) has no sessionId.")
        }
        if !nonEmptyString(record["cliSessionId"]) {
            sessionProblems.append("Session record \(name) has no cliSessionId.")
        }
    }

    report.warnings += unreadable.map { "Session record \($0) could not be read as JSON." }
    report.problems += sessionProblems
    if !sessionProblems.isEmpty {
        report.sessionsOK = false
    }
    if readable == 0 {
        report.sessionsOK = false
        report.problems.append("All \(recordFiles.count) session records are unreadable.")
    }
}

private func checkLayout(in dataDir: URL, report: inout GuardReport) {
    let file = dataDir.appendingPathComponent("claude_desktop_config.json")
    guard
        let data = try? Data(contentsOf: file),
        let object = try? JSONSerialization.jsonObject(with: data),
        let root = object as? [String: Any]
    else {
        report.layoutOK = false
        report.problems.append("claude_desktop_config.json is missing or is not a JSON object.")
        return
    }
    guard
        let preferences = root["preferences"] as? [String: Any],
        preferences["epitaxyPrefs"] is [String: Any]
    else {
        report.layoutOK = false
        report.problems.append("claude_desktop_config.json has no preferences.epitaxyPrefs object.")
        return
    }
}
