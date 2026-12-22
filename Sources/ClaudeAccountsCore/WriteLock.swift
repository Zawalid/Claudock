import Foundation

/// The name of the lock file in the support folder.
public let writeLockFileName = "write.lock"

public enum WriteLockError: Error, Equatable, LocalizedError {
    /// Another process (a launcher's sync, a `claude-accounts` command in a terminal, the app) is writing.
    case busy(path: String)
    /// The lock file cannot be opened or locked (it is a link, the folder is not writable, ...). Fails closed.
    case unavailable(path: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .busy:
            "another write is running (a launcher sync, a claude-accounts command or the app); nothing was changed, try again when it has finished"
        case .unavailable(let path, let reason):
            "the write lock \(path) cannot be taken (\(reason)); nothing was changed"
        }
    }
}

/// One writer at a time across processes: a non-blocking `flock` on `<supportDir>/write.lock`.
///
/// Taken by every command that writes (sync, undo, restore, the cutover commands, launcher repair) and by every
/// write of the app (its write gate). A busy lock is never waited for: the caller refuses. Within one process the
/// lock is re-entrant (a gate body that calls `performSync` takes it twice), so nesting never refuses itself.
/// The lock file is opened without following a link and is never deleted; the lock goes with the process.
public final class WriteLock: @unchecked Sendable {
    public let path: String
    private var released = false

    private static let registryLock = NSLock()
    /// Locks this process holds, by path: the descriptor and how many holders share it.
    nonisolated(unsafe) private static var held: [String: (fd: Int32, count: Int)] = [:]

    private init(path: String) {
        self.path = path
    }

    /// Takes the lock in `directory` (created when missing). Throws `.busy` when another process holds it.
    public static func acquire(in directory: URL) throws -> WriteLock {
        let url = directory.appendingPathComponent(writeLockFileName)
        let path = url.path
        return try registryLock.withLock {
            if let entry = held[path] {
                held[path] = (entry.fd, entry.count + 1)
                return WriteLock(path: path)
            }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                throw WriteLockError.unavailable(path: path, reason: error.localizedDescription)
            }
            let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else {
                throw WriteLockError.unavailable(path: path, reason: String(cString: strerror(errno)))
            }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                let code = errno
                close(fd)
                if code == EWOULDBLOCK { throw WriteLockError.busy(path: path) }
                throw WriteLockError.unavailable(path: path, reason: String(cString: strerror(code)))
            }
            held[path] = (fd, 1)
            return WriteLock(path: path)
        }
    }

    /// Runs `body` holding the lock in `directory`.
    public static func with<T>(in directory: URL, _ body: () throws -> T) throws -> T {
        let lock = try acquire(in: directory)
        defer { lock.release() }
        return try body()
    }

    /// Gives this holder's share back; the last one unlocks. Safe to call more than once.
    public func release() {
        Self.registryLock.withLock {
            guard !released else { return }
            released = true
            guard let entry = Self.held[path] else { return }
            if entry.count > 1 {
                Self.held[path] = (entry.fd, entry.count - 1)
            } else {
                Self.held[path] = nil
                flock(entry.fd, LOCK_UN)
                close(entry.fd)
            }
        }
    }

    deinit {
        release()
    }
}
