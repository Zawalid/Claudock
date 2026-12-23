import SwiftUI
import ClaudeAccountsCore

/// Unused: the plugins, skills and MCP servers that are switched on and that no conversation has called for a while, with
/// the switch beside each one.
struct UnusedPage: View {
    let model: AppModel

    enum Tab: Hashable { case unused, used, unknown, off }

    @State private var tab = Tab.unused

    private var ctx: LibraryContext { LibraryContext(model: model) }

    var body: some View {
        let ctx = ctx
        let items = model.unusedItems
        let groups = Dictionary(grouping: items) { Self.tab(of: $0.state) }
        let unused = groups[.unused] ?? []
        let switchable = unused.filter { $0.kind != .server }
        let shown = groups[tab] ?? []
        Page {
            PageHead("Unused", subtitle: subtitle) {
                if tab == .unused, !switchable.isEmpty {
                    Button(switchable.count == 1 ? "Turn off 1 item" : "Turn off all \(switchable.count)") { confirmTurnOff(switchable) }.buttonStyle(.line)
                }
            }
            if model.toolUse.use == nil || !model.pluginFiles.loaded {
                EmptyNote(symbol: "minus.circle", title: "Reading your conversations", text: "The first time takes a moment.")
            } else if items.isEmpty {
                EmptyNote(symbol: "minus.circle", title: "Nothing to look at yet", text: "Plugins, skills and MCP servers you add to an account show up here.")
            } else {
                TabBar(items: tabs(groups), selection: $tab)
                if shown.isEmpty {
                    EmptyNote(symbol: "checkmark.circle", title: emptyTitle, text: emptyText)
                } else {
                    table(shown, ctx: ctx)
                }
                if tab == .unused, let waiting = groups[.unknown]?.count {
                    FootNote(title: "\(waiting) cannot be judged", text: "They work without being called, have nothing to call, or were added recently, so they are never listed as unused.") {
                        Button("Show them") { tab = .unknown }.buttonStyle(.line)
                    }
                }
            }
        }
    }

    private static func tab(of state: UnusedItem.State) -> Tab {
        switch state {
        case .unused: .unused
        case .used: .used
        case .unknown: .unknown
        case .off: .off
        }
    }

    private var subtitle: String {
        var text = "Switched on, and not used in Claude Code in the last \(RealUnused.days) days, going by its own counts and your conversations. All accounts are counted together."
        if let since = model.toolUse.use?.since {
            let day = Date(timeIntervalSince1970: TimeInterval(since)).formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "en_GB")))
            text += " The conversations on this Mac go back to \(day)."
        }
        return text
    }

    private func tabs(_ groups: [Tab: [UnusedItem]]) -> [TabBar<Tab>.Item] {
        var out: [TabBar<Tab>.Item] = [
            .init(id: .unused, title: "Unused", count: "\(groups[.unused]?.count ?? 0)"),
            .init(id: .used, title: "Used", count: "\(groups[.used]?.count ?? 0)"),
            .init(id: .unknown, title: "Cannot tell", count: "\(groups[.unknown]?.count ?? 0)"),
        ]
        if let off = groups[.off]?.count { out.append(.init(id: .off, title: "Off", count: "\(off)")) }
        return out
    }

    private var emptyTitle: String {
        switch tab {
        case .unused: "Everything switched on has been used"
        case .used: "Nothing used in the last \(RealUnused.days) days"
        case .unknown: "Everything can be judged"
        case .off: "Nothing is switched off"
        }
    }

    private var emptyText: String {
        tab == .unused ? "Nothing to turn off right now." : "Look at the other tabs."
    }

    // MARK: Table

    private func table(_ items: [UnusedItem], ctx: LibraryContext) -> some View {
        let ids = ctx.accounts.map(\.id)
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                TableHeadText("Name").padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
                TableHeadText("What it adds").padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
                TableHeadText(tab == .unknown ? "Why" : "Last used").padding(.horizontal, 8).frame(width: whenWidth, alignment: .leading)
                ForEach(ids, id: \.self) { AccountColumnHead(ctx: ctx, id: $0).frame(width: 72) }
            }
            HeadRule()
            ForEach(UnusedItem.Kind.allCases, id: \.self) { kind in
                let mine = items.filter { $0.kind == kind }
                if !mine.isEmpty {
                    groupHead(kind)
                    ForEach(mine) { row($0, ids: ids) }
                }
            }
        }
        .padding(.top, 6)
    }

    private var whenWidth: CGFloat { tab == .unknown ? 200 : 124 }

    private func groupHead(_ kind: UnusedItem.Kind) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(kind == .plugin ? "Plugins" : kind == .skill ? "Skills" : "MCP servers")
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tone.soft)
                .accessibilityAddTraits(.isHeader)
            if kind == .server {
                Text("These cannot be switched off, only removed, and their settings go with them.")
                    .font(.system(size: 12)).foregroundStyle(Tone.faint)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.top, 18).padding(.bottom, 4)
    }

    private func row(_ item: UnusedItem, ids: [String]) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if !item.origin.isEmpty { Text(item.origin).font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1) }
            }
            .padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
            Text(item.adds).font(.system(size: 12.5)).foregroundStyle(Tone.soft).lineLimit(2)
                .padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
            Text(when(item)).font(.system(size: 12.5)).foregroundStyle(Tone.soft).lineLimit(2)
                .padding(.horizontal, 8).frame(width: whenWidth, alignment: .leading)
            ForEach(ids, id: \.self) { id in
                control(item, account: id).frame(width: 72)
            }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .tableRow()
    }

    private func when(_ item: UnusedItem) -> String {
        if case .unknown(let why) = item.state { return why }
        return RealUnused.ago(item.lastUsed, now: model.now())
    }

    @ViewBuilder
    private func control(_ item: UnusedItem, account: String) -> some View {
        let ctx = ctx
        if !item.present.contains(account) {
            Text("Not there").font(.system(size: 12)).foregroundStyle(Tone.faint)
        } else if item.kind == .server {
            Button("Remove") { confirmRemove(item.ref, from: account) }
                .buttonStyle(DangerQuietStyle())
                .accessibilityLabel("Remove \(item.name) from \(ctx.name(account))")
        } else {
            Toggle("\(item.name) on \(ctx.name(account))", isOn: Binding(
                get: { item.on.contains(account) },
                set: { set(item, account: account, on: $0) }
            ))
            .labelsHidden().toggleStyle(AccentSwitchStyle())
        }
    }

    // MARK: Changes

    private func set(_ item: UnusedItem, account: String, on: Bool) {
        switch item.kind {
        case .plugin:
            if let plugin = model.workspace.library.plugin(item.ref) { ctx.setPlugin(plugin, account: account, on: on) }
        case .skill:
            Task { await model.pluginFiles.setSkill(item.ref, account: account, on: on) }
        case .server:
            break
        }
    }

    private func confirmTurnOff(_ items: [UnusedItem]) {
        ctx.confirm(
            symbol: "minus.circle", title: "Turn off \(Words.plural(items.count, "item"))?",
            body: "The unused plugins and skills are switched off in every account that has them on. Nothing is deleted, the settings are backed up first, and you can undo. MCP servers are left as they are.",
            ok: "Turn off"
        ) { Task { await model.pluginFiles.turnOff(items) } }
    }

    private func confirmRemove(_ server: String, from account: String) {
        let ctx = ctx
        ctx.confirm(
            symbol: "trash", title: "Remove \(server) from \(ctx.name(account))?",
            body: "Terminal runs claude mcp remove for \(server) on \(ctx.name(account)). Its settings, including any keys, go with it. The other accounts are not touched.",
            ok: "Remove", danger: true
        ) { model.runClaude(["mcp", "remove", "--scope", "user", server], on: [account]) }
    }
}
