import SwiftUI
import ClaudeAccountsCore

/// Skills, agents, plugins, MCP servers and instructions of one account.
struct AccountLibraryTab: View {
    let model: AppModel
    let account: AccountCopy

    private var lib: LibraryStore { model.workspace.library }
    private var isMain: Bool { account.isDefault }
    private var mainID: String { model.mainAccount?.id ?? "main" }

    private var ctx: LibraryContext { LibraryContext(model: model) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            skills
            agents
            plugins
            servers
            instructions
        }
    }

    // MARK: Rows

    private func row<Trailing: View>(_ title: String, tag: String? = nil, detail: String, dim: Bool = false, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(dim ? Tone.soft : Tone.text)
                    if let tag { Tag(tag) }
                }
                Text(detail).font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 6).padding(.vertical, 10)
    }

    private func holdingSeg(_ item: LibraryItem) -> some View {
        Group {
            if isMain || !ctx.canShare(item) {
                Tag("Its own")
            } else {
                Seg(
                    items: [.init(id: Holding.own, title: "Its own"), .init(id: Holding.shared, title: "Main's")],
                    selection: Binding(
                        get: { item.has[account.id] ?? .own },
                        set: { new in
                            guard item.has[account.id] != new else { return }
                            if new == .shared { ctx.shareMains(item, with: account.id) } else { ctx.makeOwnCopy(item, on: account.id) }
                        }
                    )
                )
            }
        }
    }

    private func rows<T: Identifiable>(_ items: [T], @ViewBuilder row: @escaping (T) -> some View) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            if index > 0 { RowRule() }
            row(item)
        }
    }

    // MARK: Sections

    private var skills: some View {
        let mine = lib.skills.filter { $0.has[account.id] != nil }
        let missing = lib.skills.filter { $0.has[account.id] == nil }
        return VStack(alignment: .leading, spacing: 0) {
            SectionHead("Skills", count: "\(mine.count)") { LinkButton("All skills") { model.selection = .skills } }
            if mine.isEmpty { none("No skills in \(account.label).") }
            rows(mine) { item in
                row(item.name, detail: item.desc) { holdingSeg(item) }
            }
            if !missing.isEmpty {
                GroupLabel("Available from other accounts", count: missing.count).padding(.top, -4)
                rows(missing) { item in
                    row(item.name, detail: item.desc, dim: true) {
                        HStack(spacing: 8) {
                            Button("Add a copy") { ctx.addCopy(item, to: account.id) }
                                .buttonStyle(.lineSmall)
                            if !isMain, item.has[mainID] == .own, ctx.canShare(item) {
                                Button("Use Main's") { ctx.shareMains(item, with: account.id) }
                                .buttonStyle(.lineSmall)
                            }
                        }
                    }
                }
            }
        }
        .padding(.top, 28)
    }

    private var agents: some View {
        let mine = lib.agents.filter { $0.has[account.id] != nil }
        return VStack(alignment: .leading, spacing: 0) {
            SectionHead("Agents", count: "\(mine.count)") { LinkButton("All agents") { model.selection = .agents } }
            if mine.isEmpty { none("No agents in \(account.label).") }
            rows(mine) { item in row(item.name, detail: item.desc) { holdingSeg(item) } }
        }
        .padding(.top, 34)
    }

    private var plugins: some View {
        let mine = lib.plugins.filter { !$0.market && ($0.installedOn.contains(account.id) || $0.present.contains(account.id)) }
        return VStack(alignment: .leading, spacing: 0) {
            SectionHead("Plugins", count: "\(mine.count)") { LinkButton("All plugins") { model.selection = .plugins } }
            if mine.isEmpty { none("No plugins in \(account.label).") }
            rows(mine) { plugin in
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(plugin.name).font(.system(size: 14, weight: .medium))
                            Text(plugin.version).font(.system(size: 12.5)).foregroundStyle(Tone.faint)
                        }
                        Text(plugin.desc).font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if plugin.hasUpdate {
                        Button("Update to \(plugin.latest)") { ctx.update(plugin) }
                            .buttonStyle(.lineSmall)
                    }
                    Toggle(plugin.name, isOn: Binding(
                        get: { plugin.installedOn.contains(account.id) },
                        set: { ctx.setPlugin(plugin, account: account.id, on: $0) }
                    ))
                    .labelsHidden().toggleStyle(.accentSwitch)
                }
                .padding(.horizontal, 6).padding(.vertical, 10)
            }
        }
        .padding(.top, 34)
    }

    private var servers: some View {
        let mine = lib.servers.filter { $0.accounts.contains(account.id) }
        return VStack(alignment: .leading, spacing: 0) {
            SectionHead("MCP servers", count: "\(mine.count)") { LinkButton("All servers") { model.selection = .mcp } }
            if mine.isEmpty { none("No MCP servers in \(account.label).") }
            rows(mine) { server in
                Button { lib.selectedServer = server.id; model.selection = .mcp } label: {
                    row(server.name, tag: server.transport, detail: sourceText(server.source)) {
                        StatusLabel("Configured", mood: .plain)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 34)
    }

    private func none(_ text: String) -> some View {
        Text(text).font(.system(size: 13.5)).foregroundStyle(Tone.soft).padding(.top, 8)
    }

    private func sourceText(_ source: McpSource) -> String {
        switch source {
        case .plugin(let name): return "Plugin \(name)"
        case .project(let name): return "Project \(name)"
        case .user: return "Your settings"
        }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHead("Instructions")
            row(
                "CLAUDE.md",
                detail: isMain ? "Read by every account that shares it" : lib.isShared(account.id) ? "This account reads Main's file" : "This account has its own file"
            ) {
                Button("Open") { model.selection = .instructions }.buttonStyle(.lineSmall)
            }
        }
        .padding(.top, 34)
    }
}
