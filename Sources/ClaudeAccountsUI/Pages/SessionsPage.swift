import SwiftUI

/// Every conversation across the accounts: a toolbar, the list grouped by day, and a panel for the chosen one.
struct SessionsPage: View {
    let model: AppModel

    @State private var menu: PopMenuSpec?
    @State private var hoveredId: String?
    @State private var width: CGFloat = 1000
    @State private var talk: TalkSearch?

    private var store: SessionStore { model.workspace.sessions }

    var body: some View {
        let list = store.visible(also: talk?.found(for: store.filter.query) ?? [])
        let chosen = chosenSession(in: list)
        VStack(alignment: .leading, spacing: 0) {
            head
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 0) {
                    toolbar
                    if let note = talkNote(list) {
                        Text(note).font(.system(size: 12.5)).foregroundStyle(Tone.faint).padding(.horizontal, 10).padding(.top, 6)
                    }
                    listColumn(list, chosen: chosen)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Group {
                    if let chosen {
                        SessionDetailPanel(model: model, session: chosen) { menu = $0 }
                            .id(chosen.id)
                    } else {
                        EmptyNote(symbol: "bubble.left", title: "Pick a session", text: "You see what it was about, what it changed, and where it lives.")
                            .frame(maxHeight: .infinity, alignment: .center)
                    }
                }
                // Narrower in a small window, so the titles in the list can still be read.
                .frame(width: min(380, max(300, width * 0.46)))
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Tone.row))
                .padding(.bottom, 24)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .padding(.top, 20)
        }
        .padding(.top, 32)
        .padding(.horizontal, 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Tone.shell)
        .popMenuHost($menu, model: model)
        // A new query cancels the search before it. The count is there for a list that is still loading.
        .task(id: "\(store.sessions.count) \(store.filter.query)") {
            let search = talk ?? model.talkSearch()
            talk = search
            if !TalkSearch.worth(store.filter.query).isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            await search.search(store.filter.query, in: store.sessions)
        }
    }

    /// What the search inside conversations has to say, or nil when there is none.
    private func talkNote(_ list: [WorkSession]) -> String? {
        let words = TalkSearch.worth(store.filter.query)
        guard !words.isEmpty else { return nil }
        guard let talk, talk.words == words, !talk.searching else { return "Searching inside conversations" }
        let said = list.filter { talk.hits[$0.id] != nil }.count
        return said == 0 ? "Not said in any conversation" : "Said in \(Words.plural(said, "conversation"))"
    }

    /// The conversation in the panel: the one chosen, else the first of the list.
    private func chosenSession(in list: [WorkSession]) -> WorkSession? {
        if let id = store.selectedId, let session = store.session(id: id) { return session }
        return list.first
    }

    // MARK: Head and toolbar

    private var head: some View {
        let month = store.sessions.filter { $0.minutesAgo < 30 * 1440 }.count
        let several = store.sessions.filter { $0.holders.count > 1 }.count
        return PageHead(
            "Sessions",
            subtitle: store.sessions.isEmpty && !model.sessionFiles.loaded
                    ? "Reading \(Words.plural(model.accounts.count, "account"))."
                    : "\(Words.plural(store.sessions.count, "conversation")) across \(Words.plural(model.accounts.count, "account")), \(month) this month. \(several == 0 ? "None lives" : several == 1 ? "1 lives" : "\(several) live") in more than one."
        ) {
            Button {
                menu = PopMenuSpec(anchor: "new", entries: model.newSessionEntries(), trailingEdge: true)
            } label: {
                HStack(spacing: 6) { Symbol("square.and.pencil", size: 12); Text("New session") }
            }
            .buttonStyle(.keySmall)
            .popAnchor("new")
        }
    }

    private func filterBinding<Value>(_ path: WritableKeyPath<SessionFilter, Value>) -> Binding<Value> {
        Binding(get: { store.filter[keyPath: path] }, set: { store.filter[keyPath: path] = $0 })
    }

    private var accountItems: [Seg<String>.Item] {
        [.init(id: "all", title: "All")] + model.accounts.map { .init(id: $0.id, title: $0.label) }
    }

    private var projectOptions: [FieldOption<String>] {
        [FieldOption(value: "all", title: "All projects")] + store.projectNames.map { FieldOption(value: $0, title: $0) }
    }

    private var sortOptions: [FieldOption<SessionSort>] {
        SessionSort.allCases.map { FieldOption(value: $0, title: $0.title) }
    }

    /// A search that fills the column, then the account switch, project, pinned and sort on one line below it.
    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 10) {
            SearchField(prompt: "Search titles, projects and what was said", text: filterBinding(\.query), width: nil)
            WrapLayout(spacing: 8, rowSpacing: 8) {
                Seg(items: accountItems, selection: filterBinding(\.account))
                FieldMenu(options: projectOptions, selection: filterBinding(\.project), width: 140, label: "Project")
                IconChip(symbol: "pin", title: "Pinned", selected: store.filter.pinnedOnly) { store.filter.pinnedOnly.toggle() }
                FieldMenu(options: sortOptions, selection: filterBinding(\.sort), width: 132, label: "Sort")
            }
        }
        .padding(.bottom, 4)
    }

    // MARK: List

    private struct Group_: Identifiable {
        var title: String
        var sessions: [WorkSession]
        var id: String { title }
    }

    private func grouped(_ list: [WorkSession]) -> [Group_] {
        var groups: [Group_] = []
        for session in list {
            let title = Words.dayGroup(minutes: session.minutesAgo)
            if let index = groups.firstIndex(where: { $0.title == title }) {
                groups[index].sessions.append(session)
            } else {
                groups.append(Group_(title: title, sessions: [session]))
            }
        }
        return groups
    }

    private func listColumn(_ list: [WorkSession], chosen: WorkSession?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if store.sessions.isEmpty, !model.sessionFiles.loaded {
                        EmptyNote(symbol: "bubble.left.and.bubble.right", title: "Reading your conversations", text: "One moment.")
                    } else if store.sessions.isEmpty {
                        EmptyNote(symbol: "bubble.left.and.bubble.right", title: "No conversations yet", text: "They appear here after your first session in any account.")
                    } else if list.isEmpty, talk?.searching == true {
                        EmptyNote(symbol: "magnifyingglass", title: "Searching", text: "Looking inside your conversations.")
                    } else if list.isEmpty {
                        EmptyNote(symbol: "magnifyingglass", title: "No session matches", text: "Try fewer words, or pick All accounts.") {
                            Button("Clear filters") { store.filter = SessionFilter() }.buttonStyle(.capsule)
                        }
                    } else if store.filter.sort == .recent {
                        ForEach(grouped(list)) { group in
                            DayHeading(title: group.title, count: group.sessions.count)
                            rows(group.sessions, chosen: chosen)
                        }
                    } else {
                        rows(list, chosen: chosen)
                    }
                }
                .padding(.bottom, 40)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.never)
            .onAppear {
                if let id = store.selectedId { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func rows(_ sessions: [WorkSession], chosen: WorkSession?) -> some View {
        ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
            let previous = index > 0 ? sessions[index - 1].id : nil
            VStack(alignment: .leading, spacing: 0) {
                SessionRow(
                    model: model, session: session, selected: session.id == chosen?.id,
                    rule: index > 0,
                    ruleHidden: previous != nil && (previous == hoveredId || previous == chosen?.id),
                    dayInHeading: store.filter.sort == .recent
                ) {
                    store.selectedId = session.id
                } onHoverChange: { inside in
                    if inside { hoveredId = session.id } else if hoveredId == session.id { hoveredId = nil }
                }
                if let talk, talk.words == TalkSearch.worth(store.filter.query), let hits = talk.hits[session.id] {
                    TalkSnippets(hits: hits) { match in
                        store.selectedId = session.id
                        model.presentTranscript(session, find: talk.words, line: match.line)
                    }
                }
            }
            .id(session.id)
        }
    }
}
