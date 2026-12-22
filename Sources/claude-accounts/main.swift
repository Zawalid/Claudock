import ClaudeAccountsCore
import Dispatch
import Foundation

/// Thin entry point: parse the arguments, run the command from the library, exit with its code.
private func write(_ text: String, to handle: FileHandle) {
    handle.write(Data((text + "\n").utf8))
}

let output = RunnerOutput(
    out: { write($0, to: .standardOutput) },
    err: { write($0, to: .standardError) }
)

/// Set by SIGINT (Ctrl-C) during `backup`; the copy loop reads it between files and chunks and stops cleanly.
private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    var value: Bool { lock.withLock { raised } }
    /// Returns whether it was already raised.
    func raise() -> Bool { lock.withLock { defer { raised = true }; return raised } }
}

/// Ignores the default SIGINT action and raises `flag` instead. Not main-actor isolated on purpose: the
/// handler runs on a global queue, not on the main thread (which is busy running the command).
private nonisolated func raiseOnInterrupt(_ flag: CancelFlag) -> any DispatchSourceSignal {
    signal(SIGINT, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    // The first Ctrl-C asks the copy to stop cleanly; a second one ends the process at once (exit 130). The file
    // being copied then leaves a `.partial-<uuid>` file in the backup, which the next run removes.
    source.setEventHandler { @Sendable in
        if flag.raise() { exit(130) }
    }
    source.resume()
    return source
}

do {
    let command = try parseArguments(Array(CommandLine.arguments.dropFirst()))
    var context = RunnerContext.fromEnvironment()
    // Only `backup` takes over SIGINT. Every other command keeps the default, which ends the process at once.
    let cancel = CancelFlag()
    var interrupt: (any DispatchSourceSignal)?
    if case .backup = command {
        interrupt = raiseOnInterrupt(cancel)
        context.isCancelled = { cancel.value }
    }
    let status = runCommand(command, context: context, output: output)
    interrupt?.cancel()
    exit(status)
} catch {
    write("claude-accounts: \(error.localizedDescription)", to: .standardError)
    write(usageText, to: .standardError)
    exit(1)
}
