import SwiftUI
import ClaudeAccountsCore

/// Plugins: what is installed, with one switch per account, and what the marketplaces offer.
struct PluginsPage: View {
    let model: AppModel

    enum Tab: Hashable { case installed, discover }
    enum Kind: Hashable { case all, mcp, skill, agent }

    @State private var tab = Tab.installed
    @State private var query = ""
    @State private var kind = Kind.all
    @State private var open: Set<String> = []
    @State private var tableWidth: CGFloat = 1000

    private var ctx: LibraryContext { LibraryContext(model: model) }
    private var lib: LibraryStore { model.workspace.library }
    private var installed: [LibraryPlugin] { lib.plugins.filter { !$0.market } }
    private var market: [LibraryPlugin] { lib.plugins.filter { $0.market } }
    private var updatable: [LibraryPlugin] { installed.filter(\.hasUpdate) }

    var body: some View {
        let ctx = ctx
        let updates = updatable
        Page {
            PageHead(
                "Plugins",
                subtitle: "\(installed.count) installed\(updateText(updates.count)). \(market.count) more to discover in \(Words.plural(lib.markets.count, "marketplace"))."
            ) {
                Button { model.presentAddFromGitHub() } label: { IconLabel("Add from GitHub", symbol: "link") }.buttonStyle(.line)
                if updates.isEmpty {
                    Button("Refresh marketplaces") {
                        let ids = ctx.accounts.map(\.id).filter { id in lib.markets.contains { $0.accounts.contains(id) } }
                        model.runClaude(["plugin", "marketplace", "update"], on: ids)
                    }.buttonStyle(.line)
                } else {
                    Button { ctx.updateAll() } label: { IconLabel(updates.count == 1 ? "Update 1 plugin" : "Update all \(updates.count)", symbol: "arrow.clockwise") }.buttonStyle(.keySmall)
                }
            }
            TabBar(
                items: [
                    .init(id: Tab.installed, title: "Installed", count: "\(installed.count)", warn: !updates.isEmpty),
                    .init(id: Tab.discover, title: "Discover", count: "\(market.count)"),
                ],
                selection: $tab
            )
            HStack(spacing: 6) {
                SearchField(prompt: tab == .installed ? "Search installed plugins" : "Search the marketplaces", text: $query, width: 250).padding(.trailing, 6)
                if tab == .discover {
                    Chip(title: "All", selected: kind == .all) { kind = .all }
                    Chip(title: "MCP servers", selected: kind == .mcp) { kind = .mcp }
                    Chip(title: "Skills", selected: kind == .skill) { kind = .skill }
                    Chip(title: "Agents", selected: kind == .agent) { kind = .agent }
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 22)
            Group {
                if tab == .installed { installedBody } else { discoverBody }
            }
            .padding(.top, 6)
        }
    }

    /// Never says "up to date" for plugins whose marketplace does not give a version to compare with.
    private func updateText(_ updates: Int) -> String {
        if updates > 0 { return ", \(updates) with an update" }
        if installed.isEmpty { return "" }
        let unknown = installed.filter { !$0.latestKnown }.count
        if unknown == 0 { return ", all up to date" }
        return unknown == installed.count ? "" : ", \(unknown) with no listed version to compare"
    }

    // MARK: Installed

    private var installedList: [LibraryPlugin] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return installed.filter { q.isEmpty || ($0.name + " " + $0.desc + " " + $0.by).lowercased().contains(q) }
    }

    @ViewBuilder
    private var installedBody: some View {
        let ctx = ctx
        let list = installedList
        if installed.isEmpty, !model.pluginFiles.loaded {
            EmptyNote(symbol: "shippingbox", title: "Reading your plugins", text: "One moment.")
        } else if installed.isEmpty {
            EmptyNote(symbol: "shippingbox", title: "No plugins installed", text: "Plugins bundle skills, agents and servers. Browse what the marketplaces offer and put it on the accounts you choose.") {
                Button { tab = .discover } label: { IconLabel("Discover plugins") }.buttonStyle(.keySmall)
            }
        } else if list.isEmpty {
            EmptyNote(symbol: "magnifyingglass", title: "No plugin matches", text: "Nothing installed is called or described like \(query).") {
                Button("Clear search") { query = "" }.buttonStyle(.line)
            }
        } else {
            let ids = ctx.accounts.map(\.id)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: 26)
                    TableHeadText("Plugin").padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
                    TableHeadText("Version").padding(.horizontal, 8).frame(width: narrow ? 140 : 196, alignment: .leading)
                    if showContents { TableHeadText("Contents").padding(.horizontal, 8).frame(width: narrow ? 96 : 132, alignment: .leading) }
                    ForEach(ids, id: \.self) { AccountColumnHead(ctx: ctx, id: $0).frame(width: 66) }
                    Color.clear.frame(width: 40)
                }
                HeadRule()
                ForEach(list) { plugin in
                    row(plugin, ids: ids)
                    if open.contains(plugin.id) { expansion(plugin) }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tableWidth = $0 }
            FootNote(title: "One switch per account", text: "Turning a plugin off on an account removes its skills and servers there only. Other accounts keep theirs.")
        }
    }

    /// In a small window the name needs the room: the update button goes under the version.
    private var narrow: Bool { tableWidth < 720 }
    /// With many accounts in a small window, what a plugin contains is left to the row's details.
    private var showContents: Bool { tableWidth - 32 - (narrow ? 140 : 196) - (narrow ? 96 : 132) - CGFloat(model.accounts.count) * 66 - 40 >= 150 }

    private func row(_ plugin: LibraryPlugin, ids: [String]) -> some View {
        let ctx = ctx
        let isOpen = open.contains(plugin.id)
        return HStack(spacing: 0) {
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Tone.faint)
                .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 26, alignment: .center).padding(.leading, 6)
            VStack(alignment: .leading, spacing: 0) {
                Text(plugin.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).frame(height: 20, alignment: .leading)
                Text(plugin.by).font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1).frame(height: 18, alignment: .leading)
            }
            .padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
            let version = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
            version {
                Text(plugin.versionText).font(.system(size: 13.5).monospacedDigit()).lineLimit(1)
                if plugin.hasUpdate {
                    Button("Update to \(plugin.latest)") { ctx.update(plugin) }.buttonStyle(UpdateButtonStyle())
                }
            }
            .padding(.horizontal, 8).frame(width: narrow ? 140 : 196, alignment: .leading)
            if showContents {
                Text(plugin.parts).font(.system(size: 12.5)).foregroundStyle(Tone.soft).lineLimit(2)
                    .padding(.horizontal, 8).frame(width: narrow ? 96 : 132, alignment: .leading)
            }
            ForEach(ids, id: \.self) { id in
                Toggle("\(plugin.name) on \(ctx.name(id))", isOn: Binding(
                    get: { plugin.installedOn.contains(id) },
                    set: { ctx.setPlugin(plugin, account: id, on: $0) }
                ))
                .labelsHidden().toggleStyle(AccentSwitchStyle())
                .frame(width: 66)
            }
            EllipsisMenu {
                if plugin.hasUpdate { Button("Update to \(plugin.latest)", systemImage: "arrow.clockwise") { ctx.update(plugin) } }
                Button(isOpen ? "Hide contents" : "Show contents", systemImage: "list.bullet") { toggle(plugin.id) }
                Button("Show in Finder", systemImage: "folder") { ctx.showInFinder(plugin.path) }
                Divider()
                Button("Uninstall everywhere", systemImage: "trash", role: .destructive) { ctx.confirmUninstall(plugin) }
            }
            .frame(width: 40)
        }
        .frame(minHeight: 60)
        .tableRow()
        .overlay(alignment: .bottom) { if isOpen { Rectangle().fill(Tone.shell).frame(height: 1) } }
        .onTapGesture { toggle(plugin.id) }
    }

    private func toggle(_ id: String) {
        if open.contains(id) { open.remove(id) } else { open.insert(id) }
    }

    private func symbol(_ kind: PluginPart.Kind) -> String {
        switch kind {
        case .skill: return "puzzlepiece.extension"
        case .agent: return "person.crop.square"
        case .mcp: return "point.3.connected.trianglepath.dotted"
        case .command: return "terminal"
        }
    }

    private func word(_ kind: PluginPart.Kind) -> String {
        switch kind {
        case .skill: return "Skills"
        case .agent: return "Agents"
        case .mcp: return "MCP servers"
        case .command: return "Commands"
        }
    }

    private func expansion(_ plugin: LibraryPlugin) -> some View {
        let ctx = ctx
        let parts = plugin.contents
        let kinds: [PluginPart.Kind] = [.skill, .agent, .mcp, .command].filter { kind in parts.contains { $0.kind == kind } }
        let where_ = ctx.names(ctx.accounts.map(\.id).filter { plugin.installedOn.contains($0) })
        return HStack(alignment: .top, spacing: 32) {
            VStack(alignment: .leading, spacing: 0) {
                Text(plugin.desc).font(.system(size: 13.5)).foregroundStyle(Tone.soft).frame(maxWidth: 520, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                if kinds.isEmpty {
                    kindLabel("Contents", first: true)
                    Text(plugin.parts).foregroundStyle(Tone.soft).font(.system(size: 13.5))
                }
                ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                    let own = parts.filter { $0.kind == kind }
                    kindLabel("\(word(kind)) \(own.count)", first: index == 0)
                    FlowLayout(spacing: 5) {
                        ForEach(own, id: \.name) { part in
                            HStack(spacing: 6) {
                                Image(systemName: symbol(kind)).font(.system(size: 11, weight: .medium))
                                Text(part.name)
                            }
                            .font(.system(size: 12)).foregroundStyle(Tone.soft)
                            .padding(.horizontal, 9).frame(height: 22)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Tone.tile))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                metaRow("From", plugin.by)
                metaRow("Version", plugin.version, number: true)
                metaRow("Latest", plugin.latest, number: true)
                metaRow("Installed on", where_.isEmpty ? "No account" : where_)
                metaRow("Folder", model.libraryFiles.shown(plugin.path), mono: true)
                HStack(spacing: 6) {
                    if plugin.hasUpdate { Button("Update to \(plugin.latest)") { ctx.update(plugin) }.buttonStyle(UpdateButtonStyle()) }
                    Button("Uninstall everywhere") { ctx.confirmUninstall(plugin) }.buttonStyle(DangerQuietStyle(small: true))
                }
                .padding(.top, 14)
            }
            .frame(width: 290)
        }
        .padding(.leading, 36).padding(.trailing, 16).padding(.top, 4).padding(.bottom, 18)
        .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
    }

    private func kindLabel(_ text: String, first: Bool) -> some View {
        Text(text.uppercased()).tracking(0.5).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tone.faint)
            .padding(.top, first ? 12 : 14).padding(.bottom, 6)
    }

    private func metaRow(_ key: String, _ value: String, number: Bool = false, mono: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(key).foregroundStyle(Tone.soft)
            Spacer(minLength: 8)
            Text(value)
                .font(mono ? .system(size: 11.5, design: .monospaced) : .system(size: 12.5))
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
        .font(.system(size: 12.5))
        .padding(.vertical, 3)
    }

    // MARK: Discover

    private var discoverList: [LibraryPlugin] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return market.filter { plugin in
            let matches = q.isEmpty || (plugin.name + " " + plugin.desc + " " + plugin.by).lowercased().contains(q)
            let parts = plugin.parts.lowercased()
            let fits: Bool
            switch kind {
            case .all: fits = true
            case .mcp: fits = parts.contains("mcp")
            case .skill: fits = parts.contains("skill")
            case .agent: fits = parts.contains("agent")
            }
            return matches && fits
        }
    }

    @ViewBuilder
    private var discoverBody: some View {
        let ctx = ctx
        let list = discoverList
        if list.isEmpty {
            if lib.markets.isEmpty, !model.pluginFiles.loaded {
                EmptyNote(symbol: "shippingbox", title: "Reading your marketplaces", text: "One moment.")
            } else if lib.markets.isEmpty {
                EmptyNote(symbol: "globe", title: "No marketplaces yet", text: "Add a marketplace to see the plugins it lists.")
            } else if market.isEmpty {
                EmptyNote(symbol: "checkmark.circle", title: "Everything is installed", text: "Every plugin from your marketplaces is on at least one account.")
            } else {
                EmptyNote(symbol: "magnifyingglass", title: "No plugin matches", text: "Nothing in the marketplaces is called or described like \(query.isEmpty ? "this" : query).") {
                    Button("Clear search") { query = ""; kind = .all }.buttonStyle(.line)
                }
            }
        } else {
            VStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, plugin in
                    if index > 0 { RowRule() }
                    HStack(spacing: 14) {
                        LetterTile(letter: String(plugin.name.prefix(1)).uppercased(), color: ProjectHue.color(for: plugin.name), size: 34)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(plugin.name).font(.system(size: 14, weight: .semibold))
                                Text(plugin.by).font(.system(size: 14)).foregroundStyle(Tone.faint).padding(.leading, 0)
                            }
                            .lineLimit(1)
                            Text(plugin.desc).font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(plugin.parts).font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1)
                        Text("v\(plugin.version)").font(.system(size: 13).monospacedDigit()).foregroundStyle(Tone.faint)
                        Button("Install") { ctx.presentInstall(plugin) }.buttonStyle(.lineSmall)
                    }
                    .frame(minHeight: 40)
                    .rowSurface()
                }
            }
        }
        marketplaces
    }

    private var marketplaces: some View {
        let ctx = ctx
        return VStack(alignment: .leading, spacing: 0) {
            SectionHead("Marketplaces", count: "\(lib.markets.count)") {
                Button { ctx.presentAddMarketplace() } label: { IconLabel("Add a marketplace", symbol: "plus") }.buttonStyle(.lineSmall)
            }
            .padding(.bottom, 4)
            ForEach(Array(lib.markets.enumerated()), id: \.element.id) { index, market in
                if index > 0 { RowRule() }
                HStack(spacing: 14) {
                    IconTile(symbol: "globe", size: 28, tint: Tone.soft, background: Tone.rowHover)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(market.name).font(.system(size: 14, weight: .semibold))
                        Text(market.url).font(.system(size: 12, design: .monospaced)).foregroundStyle(Tone.faint)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 14) {
                        Text(Words.plural(market.count, "plugin"))
                        Text(market.checked)
                        if market.builtin { Tag("Built in") } else {
                            Button {
                                ctx.confirm(
                                    symbol: "trash", title: "Remove \(market.name)?",
                                    body: "Terminal runs claude plugin marketplace remove \(market.name). Plugins installed from it may be removed with it.",
                                    ok: "Remove", danger: true
                                ) {
                                    model.runClaude(["plugin", "marketplace", "remove", market.name], on: ctx.accounts.map(\.id).filter { market.accounts.contains($0) })
                                }
                            } label: {
                                Image(systemName: "trash").font(.system(size: 14, weight: .medium)).foregroundStyle(Tone.soft).frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain).help("Remove")
                        }
                    }
                    .font(.system(size: 12.5)).foregroundStyle(Tone.faint)
                }
                .padding(.horizontal, 10).padding(.vertical, 12)
            }
        }
        .padding(.top, 34)
    }
}
