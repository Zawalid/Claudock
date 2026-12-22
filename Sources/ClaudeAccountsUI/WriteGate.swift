import Foundation
import Observation
import ClaudeAccountsCore

/// One write at a time across the whole window: sync, undo, share switches, add, remove, backup and restore.
///
/// The app model owns one gate and hands it to every model through `AppDependencies`. A flow holds it only
/// while `perform` runs its body, so it is released when the body returns, fails or is cancelled. With a
/// `lockDirectory` the body also holds `write.lock` there (`WriteLock`), shared with launchers and the terminal.
@MainActor
@Observable
public final class WriteGate {
    /// What holds the gate, such as "Syncing Work", or nil when it is free.
    public private(set) var owner: String?

    /// The folder holding `write.lock`, shared with launchers and the terminal; nil takes no process lock.
    @ObservationIgnored private let lockDirectory: URL?

    public nonisolated init(lockDirectory: URL? = nil) {
        self.lockDirectory = lockDirectory
    }

    /// Set while the window must not write at all (the accounts shown come from the old `copies.json` and are
    /// not imported yet). Every `perform` is refused with this reason, except one that passes `allowReadOnly`.
    public var readOnlyReason: String?

    /// Read only mode, chosen in Settings: nothing is written from this window until it is turned off.
    public var pausedByUser = false

    private static let pausedReason = "Read only mode is on in Settings, so nothing is changed."

    private var refusal: String? { readOnlyReason ?? (pausedByUser ? Self.pausedReason : nil) }

    public var isHeld: Bool { owner != nil || refusal != nil }

    /// Why a new write cannot start now, or nil when the gate is free.
    public var busyReason: String? {
        if let owner { return "\(owner) is still running. Try again when it has finished." }
        return refusal
    }

    /// Runs `body` holding the gate for `owner`. When another write holds it, `body` does not run and the
    /// plain reason is returned instead; nil means `body` ran. `allowReadOnly` is only for the import that ends
    /// the read-only state.
    @discardableResult
    public func perform(_ owner: String, allowReadOnly: Bool = false, _ body: () async -> Void) async -> String? {
        if let current = self.owner { return "\(current) is still running. Try again when it has finished." }
        // The import of an old setup may pass its own read only state, never the one chosen by the person.
        if pausedByUser { return Self.pausedReason }
        if !allowReadOnly, let readOnlyReason { return readOnlyReason }
        // One writer across processes too: a launcher's sync or a terminal command may be writing.
        var lock: WriteLock?
        if let lockDirectory {
            do {
                lock = try WriteLock.acquire(in: lockDirectory)
            } catch {
                return "Cannot start now: \(error.localizedDescription)."
            }
        }
        defer { lock?.release() }
        self.owner = owner
        defer { self.owner = nil }
        await body()
        return nil
    }
}
