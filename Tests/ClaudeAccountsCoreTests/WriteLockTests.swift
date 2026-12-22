import Foundation
import Testing
@testable import ClaudeAccountsCore

/// Holds `<directory>/write.lock` from ANOTHER process (`/usr/bin/lockf`, flock style) until `stop()`.
final class LockHeldElsewhere {
    private let process = Process()

    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ready = directory.appendingPathComponent("lock-holder-ready-\(UUID().uuidString)")
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
        process.arguments = ["-k", directory.appendingPathComponent(writeLockFileName).path,
                             "/bin/sh", "-c", "touch \"$0\"; sleep 30", ready.path]
        try process.run()
        let deadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: ready.path) {
            guard Date() < deadline else { stop(); throw CocoaError(.fileReadUnknown) }
            Thread.sleep(forTimeInterval: 0.02)
        }
        try? FileManager.default.removeItem(at: ready)
    }

    /// Ends our own lockf child (and its shell): the lock goes with it.
    func stop() {
        guard process.isRunning else { return }
        process.terminate()
        process.waitUntilExit()
    }

    deinit { stop() }
}

@Suite struct WriteLockTests {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("write-lock-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func anotherProcessHoldingTheLockMakesItBusy() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let other = try LockHeldElsewhere(directory: dir)
        #expect(throws: WriteLockError.busy(path: dir.appendingPathComponent(writeLockFileName).path)) {
            try WriteLock.acquire(in: dir)
        }
        other.stop()
        let lock = try WriteLock.acquire(in: dir)
        lock.release()
    }

    @Test func theLockIsReentrantWithinOneProcess() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let outer = try WriteLock.acquire(in: dir)
        let inner = try WriteLock.acquire(in: dir)
        inner.release()
        outer.release()
        // Released: another acquisition works.
        try WriteLock.acquire(in: dir).release()
    }

    @Test func aLinkAtTheLockPathIsNeverFollowed() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("elsewhere")
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent(writeLockFileName), withDestinationURL: target)
        #expect(throws: WriteLockError.self) { try WriteLock.acquire(in: dir) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test func aRealSyncRefusesWhileAnotherProcessWritesButADryRunStillPlans() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let other = try LockHeldElsewhere(directory: box.support)
        defer { other.stop() }
        let accounts = try loadAccounts(box.context())
        #expect(throws: WriteLockError.self) {
            try performSync(SyncOptions(target: "beta"), accounts: accounts, context: box.context()) { _ in }
        }
        #expect(try box.names(in: box.betaSessions).isEmpty)
        _ = try performSync(SyncOptions(dryRun: true, target: "beta"), accounts: accounts, context: box.context()) { _ in }

        let log = Collected()
        #expect(runCommand(.sync(SyncOptions(target: "beta")), context: box.context(), output: log.output) == 2)
        #expect(log.errText.contains("another write is running"))
        #expect(runCommand(.undo(stamp: "20261211-000000"), context: box.context(), output: log.output) == 2)
        #expect(runCommand(.importLegacy(copies: nil, dryRun: false), context: box.context(), output: log.output) == 2)
        #expect(try box.names(in: box.betaSessions).isEmpty)
    }
}
