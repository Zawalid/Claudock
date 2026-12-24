import SwiftUI
import ClaudeAccountsCore

/// Search everything (Command-K): pages, accounts, actions, conversations, projects.
struct PaletteView: View {
    @Bindable var model: AppModel
    @State private var query = ""
    @State private var chosen = 0
    @State private var talk: TalkSearch?
    @FocusState private var focused: Bool

    struct Item: Identifiable {
        var id: String
        var group: String
        var title: String
        var hint: String?
        var symbol: String
        var accountId: String?
        /// For a conversation found by what was said in it: the sentence, shown under the title.
        var said: TalkMatch?
        var run: @MainActor () -> Void
    }

    private var items: [Item] {
        var out: [Item] = []
        func page(_ id: String, _ title: String, _ symbol: String, _ selection: Selection) {
            out.append(Item(id: "p-" + id, group: "Go to", title: title, hint: nil, symbol: symbol, accountId: nil) { model.selection = selection })
        }
        page("home", "Home", "house", .home)
        page("sessions", "Sessions", "bubble.left.and.bubble.right", .sessions)
        page("projects", "Projects", "folder", .projects)
        page("accounts", "All accounts", "person.2", .overview)
        page("skills", "Skills", "puzzlepiece.extension", .skills)
        page("agents", "Agents", "person.crop.square", .agents)
        page("plugins", "Plugins", "shippingbox", .plugins)
        page("mcp", "MCP servers", "point.3.connected.trianglepath.dotted", .mcp)
        page("instructions", "Instructions", "text.alignleft", .instructions)
        page("unused", "Unused", "minus.circle", .unused)
        page("usage", "Usage", "chart.bar", .usage)
        page("limits", "Limits", "gauge.with.needle", .limits)
        page("backups", "Backups", "externaldrive", .backups)
        page("activity", "Activity", "clock.arrow.circlepath", .activity)
        page("health", "Health", "heart.text.square", .health)
        page("settings", "Settings", "gearshape", .settings)
        for account in model.accounts {
            let command = model.summary(for: account).command
            out.append(Item(id: "a-" + account.id, group: "Accounts", title: account.label, hint: command, symbol: "person", accountId: account.id) { model.show(account: account.id) })
            let blocked = model.openKey(for: account).disabledReason
            out.append(Item(id: "o-" + account.id, group: "Actions", title: "Open \(account.label)", hint: blocked ?? "Open the app", symbol: "arrow.up.forward.app", accountId: nil) {
                if let blocked { model.notify(blocked) } else { model.open(accountId: account.id) }
            })
        }
        if !model.legacyImportPending {
            out.append(Item(id: "x-add", group: "Actions", title: "Add an account", hint: nil, symbol: "plus", accountId: nil) { model.presentAddAccount() })
            out.append(Item(id: "x-github", group: "Actions", title: "Add from GitHub", hint: "A skill or a plugin", symbol: "link", accountId: nil) { model.presentAddFromGitHub() })
        }
        for session in model.workspace.sessions.sessions.sorted(by: { $0.minutesAgo < $1.minutesAgo }) {
            out.append(Item(
                id: "s-" + session.id, group: "Sessions", title: session.title,
                hint: (session.project.isEmpty ? "No project" : session.project) + "  ·  " + model.accountLabel(session.account),
                symbol: "bubble.left", accountId: nil
            ) { model.openSession(session.id) })
        }
        for skill in model.workspace.library.skills {
            out.append(Item(id: "k-" + skill.id, group: "Skills", title: skill.name, hint: skill.desc, symbol: "puzzlepiece.extension", accountId: nil) {
                model.workspace.library.selectedSkill = skill.id
                model.selection = .skills
            })
        }
        let library = model.workspace.library
        for agent in library.agents {
            out.append(Item(id: "g-" + agent.id, group: "Agents", title: agent.name, hint: agent.desc, symbol: "person.crop.square", accountId: nil) {
                library.selectedAgent = agent.id
                model.selection = .agents
            })
        }
        for plugin in library.plugins {
            out.append(Item(id: "u-" + plugin.id, group: "Plugins", title: plugin.name, hint: plugin.desc, symbol: "shippingbox", accountId: nil) { model.selection = .plugins })
        }
        for server in library.servers {
            out.append(Item(id: "m-" + server.id, group: "MCP servers", title: server.name, hint: server.transport, symbol: "point.3.connected.trianglepath.dotted", accountId: nil) {
                library.selectedServer = server.id
                model.selection = .mcp
            })
        }
        for project in model.workspace.sessions.projects {
            out.append(Item(id: "j-" + project.id, group: "Projects", title: project.id, hint: project.path, symbol: "folder", accountId: nil) { model.selection = .project(project.id) })
        }
        return out
    }

    private var shown: [Item] {
        let q = query.trimmingCharacters(in: .whitespaces)
        // Each group in one run, under one heading, in the order it first appears.
        let built = items
        var order: [String] = []
        for item in built where !order.contains(item.group) { order.append(item.group) }
        let all = order.flatMap { group in built.filter { $0.group == group } }
        // With nothing typed: every page, account and action. With a search: up to eight of each group.
        if q.isEmpty { return all.filter { ["Go to", "Accounts", "Actions"].contains($0.group) } }
        var counts: [String: Int] = [:]
        let named = all.filter { item in
            guard (item.title + " " + (item.hint ?? "")).localizedCaseInsensitiveContains(q) else { return false }
            if item.group == "Go to" { return true }
            counts[item.group, default: 0] += 1
            return counts[item.group, default: 0] <= 8
        }
        return named + said(besides: Set(named.map(\.id)))
    }

    /// Up to eight conversations that said it and are not already listed by their title.
    private func said(besides listed: Set<String>) -> [Item] {
        guard let talk, talk.words == TalkSearch.worth(query), !talk.words.isEmpty else { return [] }
        let words = talk.words
        return model.workspace.sessions.sessions.sorted { $0.minutesAgo < $1.minutesAgo }
            .compactMap { session -> Item? in
                guard !listed.contains("s-" + session.id), let match = talk.hits[session.id]?.shown.first else { return nil }
                return Item(id: "t-" + session.id, group: "Said in conversations", title: session.title, symbol: "text.bubble", said: match) {
                    model.openSession(session.id)
                    model.presentTranscript(session, find: words, line: match.line)
                }
            }
            .prefix(8).map { $0 }
    }

    var body: some View {
        let list = shown
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium)).foregroundStyle(Tone.faint)
                TextField("Search sessions, projects, skills, plugins, accounts, actions", text: $query)
                    .textFieldStyle(.plain).font(.system(size: 15))
                    .focused($focused)
                    .onSubmit { run(list) }
                    .onKeyPress(.downArrow) { chosen = min(chosen + 1, max(list.count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { chosen = max(chosen - 1, 0); return .handled }
                    .onKeyPress(.escape) { model.showPalette = false; return .handled }
            }
            .padding(.horizontal, 16).frame(height: 50)
            Rectangle().fill(Tone.line).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if list.isEmpty {
                            Text(talk?.searching == true ? "Searching inside conversations" : "Nothing matches.").font(.system(size: 13.5)).foregroundStyle(Tone.faint).frame(maxWidth: .infinity).padding(30)
                        }
                        ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                            if index == 0 || list[index - 1].group != item.group {
                                Text(item.group).font(.system(size: 12, weight: .semibold)).foregroundStyle(Tone.faint)
                                    .padding(.horizontal, 10).padding(.top, index == 0 ? 6 : 12).padding(.bottom, 4)
                            }
                            row(item, selected: index == chosen)
                                .id(item.id)
                                .onTapGesture { chosen = index; run(list) }
                        }
                    }
                    .padding(8)
                }
                .onChange(of: chosen) { _, new in if list.indices.contains(new) { proxy.scrollTo(list[new].id) } }
            }
            .frame(maxHeight: 380)
        }
        .frame(width: 560)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Tone.sheetTint).shadow(color: .black.opacity(0.45), radius: 28, y: 14))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Tone.line, lineWidth: 1))
        .onChange(of: query) { chosen = 0 }
        .task(id: query) {
            let search = talk ?? model.talkSearch()
            talk = search
            if !TalkSearch.worth(query).isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            await search.search(query, in: model.workspace.sessions.sessions)
        }
        .onAppear { focused = true }
    }

    private func row(_ item: Item, selected: Bool) -> some View {
        HStack(spacing: 11) {
            if let id = item.accountId { model.avatar(id, size: 18) } else {
                Image(systemName: item.symbol).font(.system(size: 13)).foregroundStyle(Tone.soft).frame(width: 18)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 13.5)).lineLimit(1)
                if let said = item.said {
                    Text(TalkText.snippet(said)).font(.system(size: 12)).foregroundStyle(Tone.soft).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let hint = item.hint { Text(hint).font(.system(size: 12)).foregroundStyle(Tone.faint).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220, alignment: .trailing) }
        }
        .padding(.horizontal, 10).frame(height: item.said == nil ? 32 : 46)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? Tone.chosen : .clear))
        .contentShape(Rectangle())
    }

    private func run(_ list: [Item]) {
        guard list.indices.contains(chosen) else { return }
        let item = list[chosen]
        model.showPalette = false
        item.run()
    }
}
