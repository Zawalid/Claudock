import Foundation

extension AppModel {
    /// Runs `claude <arguments>` in Terminal, once for each account in `ids`, each with that account's own command.
    /// The owner sees every line run. `writes` is false for a command that only reads, which read only mode lets through.
    func runClaude(_ arguments: [String], on ids: [String], writes: Bool = true, directory: String? = nil) {
        runClaude(ids.map { ($0, arguments) }, writes: writes, directory: directory)
    }

    /// The same with different arguments per account. `said` stands for the lines in the message when there are many.
    func runClaude(_ steps: [(account: String, arguments: [String])], writes: Bool = true, directory: String? = nil, said: String? = nil) {
        guard !steps.isEmpty else { return }
        if writes, let reason = writeGate.busyReason {
            notify(reason)
            return
        }
        // An account with no command is left out: an empty one would run `plugin` or `mcp` as a program.
        let able = steps.filter { !command(for: $0.account).isEmpty }
        let without = steps.map(\.account).filter { command(for: $0).isEmpty }
        let skipped = Set(without).sorted().map { accountLabel($0) }.joined(separator: ", ")
        guard !able.isEmpty else {
            notify("\(skipped) has no Terminal command, so nothing was run.")
            return
        }
        let lines = able.map { RealPlugins.line(command: shellCommand(for: $0.account), $0.arguments) }
        let named = able.map { RealPlugins.line(command: command(for: $0.account), $0.arguments) }
        openInTerminal(command: lines.joined(separator: "; "), directory: directory, named: said ?? named.joined(separator: "; "))
        if !without.isEmpty { notify("Opened Terminal. Left out \(skipped): no Terminal command.") }
    }
}
