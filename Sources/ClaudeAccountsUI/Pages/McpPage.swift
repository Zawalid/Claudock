import SwiftUI
import ClaudeAccountsCore

/// MCP servers: which account has which server in its files, with a panel for its config and actions. Whether one
/// starts is asked of Claude Code in Terminal.
///
struct McpPage: View {
    let model: AppModel

    enum Filter: Hashable { case all, plugin, user }

    @State private var query = ""
    @State private var filter = Filter.all
    @State private var chosenAccount: String?
    @State private var listWidth: CGFloat = 800

    private var ctx: LibraryContext { LibraryContext(model: model) }
    private var lib: LibraryStore { model.workspace.library }

    private var filtered: [McpServer] {
        lib.servers.filter { server in
            let q = query.trimmingCharacters(in: .whitespaces).lowercased()
            if filter == .plugin, !server.isPlugin { return false }
            if filter == .user, server.isPlugin { return false }
            return q.isEmpty || (server.name + " " + sourceText(server) + " " + server.transport).lowercased().contains(q)
        }
    }

    private var selected: McpServer? { lib.selectedServer.flatMap { lib.server($0) } }
    private var showExtras: Bool { selected == nil || listWidth >= 600 }

    private func sourceText(_ server: McpServer) -> String {
        switch server.source {
        case .plugin(let name): return "plugin \(name)"
        case .project(let name): return "project \(name)"
        case .user: return "you added it"
        }
    }

    var body: some View {
        let ctx = ctx
        let pluginCount = lib.servers.filter(\.isPlugin).count
        LibraryFrame {
            PageHead(
                "MCP servers",
                subtitle: "\(lib.servers.count) servers, \(pluginCount) from plugins. Read from your accounts' files; whether each one starts is checked in Terminal."
            ) {
                Button { ctx.presentAddServer() } label: { IconLabel("Add a server", symbol: "plus") }.buttonStyle(.keySmall)
            }
            LibraryToolbar {
                SearchField(prompt: "Search servers", text: $query, width: 250).padding(.trailing, 6)
                Chip(title: "All", count: lib.servers.count, selected: filter == .all) { filter = .all }
                Chip(title: "From plugins", count: pluginCount, selected: filter == .plugin) { filter = .plugin }
                Chip(title: "Added by you", count: lib.servers.count - pluginCount, selected: filter == .user) { filter = .user }
            } legend: {
                McpStatus(added: true).font(.system(size: 12))
            }
        } content: {
            HStack(alignment: .top, spacing: 36) {
                list
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { listWidth = $0 }
                if let selected {
                    detail(selected).frame(width: 340)
                }
            }
            .padding(.top, 14)
        }
    }

    // MARK: List

    @ViewBuilder
    private var list: some View {
        let servers = filtered
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if lib.servers.isEmpty, !model.pluginFiles.loaded {
                    EmptyNote(symbol: "point.3.connected.trianglepath.dotted", title: "Reading your servers", text: "One moment.")
                } else if lib.servers.isEmpty {
                    EmptyNote(symbol: "point.3.connected.trianglepath.dotted", title: "No MCP servers yet", text: "An MCP server gives Claude new tools, like your calendar or a database. Add one to one account, or to all.") {
                        Button { ctx.presentAddServer() } label: { IconLabel("Add a server") }.buttonStyle(.keySmall)
                    }
                } else if servers.isEmpty {
                    EmptyNote(symbol: "magnifyingglass", title: "No server matches", text: query.isEmpty ? "No server fits these filters." : "Nothing is called or described like \(query).") {
                        Button("Clear search and filters") { query = ""; filter = .all }.buttonStyle(.line)
                    }
                } else {
                    table(servers)
                }
            }
            .padding(.bottom, 40)
        }
        .scrollIndicators(.never)
    }

    private func table(_ servers: [McpServer]) -> some View {
        let ctx = ctx
        let ids = ctx.accounts.map(\.id)
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                TableHeadText("Server").padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
                if showExtras {
                    TableHeadText("Type").padding(.horizontal, 8).frame(width: 78, alignment: .leading)
                    TableHeadText("From").padding(.horizontal, 8).frame(width: 156, alignment: .leading)
                }
                ForEach(ids, id: \.self) { AccountColumnHead(ctx: ctx, id: $0).frame(width: 84) }
            }
            HeadRule()
            ForEach(servers) { server in
                HStack(spacing: 0) {
                    Text(server.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        .padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
                    if showExtras {
                        Tag(server.transport).padding(.horizontal, 8).frame(width: 78, alignment: .leading)
                        fromLabel(server).padding(.horizontal, 8).frame(width: 156, alignment: .leading)
                    }
                    ForEach(ids, id: \.self) { id in
                        McpStatus(added: server.accounts.contains(id), showWord: showExtras).frame(width: 84)
                    }
                }
                .frame(minHeight: 43)
                .tableRow(selected: lib.selectedServer == server.id)
                .onTapGesture {
                    chosenAccount = nil
                    lib.selectedServer = lib.selectedServer == server.id ? nil : server.id
                }
            }
        }
    }

    private func fromLabel(_ server: McpServer) -> some View {
        let (symbol, text): (String, String) = {
            switch server.source {
            case .plugin(let name): return ("shippingbox", "Plugin \(name)")
            case .project(let name): return ("folder", "Project \(name)")
            case .user: return ("person", "You added it")
            }
        }()
        return HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(Tone.faint)
            Text(text).lineLimit(1)
        }
        .font(.system(size: 12.5)).foregroundStyle(Tone.soft)
    }

    // MARK: Detail

    private func accountFor(_ server: McpServer) -> String {
        let ids = ctx.accounts.map(\.id)
        if let chosenAccount, ids.contains(chosenAccount) { return chosenAccount }
        return ids.first(where: server.accounts.contains) ?? ids.first ?? ""
    }

    private func detail(_ server: McpServer) -> some View {
        let ctx = ctx
        let ids = ctx.accounts.map(\.id)
        let aid = accountFor(server)
        let added = server.accounts.contains(aid)
        let name = ctx.name(aid)
        let missing = ids.filter { !server.accounts.contains($0) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                DetailHead(symbol: "point.3.connected.trianglepath.dotted", title: server.name, close: { lib.selectedServer = nil }) {
                    Tag(server.transport)
                }
                fromLabel(server).padding(.top, 14)
                PanelTitle("On each account")
                VStack(spacing: 0) {
                    ForEach(ids, id: \.self) { id in
                        Button { chosenAccount = id } label: {
                            HStack(spacing: 8) {
                                ctx.avatar(id, 18)
                                Text(ctx.name(id)).font(.system(size: 13.5, weight: .semibold))
                                Spacer(minLength: 4)
                                if server.accounts.contains(id) {
                                    McpStatus(added: true)
                                } else {
                                    Text("Not added").font(.system(size: 12.5)).foregroundStyle(Tone.faint)
                                }
                            }
                            .padding(.horizontal, 8).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(id == aid ? Tone.chosen : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, -8).padding(.top, 4)
                if added {
                    PanelTitle("Config on \(name)")
                    CodeBox(text: AttributedString(configText(server, aid)), size: 12, wrap: false).padding(.top, 6)
                    Text(configFile(server, aid) + (server.isPlugin ? ". Read only." : ""))
                        .font(.system(size: 12)).foregroundStyle(Tone.faint).padding(.top, 6)
                    PanelTitle("Is it working?")
                    Text("This page reads the files; it does not start the server. Terminal asks Claude Code on \(name) to try it and shows the answer.")
                        .font(.system(size: 13.5)).foregroundStyle(Tone.soft).fixedSize(horizontal: false, vertical: true)
                    Button { check(server, on: aid) } label: { IconLabel("Check in Terminal", symbol: "terminal") }
                        .buttonStyle(.line).padding(.top, 10)
                } else {
                    PanelTitle(name)
                    Text(server.isPlugin
                        ? "\(server.name) is not on \(name). It comes with a plugin: install that plugin there, in Plugins."
                        : "\(server.name) is not added on \(name). Add it and Claude there can use its tools.")
                        .font(.system(size: 13.5)).foregroundStyle(Tone.soft).fixedSize(horizontal: false, vertical: true)
                }
                FlowLayout(spacing: 6) {
                    // A plugin's server comes with its plugin: it is installed there, not copied.
                    if !server.isPlugin {
                        ForEach(missing, id: \.self) { id in
                            Button("Add to \(ctx.name(id))") { add(server, to: id, from: aid) }.buttonStyle(.line)
                        }
                    }
                    if added, isUser(server) {
                        Button("Remove from \(name)") { remove(server, aid) }.buttonStyle(DangerQuietStyle())
                    }
                    if server.isPlugin {
                        Button("Managed in Plugins") { model.selection = .plugins }.buttonStyle(.quiet)
                    }
                }
                .padding(.top, 18)
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
    }

    // MARK: Config

    private func effectiveConfig(_ server: McpServer, _ account: String) -> McpConfig {
        server.configs[account] ?? server.config ?? McpConfig(command: server.id)
    }

    private func configText(_ server: McpServer, _ account: String) -> String {
        let config = effectiveConfig(server, account)
        func q(_ text: String) -> String { "\"\(text)\"" }
        var rows: [String] = []
        if let url = config.url {
            rows += ["    \"type\": \(q(server.transport == "SSE" ? "sse" : "http"))", "    \"url\": \(q(url))"]
        } else {
            rows.append("    \"command\": \(q(config.command ?? server.id))")
            rows.append("    \"args\": [\(config.args.map(q).joined(separator: ", "))]")
            if !config.env.isEmpty {
                rows.append("    \"env\": {\n" + config.env.map { "      \(q($0.key)): \(q($0.value))" }.joined(separator: ",\n") + "\n    }")
            }
        }
        return ["{", "  \(q(server.id)): {", rows.joined(separator: ",\n"), "  }", "}"].joined(separator: "\n")
    }

    private func configFile(_ server: McpServer, _ account: String) -> String {
        switch server.source {
        case .plugin(let name): return "from the plugin \(name)"
        case .project(let name): return ".mcp.json in the folder of \(name)"
        case .user: return "your Claude Code settings, \(ctx.cliDir(account))"
        }
    }

    // MARK: Actions

    private func isUser(_ server: McpServer) -> Bool {
        if case .user = server.source { return true }
        return false
    }

    /// The `claude mcp add` arguments that give an account a copy of a server as `source` has it, or why it cannot be
    /// copied safely.
    private func addArguments(_ server: McpServer, from source: String) -> Result<[String], CopyRefusal> {
        guard let config = server.configs[source] ?? server.config else { return .failure(CopyRefusal(why: "its settings could not be read")) }
        if config.hasHeaders { return .failure(CopyRefusal(why: "it sends headers that may hold keys, which are not read")) }
        if !config.env.isEmpty { return .failure(CopyRefusal(why: "it uses environment variables, whose values are not read")) }
        if let url = config.url { return .success(["mcp", "add", "--scope", "user", "--transport", server.transport == "SSE" ? "sse" : "http", server.name, url]) }
        guard let command = config.command else { return .failure(CopyRefusal(why: "it has no command or address")) }
        return .success(["mcp", "add", "--scope", "user", server.name, "--", command] + config.args)
    }

    private struct CopyRefusal: Error { var why: String }

    /// Asks Claude Code to try the server. A project's server is only seen from the project's folder.
    private func check(_ server: McpServer, on account: String) {
        var directory: String?
        if case .project(let name) = server.source { directory = model.workspace.sessions.project(id: name)?.full }
        model.runClaude(["mcp", "list"], on: [account], writes: false, directory: directory)
    }

    private func add(_ server: McpServer, to account: String, from source: String) {
        switch addArguments(server, from: source) {
        case .success(let arguments): model.runClaude(arguments, on: [account])
        case .failure(let refusal):
            ctx.notify("\(server.name) is not copied: \(refusal.why). Add it on \(ctx.name(account)) in Terminal with its own values.")
        }
    }

    private func remove(_ server: McpServer, _ account: String) {
        let ctx = ctx
        ctx.confirm(
            symbol: "trash", title: "Remove \(server.name) from \(ctx.name(account))?",
            body: "Terminal runs claude mcp remove for \(server.name) on \(ctx.name(account)). The other accounts are not touched.",
            ok: "Remove", danger: true
        ) {
            model.runClaude(["mcp", "remove", "--scope", "user", server.name], on: [account])
        }
    }
}
