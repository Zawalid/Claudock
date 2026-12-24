import Foundation
import ClaudeAccountsCore

/// Turns what the engine read from the accounts' plugin and MCP files into what the Plugins and MCP pages show.
/// Pure: nothing here touches the disk.
enum RealPlugins {
    struct Input: Sendable {
        var accounts: [AccountCopy]
        var plugins: [String: AccountPlugins]
        /// Folder contents by install path (or marketplace folder) of every plugin that could be read.
        var contents: [String: PluginContents]
        /// What each marketplace lists, by marketplace name.
        var listings: [String: [ListedPluginInfo]]
        var projectServers: [(project: String, server: McpServerInfo)]
    }

    struct Built {
        var plugins: [LibraryPlugin]
        var markets: [Marketplace]
        var servers: [McpServer]
    }

    static func build(_ input: Input, now: Date) -> Built {
        let order = input.accounts.map(\.id)
        let mainId = (input.accounts.first(where: \.isDefault) ?? input.accounts.first)?.id ?? ""

        // Installed plugins: one row per id, with the accounts that have it and the accounts that run it.
        var ids: [String] = []
        var present: [String: Set<String>] = [:]
        var on: [String: Set<String>] = [:]
        var first: [String: (account: String, info: InstalledPluginInfo)] = [:]
        var versions: [String: [String: String]] = [:]
        for account in order {
            for info in input.plugins[account]?.installed ?? [] {
                if first[info.id] == nil { ids.append(info.id); first[info.id] = (account, info) }
                else if account == mainId { first[info.id] = (account, info) }
                present[info.id, default: []].insert(account)
                versions[info.id, default: [:]][account] = info.version
                if info.enabled { on[info.id, default: []].insert(account) }
            }
        }
        var listed: [String: ListedPluginInfo] = [:]
        for (market, list) in input.listings { for item in list { listed["\(item.name)@\(market)"] = item } }

        var plugins: [LibraryPlugin] = []
        var servers: [String: McpServer] = [:]
        var serverOrder: [String] = []
        func addServer(id: String, info: McpServerInfo, source: McpSource, account: String) {
            var env: [McpEnvVar] = []
            for key in info.envKeys { env.append(McpEnvVar(key: key, value: String(repeating: "\u{2022}", count: 8))) }
            let config = McpConfig(url: info.url, command: info.command, args: info.args, env: env, hasHeaders: info.hasHeaders)
            if servers[id] == nil {
                servers[id] = McpServer(
                    id: id, name: info.name, transport: info.transport == "http" ? "HTTP" : info.transport == "sse" ? "SSE" : "stdio",
                    source: source, config: config
                )
                serverOrder.append(id)
            }
            servers[id]?.configs[account] = config
            servers[id]?.accounts.insert(account)
        }

        for id in ids {
            guard let (_, info) = first[id] else { continue }
            let contents = input.contents[info.installPath] ?? PluginContents()
            let entry = listed[id]
            let parts = parts(of: contents)
            plugins.append(LibraryPlugin(
                id: id, name: info.name,
                by: !contents.author.isEmpty ? contents.author : (entry?.author.isEmpty == false ? entry?.author ?? "" : info.marketplace),
                desc: !contents.description.isEmpty ? contents.description : entry?.description ?? "",
                version: info.version.isEmpty ? contents.version : info.version,
                latest: (entry?.version.isEmpty == false ? entry?.version : nil) ?? (info.version.isEmpty ? contents.version : info.version),
                parts: summary(contents), installedOn: on[id] ?? [], market: false,
                present: present[id] ?? [], contents: parts, path: info.installPath, marketplace: info.marketplace,
                versions: versions[id] ?? [:], latestKnown: entry?.version.isEmpty == false
            ))
            plugins[plugins.count - 1].runsByItself = contents.runsByItself
            plugins[plugins.count - 1].installed = order.compactMap { account in input.plugins[account]?.installed.first { $0.id == id }?.installed }.min()
            for server in contents.servers {
                for account in order where on[id]?.contains(account) == true {
                    addServer(id: "\(info.name)/\(server.name)", info: server, source: .plugin(info.name), account: account)
                }
            }
        }

        // Marketplaces, merged by name across accounts, and what they list that is not installed anywhere.
        var markets: [Marketplace] = []
        var seen = Set<String>()
        var knownBy: [String: Set<String>] = [:]
        for account in order { for known in input.plugins[account]?.marketplaces ?? [] { knownBy[known.name, default: []].insert(account) } }
        for account in order {
            for known in input.plugins[account]?.marketplaces ?? [] where seen.insert(known.name).inserted {
                markets.append(Marketplace(
                    id: known.name, name: known.name, url: known.source,
                    count: input.listings[known.name]?.count ?? 0,
                    checked: known.lastUpdated.map { "Updated " + dayText($0, now: now) } ?? "Not updated yet",
                    builtin: known.name == "claude-plugins-official", accounts: knownBy[known.name] ?? []
                ))
                for item in input.listings[known.name] ?? [] where first["\(item.name)@\(known.name)"] == nil {
                    let contents = item.folder.flatMap { input.contents[$0] } ?? PluginContents()
                    plugins.append(LibraryPlugin(
                        id: "\(item.name)@\(known.name)", name: item.name, by: item.author.isEmpty ? known.name : item.author,
                        desc: item.description, version: item.version, latest: item.version, parts: summary(contents),
                        installedOn: [], market: true, present: [], contents: parts(of: contents), path: "", marketplace: known.name
                    ))
                }
            }
        }

        // The owner's own servers, and the ones written in project folders.
        for account in order {
            for server in input.plugins[account]?.servers ?? [] {
                addServer(id: server.name, info: server, source: .user, account: account)
            }
        }
        for (project, server) in input.projectServers {
            for account in order { addServer(id: "\(project)/\(server.name)", info: server, source: .project(project), account: account) }
        }
        return Built(plugins: plugins, markets: markets, servers: serverOrder.compactMap { servers[$0] })
    }

    static func parts(of contents: PluginContents) -> [PluginPart] {
        contents.skills.map { PluginPart(kind: .skill, name: $0) }
            + contents.agents.map { PluginPart(kind: .agent, name: $0) }
            + contents.servers.map { PluginPart(kind: .mcp, name: $0.name) }
            + contents.commands.map { PluginPart(kind: .command, name: $0) }
    }

    /// "2 skills, 1 agent, 1 MCP server", or "Contents not listed".
    static func summary(_ contents: PluginContents) -> String {
        var words: [String] = []
        if !contents.skills.isEmpty { words.append(Words.plural(contents.skills.count, "skill")) }
        if !contents.agents.isEmpty { words.append(Words.plural(contents.agents.count, "agent")) }
        if !contents.commands.isEmpty { words.append(Words.plural(contents.commands.count, "command")) }
        if !contents.servers.isEmpty { words.append(Words.plural(contents.servers.count, "MCP server")) }
        return words.isEmpty ? "Contents not listed" : words.joined(separator: ", ")
    }

    private static func dayText(_ date: Date, now: Date) -> String {
        let days = max(0, Int(now.timeIntervalSince(date) / 86_400))
        if days == 0 { return "today" }
        if days == 1 { return "yesterday" }
        return "\(days) days ago"
    }

    /// The Terminal line of an account's command with quoted arguments: `claude2 plugin install 'a@b'`.
    static func line(command: String, _ arguments: [String]) -> String {
        // Looked at one scalar at a time: some letters join the character after them into one.
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.@/:")
        return ([command] + arguments.map { $0.unicodeScalars.allSatisfy(plain.contains) ? $0 : TerminalLauncher.quote($0) })
            .joined(separator: " ")
    }
}
