import Foundation

/// What an account lacks of the plugins and MCP servers another has, as the `claude` commands that would add them.
/// It only adds: nothing the account already has is changed, switched or removed.
struct AccountMatch: Equatable {
    /// One thing to add, with the arguments that add it.
    struct Addition: Equatable, Identifiable {
        var id: String
        var name: String
        var arguments: [String]
    }

    /// A server that has to be added by hand, and why.
    struct ByHand: Equatable, Identifiable {
        var name: String
        var why: String
        var id: String { name }
    }

    var marketplaces: [Addition] = []
    var plugins: [Addition] = []
    var servers: [Addition] = []
    var byHand: [ByHand] = []

    /// In the order they have to run: a plugin needs its marketplace first.
    var commands: [[String]] { (marketplaces + plugins + servers).map(\.arguments) }
    /// Nothing that can be run.
    var isEmpty: Bool { plugins.isEmpty && servers.isEmpty }

    init(plugins known: [LibraryPlugin], markets: [Marketplace], servers configured: [McpServer], from source: String, to target: String) {
        // One that is there and switched off was switched off on purpose, so it is left that way.
        let missing = known.filter { !$0.market && $0.installedOn.contains(source) && !$0.present.contains(target) }
        plugins = missing.map { Addition(id: $0.id, name: $0.name, arguments: ["plugin", "install", $0.id]) }
        let needed = Set(missing.map(\.marketplace))
        marketplaces = markets.filter { needed.contains($0.id) && !$0.accounts.contains(target) && !$0.url.isEmpty }
            .map { Addition(id: $0.id, name: $0.name, arguments: ["plugin", "marketplace", "add", $0.url]) }
        // A plugin's server comes with its plugin, and a project's is read from the project's folder.
        for server in configured where server.source == .user && server.accounts.contains(source) && !server.accounts.contains(target) {
            switch server.addArguments(from: source) {
            case .success(let arguments): servers.append(Addition(id: server.id, name: server.name, arguments: arguments))
            case .failure(let refusal): byHand.append(ByHand(name: server.name, why: refusal.why))
            }
        }
    }
}

extension McpServer {
    struct CopyRefusal: Error, Equatable { var why: String }

    /// The `claude mcp add` arguments that give an account a copy of this server as `source` has it, or why it cannot
    /// be copied safely.
    func addArguments(from source: String) -> Result<[String], CopyRefusal> {
        guard let config = configs[source] ?? config else { return .failure(CopyRefusal(why: "its settings could not be read")) }
        if config.hasHeaders { return .failure(CopyRefusal(why: "it sends headers that may hold keys, which are not read")) }
        if !config.env.isEmpty { return .failure(CopyRefusal(why: "it uses environment variables, whose values are not read")) }
        if let url = config.url { return .success(["mcp", "add", "--scope", "user", "--transport", transport == "SSE" ? "sse" : "http", name, url]) }
        guard let command = config.command else { return .failure(CopyRefusal(why: "it has no command or address")) }
        return .success(["mcp", "add", "--scope", "user", name, "--", command] + config.args)
    }
}

extension AppModel {
    /// What `id` lacks of what the main account has. Nil when it lacks nothing that can be added, when it is the main
    /// one, or while the files are not read yet.
    func accountMatch(into id: String) -> AccountMatch? {
        guard pluginFiles.loaded, let main = summaries.first(where: \.isMain), main.id != id else { return nil }
        let library = workspace.library
        let match = AccountMatch(plugins: library.plugins, markets: library.markets, servers: library.servers, from: main.id, to: id)
        return match.isEmpty ? nil : match
    }

    func matchBlockedReason(_ id: String) -> String? {
        writeGate.busyReason ?? (command(for: id).isEmpty ? "\(accountLabel(id)) has no Terminal command." : nil)
    }

    /// One Terminal window runs them in turn, so every line is seen.
    func runMatch(_ match: AccountMatch, into id: String) {
        runClaude(
            match.commands.map { (account: id, arguments: $0) },
            said: "\(Words.plural(match.commands.count, "command")) for \(accountLabel(id))"
        )
    }
}
