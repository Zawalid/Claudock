import AppKit
import SwiftUI
import ClaudeAccountsCore

/// What the buttons of the account pages do.
extension AppModel {
    /// Terminal: opens Terminal and starts the account's command.
    func startInTerminal(_ account: AccountCopy) {
        guard let command = summary(for: account).command else { return }
        openInTerminal(command: shellCommand(for: account.id), named: command)
    }

    func copyToPasteboard(_ text: String, said: String? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        notify(said ?? "Copied \(text)")
    }

    func showInFinder(_ path: String) {
        reveal(path: resolvedPath(path))
    }
}

/// What an account holds, for the pages that summarise an account.
struct AccountFacts: Equatable, Sendable {
    var skillsOwn = 0, skillsShared = 0
    var agentsOwn = 0, agentsShared = 0, commands = 0
    var plugins = 0, pluginUpdates = 0
    var mcp = 0

    var skills: Int { skillsOwn + skillsShared }
    var agents: Int { agentsOwn + agentsShared }
    var libraryTotal: Int { skills + agents + plugins + mcp }
}

extension AppModel {
    /// Library counts of an account.
    func facts(for id: String) -> AccountFacts {
        var facts = AccountFacts()
        let lib = workspace.library
        for item in lib.skills {
            switch item.has[id] {
            case .own: facts.skillsOwn += 1
            case .shared: facts.skillsShared += 1
            case nil: break
            }
        }
        for item in lib.agents {
            switch item.has[id] {
            case .own: facts.agentsOwn += 1
            case .shared: facts.agentsShared += 1
            case nil: break
            }
        }
        facts.commands = lib.commands.filter { $0.has[id] != nil }.count
        let installed = lib.plugins.filter { !$0.market && $0.installedOn.contains(id) }
        facts.plugins = installed.count
        facts.pluginUpdates = installed.filter(\.hasUpdate).count
        facts.mcp = lib.servers.filter { $0.accounts.contains(id) }.count
        return facts
    }
}
