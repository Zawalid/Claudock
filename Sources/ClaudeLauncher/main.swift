// Launcher executable for a "Claude – <Label>" app.
//
// Reads its settings from its own Info.plist. If a Claude copy is already running with the account's data
// folder, brings it to the front; otherwise brings the account's session list up to date (the engine's
// `sync`, which only writes into a closed copy) and starts a new copy of Claude with --user-data-dir set.
// Claude's own lock does not stop a second copy on the same folder, so the running check matters: two
// copies writing one folder can damage it. Safety rules, in order:
//   1. An exclusive per-folder lock is held for the whole run; if another launcher holds it, this one only
//      activates a running copy (if any) and exits 0.
//   2. A matching running process always wins: activate it, exit 0, never sync or start anything.
//   3. If the process list cannot be read, nothing is started (exit 1).
//   4. The running check is repeated after the sync, right before Claude is opened.
//
// Info.plist keys: ClaudeDataDir (required), EnginePath, ClaudeAccountId, ClaudeAppPath (default
// /Applications/Claude.app), SyncTimeoutSeconds (default 120; the sync gets SIGTERM, then SIGKILL after 3 s).

import AppKit
import ClaudeAccountsCore

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func plistString(_ key: String) -> String? {
    guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String, !value.isEmpty else { return nil }
    return value
}

func plistSeconds(_ key: String, default fallback: TimeInterval) -> TimeInterval {
    if let number = Bundle.main.object(forInfoDictionaryKey: key) as? NSNumber, number.doubleValue > 0 {
        return number.doubleValue
    }
    if let text = plistString(key), let value = TimeInterval(text), value > 0 { return value }
    return fallback
}

guard let dataDir = plistString("ClaudeDataDir") else {
    fail("ClaudeDataDir missing from Info.plist")
}
let claudeApp = URL(fileURLWithPath: plistString("ClaudeAppPath") ?? LauncherNaming.defaultClaudeAppPath)
let flag = "--user-data-dir=\(dataDir)"

/// Output of `ps -axww -o pid=,command=`, or nil when `ps` cannot be started or exits with a failure.
func processListing() -> String? {
    let ps = Process()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-axww", "-o", "pid=,command="]
    let pipe = Pipe()
    ps.standardOutput = pipe
    ps.standardError = FileHandle.nullDevice
    do { try ps.run() } catch { return nil }
    // Read before waiting so a full pipe buffer cannot block the child.
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    ps.waitUntilExit()
    guard ps.terminationStatus == 0 else { return nil }
    return String(decoding: data, as: UTF8.self)
}

/// Brings a running copy forward and exits 0. When no app object exists for the pid it still exits 0:
/// a matching process means nothing may be started.
func activateAndExit(pid: Int32) -> Never {
    if let app = NSRunningApplication(processIdentifier: pid) {
        app.unhide()
        app.activate(options: [.activateAllWindows])
    }
    exit(0)
}

/// Exits (activating or refusing) unless no copy with this folder is running and the list could be read.
func exitUnlessNoCopyRuns() {
    switch launcherStartDecision(psOutput: processListing(), claudeApp: claudeApp.path, dataDir: dataDir) {
    case .alreadyRunning(let pid):
        activateAndExit(pid: pid)
    case .cannotCheck:
        fail("could not list running processes, so Claude was not started")
    case .proceed:
        break
    }
}

// Rule 1: one launch per folder at a time. Held until this process exits.
guard let lock = LauncherLock.acquire(dataDir: dataDir) else {
    // Another launch of this copy is in progress. Bring the copy forward if it is up already, else leave it to that launch.
    if case .alreadyRunning(let pid) = launcherStartDecision(
        psOutput: processListing(), claudeApp: claudeApp.path, dataDir: dataDir
    ) {
        activateAndExit(pid: pid)
    }
    exit(0)
}

exitUnlessNoCopyRuns()

// No copy is running with this folder, so it is safe to bring its session list up to date first.
if let engine = plistString("EnginePath"), let accountId = plistString("ClaudeAccountId"),
   FileManager.default.fileExists(atPath: engine) {
    _ = runLauncherSync(
        executable: engine,
        arguments: ["sync", "--quiet", "--target", accountId],
        timeout: plistSeconds("SyncTimeoutSeconds", default: 120)
    )
}

// The sync can take a while; check again right before starting.
exitUnlessNoCopyRuns()

// Never hand a missing app to Launch Services: it answers with a Finder alert
// ("The file can't be found") instead of just returning an error.
guard FileManager.default.fileExists(atPath: claudeApp.path) else {
    fail("could not open Claude: \(claudeApp.path) not found")
}

let configuration = NSWorkspace.OpenConfiguration()
configuration.createsNewApplicationInstance = true
configuration.arguments = [flag]
configuration.activates = true

/// Result of the asynchronous launch, handed from the completion handler (a concurrent queue) to the main thread.
final class LaunchOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var message: String?

    func finish(error: Error?) {
        lock.withLock {
            message = error?.localizedDescription
            finished = true
        }
    }

    var snapshot: (finished: Bool, message: String?) {
        lock.withLock { (finished, message) }
    }
}

let outcome = LaunchOutcome()
NSWorkspace.shared.openApplication(at: claudeApp, configuration: configuration) { _, error in
    outcome.finish(error: error)
}
// Keep the run loop alive until the launch finishes.
while !outcome.snapshot.finished {
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
}
let launchMessage = outcome.snapshot.message
withExtendedLifetime(lock) {}
if let launchMessage {
    fail("could not open Claude: \(launchMessage)")
}
exit(0)
