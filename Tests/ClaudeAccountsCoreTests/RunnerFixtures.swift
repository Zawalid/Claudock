import Foundation
import Testing
@testable import ClaudeAccountsCore

/// Process lister with fixed output.
struct FixedLister: ProcessLister {
    var output: [String]
    func lines() throws -> [String] { output }
}

let idleLister = FixedLister(output: ["1 /usr/sbin/cfprefsd"])

/// Collects what a runner prints, in order.
final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var outLines: [String] = []
    private var errLines: [String] = []

    var out: [String] { lock.withLock { outLines } }
    var err: [String] { lock.withLock { errLines } }
    var outText: String { out.joined(separator: "\n") }
    var errText: String { err.joined(separator: "\n") }

    var output: RunnerOutput {
        RunnerOutput(
            out: { line in self.lock.withLock { self.outLines.append(line) } },
            err: { line in self.lock.withLock { self.errLines.append(line) } }
        )
    }
}

/// Two accounts, Alpha (source) and Beta (destination), under one temp root, with a home that has
/// transcripts and a working folder, a support folder with `config.json`, and layout config files.
/// Never touches the real machine. Not thread-safe.
struct RunnerBox {
    let root: URL
    let home: URL
    let support: URL
    let work: URL
    let alphaData: URL
    let betaData: URL
    let alphaSessions: URL
    let betaSessions: URL
    var alpha: AccountCopy
    var beta: AccountCopy

    var backups: URL { support.appendingPathComponent("backups", isDirectory: true) }
    var betaConfig: URL { betaData.appendingPathComponent("claude_desktop_config.json") }

    init(withLayout: Bool = true, betaSignedIn: Bool = true, alphaLayoutAuto: Bool = false, betaLayoutAuto: Bool = false, betaLayoutFrom: String? = nil) throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent("runner-tests-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        support = root.appendingPathComponent("support", isDirectory: true)
        work = root.appendingPathComponent("work", isDirectory: true)
        alphaData = root.appendingPathComponent("Alpha", isDirectory: true)
        betaData = root.appendingPathComponent("Beta", isDirectory: true)
        alphaSessions = alphaData.appendingPathComponent("claude-code-sessions/accA/org", isDirectory: true)
        betaSessions = betaData.appendingPathComponent("claude-code-sessions/accB/org", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent(".claude/projects/p", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: alphaSessions, withIntermediateDirectories: true)
        if betaSignedIn {
            try fm.createDirectory(at: betaSessions, withIntermediateDirectories: true)
        } else {
            try fm.createDirectory(at: betaData, withIntermediateDirectories: true)
        }
        alpha = AccountCopy(
            id: "alpha", label: "Alpha", badge: "A", isDefault: true, dataDir: alphaData.path,
            layoutAuto: alphaLayoutAuto
        )
        beta = AccountCopy(
            id: "beta", label: "Beta", badge: "B", isDefault: false, dataDir: betaData.path,
            layoutFrom: betaLayoutFrom ?? (betaLayoutAuto ? "alpha" : nil), layoutAuto: betaLayoutAuto
        )
        try saveConfig(AppConfig(accounts: [alpha, beta]), to: support.appendingPathComponent("config.json"))
        if withLayout {
            try Self.writeJSON(Self.sourceLayout(), to: alphaData.appendingPathComponent("claude_desktop_config.json"))
            if betaSignedIn {
                try Self.writeJSON(Self.destinationLayout(), to: betaConfig)
            }
        }
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    /// The runner context pointing at this box, with a fake lister and a recording remover.
    func context(lister: ProcessLister = idleLister, trashed: Trashed? = nil) -> RunnerContext {
        RunnerContext(
            supportDir: support,
            home: home,
            lister: lister,
            eligibility: .live(home: home),
            claudeAppPlist: root.appendingPathComponent("no-such-Info.plist"),
            remover: { url in try trashed?.moveAway(url, root: root) }
        )
    }

    /// Writes a session record into `dir` plus its transcript. The record is eligible.
    @discardableResult
    func addSession(_ id: String, to dir: URL, activity: Int = 1_000, cli: String? = nil) throws -> URL {
        let cliId = cli ?? "cli-\(id)"
        let record: [String: Any] = [
            "sessionId": "local_\(id)", "cliSessionId": cliId, "cwd": work.path,
            "title": "Title \(id)", "isArchived": false, "lastActivityAt": activity,
        ]
        let url = dir.appendingPathComponent("local_\(id).json")
        try Self.writeJSON(record, to: url)
        let transcript = home.appendingPathComponent(".claude/projects/p/\(cliId).jsonl")
        if !FileManager.default.fileExists(atPath: transcript.path) {
            try Data("{}\n".utf8).write(to: transcript)
        }
        return url
    }

    func names(in dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    func backupFolders() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: backups.path)) ?? []).sorted()
    }

    func betaAssignments() throws -> [String: String] {
        let root = try Self.readJSON(betaConfig)
        let prefs = try #require((root["preferences"] as? [String: Any])?["epitaxyPrefs"] as? [String: Any])
        let scopes = try #require(prefs["dframe-group-scopes"] as? [String: Any])
        let scope = try #require(scopes["accB/org"] as? [String: Any])
        return (scope["assignments"] as? [String: String]) ?? [:]
    }

    static func writeJSON(_ object: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url)
    }

    static func readJSON(_ url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private static func section(_ id: String, _ name: String, _ kind: String, _ order: Int) -> [String: Any] {
        ["id": id, "name": name, "kind": kind, "order": order, "color": "blue"]
    }

    static func sourceLayout() -> [String: Any] {
        let sections: [[String: Any]] = [
            section("pin-a", "Pinned", "pinned", 0),
            section("cg-a-work", "Work", "manual", 1),
            section("cg-a-gone", "Gone", "manual", 2),
            section("ses-a", "Sessions", "sessions", 3),
        ]
        let groups: [[String: Any]] = [
            ["id": "cg-a-work", "name": "Work", "mode": "code"],
            ["id": "cg-a-gone", "name": "Gone", "mode": "code"],
        ]
        let prefs: [String: Any] = [
            "dframe-code-sections": ["accA/org": ["sections": sections]],
            "dframe-group-scopes": ["accA/org": [
                "groups": groups,
                "assignments": ["code:local_one": "cg-a-work", "code:local_two": "cg-a-gone"],
                "order": [:],
            ]],
            "dframe-local-slice": ["pinnedOrder": ["code:local_one"]],
            "code-projects-order.accA": ["/p/a"],
        ]
        return ["preferences": ["epitaxyPrefs": prefs]]
    }

    static func destinationLayout(account: String = "accB") -> [String: Any] {
        let sections: [[String: Any]] = [
            section("pin-b", "Pinned", "pinned", 0),
            section("cg-b-work", "work", "manual", 1),
            section("ses-b", "Sessions", "sessions", 2),
        ]
        let prefs: [String: Any] = [
            "dframe-code-sections": ["\(account)/org": ["sections": sections]],
            "dframe-group-scopes": ["\(account)/org": [
                "groups": [["id": "cg-b-work", "name": "work", "mode": "code"]],
                "assignments": [:],
                "order": [:],
            ]],
            "dframe-local-slice": ["pinnedOrder": []],
            "code-projects-order.\(account)": [],
        ]
        return ["theme": "dark", "preferences": ["epitaxyPrefs": prefs]]
    }
}

/// A remover for tests: moves the item into `<root>/trash` instead of the user's real Trash.
final class Trashed: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    var items: [URL] { lock.withLock { urls } }

    func moveAway(_ url: URL, root: URL) throws {
        let trash = root.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent))
        lock.withLock { urls.append(url) }
    }
}
