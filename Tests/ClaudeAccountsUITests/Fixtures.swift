import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// Process lister with fixed output that remembers whether it was ever called on the main thread.
final class ProbeLister: ProcessLister, @unchecked Sendable {
    private let lock = NSLock()
    private var output: [String]
    private var calls = 0
    private var mainThreadCalls = 0

    init(_ output: [String] = ["1 /usr/sbin/cfprefsd"]) { self.output = output }

    func set(_ lines: [String]) { lock.withLock { output = lines } }
    var callCount: Int { lock.withLock { calls } }
    var callsOnMainThread: Int { lock.withLock { mainThreadCalls } }

    func lines() throws -> [String] {
        let onMain = Thread.isMainThread
        return lock.withLock {
            calls += 1
            if onMain { mainThreadCalls += 1 }
            return output
        }
    }
}

/// Every transcript and working folder exists, so every plain record is eligible.
let allExist = EligibilityContext(transcriptExists: { _ in true }, dirExists: { _ in true })

/// Two Claude copies, Alpha (default) and Beta, under one temp root, plus a support folder.
/// Nothing outside the temp root is ever read or written. Not thread-safe.
struct UIBox {
    let root: URL
    let home: URL
    let support: URL
    let alphaData: URL
    let betaData: URL
    let alphaSessions: URL
    let betaSessions: URL
    let alpha: AccountCopy
    let beta: AccountCopy

    var configURL: URL { support.appendingPathComponent("config.json") }
    var backups: URL { support.appendingPathComponent("backups", isDirectory: true) }

    /// - Parameters:
    ///   - writeConfig: write `config.json` listing both accounts.
    ///   - betaLayout: give Beta a valid `claude_desktop_config.json`; without it Beta fails the guard.
    init(writeConfig: Bool = true, betaLayout: Bool = true) throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent("ui-tests-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        support = root.appendingPathComponent("support", isDirectory: true)
        alphaData = root.appendingPathComponent("Alpha", isDirectory: true)
        betaData = root.appendingPathComponent("Beta", isDirectory: true)
        alphaSessions = alphaData.appendingPathComponent("claude-code-sessions/accA/org", isDirectory: true)
        betaSessions = betaData.appendingPathComponent("claude-code-sessions/accB/org", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: alphaSessions, withIntermediateDirectories: true)
        try fm.createDirectory(at: betaSessions, withIntermediateDirectories: true)
        alpha = AccountCopy(id: "alpha", label: "Alpha", badge: "A", isDefault: true, dataDir: alphaData.path)
        beta = AccountCopy(id: "beta", label: "Beta", badge: "B", isDefault: false, dataDir: betaData.path)
        try Self.writeLayout(in: alphaData)
        if betaLayout { try Self.writeLayout(in: betaData) }
        if writeConfig {
            try saveConfig(AppConfig(accounts: [alpha, beta]), to: configURL)
        }
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Where the box's remover moves things instead of the user's real Trash.
    var trash: URL { root.appendingPathComponent("trash", isDirectory: true) }

    func dependencies(
        lister: ProcessLister = ProbeLister(),
        legacyCopies: URL? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) },
        launcherLocator: LauncherLocator? = nil
    ) -> AppDependencies {
        let trash = self.trash
        return AppDependencies(
            context: RunnerContext(
                supportDir: support,
                home: home,
                legacyCopies: legacyCopies,
                lister: lister,
                eligibility: allExist,
                claudeAppPlist: root.appendingPathComponent("no-such-Info.plist"),
                // Never the real Trash: moved into the box.
                removerLocating: { url in
                    try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                    let target = trash.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
                    try FileManager.default.moveItem(at: url, to: target)
                    return target
                }
            ),
            sleep: sleep,
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
            launcherLocator: launcherLocator
        )
    }

    /// Names of what the remover moved into the box's trash, without their unique prefix.
    func trashedNames() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []
        return names.map { String($0.dropFirst(UUID().uuidString.count + 1)) }.sorted()
    }

    /// Writes `config.json` listing `accounts`.
    func writeConfig(_ accounts: [AccountCopy]) throws {
        try saveConfig(AppConfig(accounts: accounts), to: configURL)
    }

    /// A third signed-in copy, Gamma, with a valid layout config. Not added to the config.
    func makeGamma() throws -> (copy: AccountCopy, sessions: URL) {
        let data = root.appendingPathComponent("Gamma", isDirectory: true)
        let sessions = data.appendingPathComponent("claude-code-sessions/accC/org", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try Self.writeLayout(in: data)
        return (AccountCopy(id: "gamma", label: "Gamma", badge: "G", isDefault: false, dataDir: data.path), sessions)
    }

    /// The names of the records in a sessions folder.
    func records(in dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
    }

    /// Alpha's sidebar has the manual sections Work and Atlas, with session `local_s1` assigned to Work;
    /// Beta's has only Work, follows Alpha's layout on every sync, and so is missing Atlas.
    func writeSectionLayouts() throws -> (alpha: AccountCopy, beta: AccountCopy) {
        func section(_ id: String, _ name: String, _ order: Int) -> [String: Any] {
            ["id": id, "name": name, "kind": "manual", "order": order, "color": "blue"]
        }
        let alphaPrefs: [String: Any] = [
            "dframe-code-sections": ["accA/org": ["sections": [section("a-work", "Work", 1), section("a-atl", "Atlas", 2)]]],
            "dframe-group-scopes": ["accA/org": [
                "groups": [["id": "a-work", "name": "Work", "mode": "code"], ["id": "a-atl", "name": "Atlas", "mode": "code"]],
                "assignments": ["code:local_s1": "a-work"],
                "order": [:],
            ]],
        ]
        let betaPrefs: [String: Any] = [
            "dframe-code-sections": ["accB/org": ["sections": [section("b-work", "Work", 1)]]],
            "dframe-group-scopes": ["accB/org": [
                "groups": [["id": "b-work", "name": "Work", "mode": "code"]],
                "assignments": [:],
                "order": [:],
            ]],
        ]
        try Self.writeJSON(["preferences": ["epitaxyPrefs": alphaPrefs]], to: alphaData.appendingPathComponent("claude_desktop_config.json"))
        try Self.writeJSON(["preferences": ["epitaxyPrefs": betaPrefs]], to: betaData.appendingPathComponent("claude_desktop_config.json"))
        var beta = self.beta
        beta.layoutFrom = "alpha"
        beta.layoutAuto = true
        try writeConfig([alpha, beta])
        return (alpha, beta)
    }

    /// CLI folders: the main one (`home/.claude`) with `projects/`, `CLAUDE.md`, `agents/` and the skills
    /// `one` and `two`; Beta's (`home/.claude-beta`) with its own `CLAUDE.md` (fresh), `agents` linked to the
    /// main one (shared), and `skills/one` linked. Returns the accounts with their CLI folders set, also
    /// written to the config.
    func writeCLIFolders() throws -> (alpha: AccountCopy, beta: AccountCopy, main: URL, copy: URL) {
        let fm = FileManager.default
        let main = home.appendingPathComponent(".claude", isDirectory: true)
        let copy = home.appendingPathComponent(".claude-beta", isDirectory: true)
        for folder in ["projects/p", "agents", "skills/one", "skills/two"] {
            try fm.createDirectory(at: main.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data("main rules\n".utf8).write(to: main.appendingPathComponent("CLAUDE.md"))
        try Data("agent\n".utf8).write(to: main.appendingPathComponent("agents/reviewer.md"))
        try Data("skill\n".utf8).write(to: main.appendingPathComponent("skills/one/SKILL.md"))
        try Data("skill\n".utf8).write(to: main.appendingPathComponent("skills/two/SKILL.md"))
        try fm.createDirectory(at: copy.appendingPathComponent("skills"), withIntermediateDirectories: true)
        try Data("beta rules\n".utf8).write(to: copy.appendingPathComponent("CLAUDE.md"))
        try fm.createSymbolicLink(atPath: copy.appendingPathComponent("agents").path, withDestinationPath: "../.claude/agents")
        try fm.createSymbolicLink(atPath: copy.appendingPathComponent("skills/one").path, withDestinationPath: "../../.claude/skills/one")
        var alpha = self.alpha
        alpha.cliConfigDir = main.path
        var beta = self.beta
        beta.cliConfigDir = copy.path
        try writeConfig([alpha, beta])
        return (alpha, beta, main, copy)
    }

    /// A Claude main process for `copy`, as `ps` prints it.
    func processLine(for copy: AccountCopy, pid: Int = 42) -> String {
        "\(pid) /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=\(copy.dataDir)"
    }

    /// Writes an eligible session record (under `allExist`) into `dir`.
    @discardableResult
    func addSession(_ id: String, to dir: URL, activity: Int = 1_000, cli: String? = nil) throws -> URL {
        let record: [String: Any] = [
            "sessionId": "local_\(id)", "cliSessionId": cli ?? "cli-\(id)", "cwd": "/work/project",
            "title": "Title \(id)", "isArchived": false, "lastActivityAt": activity,
        ]
        let url = dir.appendingPathComponent("local_\(id).json")
        try Self.writeJSON(record, to: url)
        return url
    }

    /// Writes `backups/<stamp>/manifest.json` naming the given paths as added.
    func writeBackup(stamp: String, added: [String]) throws {
        let manifest = BackupManifest(stamp: stamp, added: added, refreshed: [])
        let dir = backups.appendingPathComponent(stamp, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: dir.appendingPathComponent("manifest.json"))
    }

    static func writeLayout(in dataDir: URL) throws {
        try writeJSON(
            ["preferences": ["epitaxyPrefs": [String: Any]()]],
            to: dataDir.appendingPathComponent("claude_desktop_config.json")
        )
    }

    static func writeJSON(_ object: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url)
    }
}

/// A sleep that only returns when the test calls `tick()`, and throws when its task is cancelled.
final class ManualTicker: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    var waitingCount: Int { lock.withLock { waiters.count } }

    func sleep(_: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock {
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        waiters[id] = continuation
                    }
                }
            }
        } onCancel: {
            let continuation = lock.withLock { waiters.removeValue(forKey: id) }
            continuation?.resume(throwing: CancellationError())
        }
    }

    /// Wakes every pending sleep.
    func tick() {
        let pending = lock.withLock {
            let all = Array(waiters.values)
            waiters.removeAll()
            return all
        }
        for continuation in pending { continuation.resume() }
    }
}

/// Polls `condition` until it holds, failing the test after about two seconds.
@MainActor
func waitUntil(
    _ what: String,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @MainActor () -> Bool
) async throws {
    for _ in 0..<400 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("timed out waiting for: \(what)", sourceLocation: sourceLocation)
    throw CancellationError()
}

/// A lister that can hold its next call until the test releases it, to keep a pass in flight.
final class GatedLister: ProcessLister, @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var output: [String]
    private var calls = 0
    private var armed = false

    init(_ output: [String] = ["1 /usr/sbin/cfprefsd"]) { self.output = output }

    var callCount: Int { lock.withLock { calls } }
    func set(_ lines: [String]) { lock.withLock { output = lines } }
    /// The next call blocks until `release()`.
    func holdNextCall() { lock.withLock { armed = true } }
    func release() { gate.signal() }

    func lines() throws -> [String] {
        let block = lock.withLock {
            calls += 1
            let held = armed
            armed = false
            return held
        }
        if block { gate.wait() }
        return lock.withLock { output }
    }
}

/// A process listing that always fails, like `ps` being unavailable.
struct FailingLister: ProcessLister {
    struct Failure: Error {}
    func lines() throws -> [String] { throw Failure() }
}
