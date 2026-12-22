import CryptoKit
import Foundation

/// Pids of main Claude processes running this data folder, matched exactly like every other running check
/// (`RunningCopies`): any `Claude.app/Contents/MacOS/Claude` main process (helpers with `--type=` do not count)
/// whose `--user-data-dir` is this folder, in any argument position, ignoring case and trailing slashes, with
/// symlinks resolved on both sides. `claudeApp` is no longer part of the match: a copy started from another
/// Claude.app on the same folder counts too, so a second process is never started on it.
public func launcherRunningPIDs(psOutput: String, claudeApp: String, dataDir: String) -> [Int32] {
    let lines = psOutput.split(separator: "\n").map(String.init)
    let copy = AccountCopy(id: "launcher", label: "launcher", badge: "", isDefault: false, dataDir: dataDir)
    return (try? RunningCopies(lister: StaticLines(listing: lines)).pids(of: copy)) ?? []
}

/// A process listing already read.
private struct StaticLines: ProcessLister {
    var listing: [String]
    func lines() throws -> [String] { listing }
}

/// What the launcher must do after looking at the process listing.
public enum LauncherStartDecision: Equatable, Sendable {
    /// A main process with this folder is running: bring it forward and stop. Nothing is synced or started.
    case alreadyRunning(pid: Int32)
    /// The listing could not be read, so a running copy cannot be ruled out: do not start anything.
    case cannotCheck
    /// No copy with this folder is running.
    case proceed
}

/// The launcher's decision from the raw `ps` output (`nil` when `ps` failed or could not be started).
/// A blank listing counts as a failure too: a real `ps -ax` is never empty. Any matching process wins,
/// whether or not an app object can be made for it later.
public func launcherStartDecision(psOutput: String?, claudeApp: String, dataDir: String) -> LauncherStartDecision {
    guard let psOutput, !psOutput.allSatisfy(\.isWhitespace) else { return .cannotCheck }
    let pids = launcherRunningPIDs(psOutput: psOutput, claudeApp: claudeApp, dataDir: dataDir)
    if let pid = pids.first { return .alreadyRunning(pid: pid) }
    return .proceed
}

/// An exclusive, non-blocking lock per data folder, so two launches of the same copy cannot both pass the
/// running check at once. Held until `release()` or the process exits (the kernel drops it then).
public final class LauncherLock {
    private var descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit { release() }

    /// The lock file for `dataDir`: `claude-launcher-<sha256 of the folder path>.lock` under `directory`.
    public static func lockURL(dataDir: String, directory: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)) -> URL {
        let digest = SHA256.hash(data: Data(dataDir.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("claude-launcher-\(digest).lock")
    }

    /// The lock, or nil when another process holds it (or the file cannot be opened).
    public static func acquire(dataDir: String, directory: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)) -> LauncherLock? {
        let path = lockURL(dataDir: dataDir, directory: directory).path
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        return LauncherLock(descriptor: fd)
    }

    public func release() {
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }
}

public enum LauncherSyncOutcome: Equatable, Sendable {
    case finished(status: Int32)
    /// The sync ran past the timeout and was killed.
    case timedOut
    case couldNotStart
}

/// Runs `executable` with `arguments` in its own process group, output discarded, and enforces `timeout`:
/// the group gets SIGTERM, then after `grace` seconds SIGKILL, and the child is always reaped before returning.
public func runLauncherSync(
    executable: String,
    arguments: [String],
    timeout: TimeInterval,
    grace: TimeInterval = 3
) -> LauncherSyncOutcome {
    var actions: posix_spawn_file_actions_t? = nil
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)

    var attributes: posix_spawnattr_t? = nil
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
    posix_spawnattr_setpgroup(&attributes, 0)

    let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
    let envp: [UnsafeMutablePointer<CChar>?] = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
        argv.forEach { free($0) }
        envp.forEach { free($0) }
    }

    var pid: pid_t = 0
    guard posix_spawn(&pid, executable, &actions, &attributes, argv, envp) == 0 else { return .couldNotStart }

    func reapIfDone() -> Int32? {
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        guard result == pid else { return nil }
        return (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
    }
    func waitUntil(_ deadline: Date) -> Int32? {
        while true {
            if let code = reapIfDone() { return code }
            if Date() >= deadline { return nil }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    if let code = waitUntil(Date().addingTimeInterval(timeout)) { return .finished(status: code) }

    // The negative pid addresses the whole group, so children of the sync are stopped with it.
    kill(-pid, SIGTERM)
    if waitUntil(Date().addingTimeInterval(grace)) == nil {
        kill(-pid, SIGKILL)
        var status: Int32 = 0
        waitpid(pid, &status, 0)
    } else {
        // The leader exited after SIGTERM; make sure nothing it started survives.
        kill(-pid, SIGKILL)
    }
    return .timedOut
}
