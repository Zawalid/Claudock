import Foundation
import ClaudeAccountsCore

/// How fresh limit numbers are fetched: each account's own Claude Code. Tests pass their own; only the real app
/// passes `.system`.
public struct UsageAsker: Sendable {
    public var findClaude: @Sendable (_ home: URL) -> String?
    public var run: @Sendable (_ program: String, _ arguments: [String], _ environment: [String: String]) async -> ClaudeOutput

    public init(
        findClaude: @escaping @Sendable (URL) -> String?,
        run: @escaping @Sendable (String, [String], [String: String]) async -> ClaudeOutput
    ) {
        self.findClaude = findClaude
        self.run = run
    }

    /// No Claude Code.
    public static let none = UsageAsker(
        findClaude: { _ in nil }, run: { _, _, _ in ClaudeOutput(text: "Claude Code is not run here.") }
    )

    public static let system = UsageAsker(
        findClaude: { ClaudeAccountsCore.findClaude(home: $0) },
        run: { program, arguments, environment in
            // It waits for the program, so it gets a thread of its own.
            await withCheckedContinuation { next in
                DispatchQueue.global(qos: .userInitiated).async {
                    next.resume(returning: claudeOutput(program, arguments, environment: environment, timeout: 45))
                }
            }
        }
    )
}
