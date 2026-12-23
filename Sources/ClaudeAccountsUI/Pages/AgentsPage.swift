import SwiftUI
import ClaudeAccountsCore

/// Agents and commands: a list with who has what, and an editor for the one chosen.
struct AgentsPage: View {
    let model: AppModel

    enum Filter: Hashable { case all, shared, one }

    @State private var query = ""
    @State private var filter = Filter.all
    @State private var saving = false
    @State private var saveTask: Task<Void, Never>?
    /// The width of the list and editor together, to make room for the editor in a small window.
    @State private var width: CGFloat = 1000
    private var narrow: Bool { width < 760 }

    private var ctx: LibraryContext { LibraryContext(model: model) }
    private var lib: LibraryStore { model.workspace.library }
    private var everything: [LibraryItem] { lib.agents + lib.commands }

    private var filtered: [LibraryItem] {
        everything.filter { item in
            if filter == .shared, ctx.sharers(item.has).isEmpty { return false }
            if filter == .one, ctx.holders(item.has).count != 1 { return false }
            let q = query.trimmingCharacters(in: .whitespaces).lowercased()
            return q.isEmpty || (item.name + " " + item.desc).lowercased().contains(q)
        }
    }

    private var selected: LibraryItem? {
        let list = filtered
        return list.first { $0.key == lib.selectedAgent } ?? list.first
    }

    var body: some View {
        let ctx = ctx
        let sharedCount = everything.filter { !ctx.sharers($0.has).isEmpty }.count
        let oneCount = everything.filter { ctx.holders($0.has).count == 1 }.count
        LibraryFrame {
            PageHead("Agents", subtitle: "\(Words.plural(lib.agents.count, "agent")) and \(Words.plural(lib.commands.count, "command")). \(sharedText(sharedCount))") {
                Button { ctx.presentNewAgent(.command) } label: { IconLabel("New command") }.buttonStyle(.line)
                Button { ctx.presentNewAgent(.agent) } label: { IconLabel("New agent", symbol: "plus") }.buttonStyle(.keySmall)
            }
            LibraryToolbar {
                SearchField(prompt: "Search agents and commands", text: $query, width: 250).padding(.trailing, 6)
                Chip(title: "All", count: everything.count, selected: filter == .all) { filter = .all }
                Chip(title: "Shared with Main", count: sharedCount, selected: filter == .shared) { filter = .shared }
                Chip(title: "Only on one account", count: oneCount, selected: filter == .one) { filter = .one }
            } legend: {
                HoldLegend(dots: true)
            }
        } content: {
            Group {
                if everything.isEmpty, !model.libraryFiles.loaded {
                    EmptyNote(symbol: "person.crop.square", title: "Reading your agents and commands", text: "One moment.")
                } else if everything.isEmpty {
                    EmptyNote(symbol: "person.crop.square", title: "No agents or commands yet", text: "An agent is a helper with its own instructions. A command is a saved prompt you run with a slash.") {
                        Button { ctx.presentNewAgent(.agent) } label: { IconLabel("New agent") }.buttonStyle(.keySmall)
                    }
                } else if filtered.isEmpty {
                    EmptyNote(
                        symbol: "magnifyingglass", title: "Nothing matches",
                        text: query.isEmpty ? "Every agent and command is the same on every account." : "No agent or command is called or described like \(query)."
                    ) {
                        Button("Clear search and filters") { query = ""; filter = .all }.buttonStyle(.line)
                    }
                } else if let selected {
                    HStack(alignment: .top, spacing: 0) {
                        listColumn(selected).frame(width: narrow ? 220 : 330)
                        editor(selected)
                            .frame(maxWidth: .infinity)
                            .overlay(alignment: .leading) { Rectangle().fill(Tone.line).frame(width: 1) }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                }
            }
            .padding(.top, 14)
        }
    }

    private func sharedText(_ count: Int) -> String {
        count == 0 ? "None is shared with Main." : "\(count) of them \(count == 1 ? "is" : "are") shared with Main."
    }

    // MARK: List

    private func listColumn(_ selected: LibraryItem) -> some View {
        let agents = filtered.filter { $0.kind == .agent }
        let commands = filtered.filter { $0.kind == .command }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !agents.isEmpty {
                    GroupLabel("Agents", count: agents.count).padding(.top, -16)
                    rows(agents, selected)
                }
                if !commands.isEmpty {
                    GroupLabel("Commands", count: commands.count).padding(.top, agents.isEmpty ? -16 : 0)
                    rows(commands, selected)
                }
            }
            .padding(.trailing, 14)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.never)
    }

    private func rows(_ items: [LibraryItem], _ selected: LibraryItem) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.key) { index, item in
                if index > 0 {
                    RowRule().opacity(item.key == selected.key || items[index - 1].key == selected.key ? 0 : 1)
                }
                row(item, on: item.key == selected.key)
            }
        }
    }

    private func row(_ item: LibraryItem, on: Bool) -> some View {
        let ctx = ctx
        return Button { lib.selectedAgent = item.key } label: {
            HStack(spacing: 14) {
                Group {
                    if item.kind == .command {
                        Text("/").font(.system(size: 13, weight: .bold))
                    } else {
                        Image(systemName: "person.crop.square").font(.system(size: 15, weight: .medium))
                    }
                }
                .foregroundStyle(Tone.soft)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Tone.rowHover))
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name.hasPrefix("/") ? String(item.name.dropFirst()) : item.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(item.desc).font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1)
                }
                Spacer(minLength: 6)
                HStack(spacing: 5) {
                    ForEach(ctx.accounts.map(\.id), id: \.self) { id in
                        HoldDot(state: item.has[id], color: ctx.tint(id)).help("\(ctx.name(id)): \(ctx.stateText(item.has[id], id))")
                    }
                }
            }
            .frame(minHeight: 32)
            .rowSurface(selected: on)
        }
        .buttonStyle(.plain)
    }

    // MARK: Editor

    private func touch(_ item: LibraryItem) {
        ctx.files.scheduleSave(item.kind, item.id)
        saving = true
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            saving = false
        }
    }

    private func field<T>(_ item: LibraryItem, _ path: WritableKeyPath<LibraryItem, T>) -> Binding<T> {
        Binding(
            get: { lib.item(item.kind, item.id)?[keyPath: path] ?? item[keyPath: path] },
            set: { value in
                lib.update(item.kind, item.id) { $0[keyPath: path] = value }
                touch(item)
            }
        )
    }

    private func promptField(_ item: LibraryItem) -> Binding<String> {
        Binding(
            get: { (lib.item(item.kind, item.id) ?? item).prompt ?? "" },
            set: { value in
                lib.update(item.kind, item.id) { $0.prompt = value }
                touch(item)
            }
        )
    }

    private func editor(_ item: LibraryItem) -> some View {
        let ctx = ctx
        let live = lib.item(item.kind, item.id) ?? item
        let isCommand = item.kind == .command
        let toolsAll = live.tools == "All tools"
        let toolList = toolsAll ? [] : live.tools.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let prompt = live.prompt ?? ""
        let lines = prompt.split(separator: "\n", omittingEmptySubsequences: false).count
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(displayPath(live)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Tone.faint).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    HStack(spacing: 5) {
                        if saving || ctx.files.isSaving {
                            Text("Saving")
                        } else if ctx.files.isUnsaved(live) {
                            Image(systemName: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(Tone.warn)
                            Text("Not saved")
                            Button("Try again") { ctx.files.scheduleSave(live.kind, live.id) }.buttonStyle(.quiet)
                        } else {
                            Image(systemName: "checkmark.circle").font(.system(size: 12)).foregroundStyle(Tone.fine)
                            Text("Saved")
                        }
                    }
                    .font(.system(size: 12)).foregroundStyle(Tone.faint)
                }
                .padding(.top, 6)
                // The name is the file name, so it is shown and not edited here.
                Text(live.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                .font(.system(size: 24, weight: .bold)).tracking(-0.3)
                .frame(height: 32)
                .padding(.top, 10)
                TextField("What is it for?", text: field(item, \.desc))
                    .textFieldStyle(.plain).font(.system(size: 14)).foregroundStyle(Tone.soft)
                    .padding(.top, 5)
                VStack(spacing: 0) {
                    Rectangle().fill(Tone.line).frame(height: 1)
                    property("Model") {
                        // A model written in the file that is none of these keeps its own segment.
                        Seg(items: (NewAgentSheet.models + (NewAgentSheet.models.contains(live.model) ? [] : [live.model])).map { .init(id: $0, title: $0) }, selection: field(item, \.model))
                    }
                    property(isCommand ? "Allowed tools" : "Tools") {
                        FlowLayout(spacing: 6) {
                            if toolsAll {
                                toolChip("All tools", removable: nil)
                                Button("Limit to some") { lib.update(item.kind, item.id) { $0.tools = "Read, Grep" }; touch(item) }
                                    .buttonStyle(AddToolStyle())
                            } else {
                                ForEach(toolList, id: \.self) { tool in
                                    // The last one stays: a file with no tools listed allows every tool.
                                    toolChip(tool, removable: toolList.count == 1 ? nil : {
                                        lib.update(item.kind, item.id) { $0.tools = toolList.filter { $0 != tool }.joined(separator: ", ") }
                                        touch(item)
                                    })
                                }
                                Menu {
                                    Section("Allow") {
                                        ForEach(NewAgentSheet.tools.filter { !toolList.contains($0) }, id: \.self) { tool in
                                            Button(tool) { lib.update(item.kind, item.id) { $0.tools = (toolList + [tool]).joined(separator: ", ") }; touch(item) }
                                        }
                                    }
                                    Divider()
                                    Button("Allow all tools") { lib.update(item.kind, item.id) { $0.tools = "All tools" }; touch(item) }
                                } label: { IconLabel("Add", symbol: "plus") }
                                    .menuStyle(.button).buttonStyle(AddToolStyle()).menuIndicator(.hidden).fixedSize()
                            }
                        }
                    }
                }
                .padding(.top, 20)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(isCommand ? "What it asks Claude to do" : "Prompt").font(.system(size: 15, weight: .semibold))
                    Text(Words.plural(lines, "line")).font(.system(size: 12.5)).foregroundStyle(Tone.faint)
                }
                .padding(.top, 24).padding(.bottom, 8)
                PromptEditor(text: promptField(item), lines: lines)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("On each account").font(.system(size: 15, weight: .semibold))
                }
                .padding(.top, 24).padding(.bottom, 8)
                accountRows(live)
                Text(effect(live)).font(.system(size: 12.5)).foregroundStyle(Tone.faint).padding(.top, 8).fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        fileButtons(live)
                        Spacer(minLength: 8)
                        deleteButton(live)
                    }
                    FlowLayout(spacing: 6) {
                        fileButtons(live)
                        deleteButton(live)
                    }
                }
                .padding(.top, 22)
            }
            .padding(.leading, narrow ? 20 : 34)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.never)
    }

    @ViewBuilder
    private func fileButtons(_ live: LibraryItem) -> some View {
        let ctx = ctx
                    Button { Task { await ctx.files.duplicate(live) } } label: { IconLabel("Duplicate", symbol: "doc.on.doc") }.buttonStyle(.line)
                    Button { ctx.showInFinder(ctx.path(live, on: ctx.holders(live.has).first ?? ctx.mainID)) } label: { IconLabel("Show in Finder", symbol: "folder") }.buttonStyle(.line)
                    Button { ctx.openInEditor(live) } label: { IconLabel("Open in editor", symbol: "pencil") }.buttonStyle(.line)
    }

    private func deleteButton(_ live: LibraryItem) -> some View {
        Button("Delete from all") { ctx.confirmDeleteEverywhere(live) { lib.selectedAgent = nil } }.buttonStyle(DangerQuietStyle())
    }

    private func displayPath(_ item: LibraryItem) -> String {
        let ctx = ctx
        // The file the editor writes.
        if let path = ctx.files.editPath(item) { return ctx.files.shown(path) }
        let path = ctx.path(item, on: ctx.holders(item.has).first ?? ctx.mainID)
        // "~/.claude-beta/agents/x.md" reads as "~/.claude/agents/x.md": the folder is the same one on every account.
        guard path.hasPrefix("~/.claude"), let slash = path.dropFirst(2).firstIndex(of: "/") else { return path }
        return "~/.claude" + path[slash...]
    }

    private func property<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label).font(.system(size: 13)).foregroundStyle(Tone.soft).frame(width: 88, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 11)
        .frame(minHeight: 50)
        .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
    }

    private func toolChip(_ tool: String, removable: (() -> Void)? = nil) -> some View {
        HStack(spacing: 4) {
            Text(tool)
            if let removable {
                Button(action: removable) {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .semibold)).foregroundStyle(Tone.faint)
                        .frame(width: 16, height: 16).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove \(tool)")
            }
        }
        .font(.system(size: 12.5)).foregroundStyle(Tone.soft)
        .padding(.leading, 9).padding(.trailing, removable == nil ? 9 : 6).frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Tone.tile))
    }

    private func accountRows(_ item: LibraryItem) -> some View {
        let ctx = ctx
        let mainOwn = item.has[ctx.mainID] == .own
        return VStack(spacing: 0) {
            ForEach(Array(ctx.accounts.map(\.id).enumerated()), id: \.element) { index, id in
                if index > 0 { Rectangle().fill(Tone.line).frame(height: 1) }
                let current: Holding? = item.has[id]
                // In a small window the name goes above its choices, so none of them is cut short.
                let row = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
                row {
                    HStack(spacing: 9) {
                        ctx.avatar(id, 22)
                        Text(ctx.name(id)).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    }
                    .frame(width: 112, alignment: .leading)
                    if ctx.isMain(id) {
                        ChoiceRow(choices: [.init(id: Holding?.some(.own), title: "Has it"), .init(id: Holding?.none, title: "Not there")], selection: current) { set(item, id, $0) }
                    } else {
                        ChoiceRow(
                            choices: [
                                .init(id: Holding?.some(.own), title: "Its own copy"),
                                .init(
                                    id: Holding?.some(.shared), title: "Reads Main's", disabled: !mainOwn || !ctx.canShare(item),
                                    help: !ctx.canShare(item) ? "Commands cannot be shared yet" : mainOwn ? nil : "Main has no copy to read"
                                ),
                                .init(id: Holding?.none, title: "Not there"),
                            ],
                            selection: current
                        ) { set(item, id, $0) }
                    }
                }
                .padding(.vertical, 8)
            }
        }
    }

    private func set(_ item: LibraryItem, _ account: String, _ state: Holding?) {
        let ctx = ctx
        let current = item.has[account]
        if state == current { return }
        switch (state, current) {
        case (.shared?, _): if ctx.canShare(item), item.has[ctx.mainID] == .own { ctx.confirmShare(item, with: account) }
        case (.own?, .shared?): ctx.makeOwnCopy(item, on: account)
        case (.own?, nil): ctx.addCopy(item, to: account)
        case (nil, .own?): ctx.removeFrom(item, account: account)
        case (nil, .shared?): ctx.removeCopy(item, from: account)
        default: break
        }
    }

    private func effect(_ item: LibraryItem) -> String {
        let ctx = ctx
        let sharers = ctx.sharers(item.has)
        let owners = ctx.holders(item.has).filter { item.has[$0] == .own }
        if !sharers.isEmpty {
            return "\(ctx.names(sharers)) read\(sharers.count == 1 ? "s" : "") Main's copy, so editing it changes \(ctx.names([ctx.mainID] + sharers))."
        }
        if owners.count > 1 {
            let edited = owners.contains(ctx.mainID) ? ctx.mainID : owners[0]
            let others = owners.filter { $0 != edited }
            return "Editing here changes \(ctx.name(edited))'s copy only. \(ctx.names(others)) keep\(others.count == 1 ? "s its" : " their") own, unchanged."
        }
        if owners.count == 1 { return "Only \(ctx.names(owners)) has it." }
        return "No account has it yet."
    }
}

/// The text area of a prompt: mono on a tone surface, as tall as its text.
struct PromptEditor: View {
    @Binding var text: String
    var lines: Int

    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 12.5, design: .monospaced))
            .lineSpacing(5)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(height: max(228, CGFloat(lines) * 20.5 + 26))
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Tone.tile))
    }
}

/// "Add" and "Limit to some" next to the tool chips: grey text, a surface on hover.
struct AddToolStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Inner(configuration: configuration)
    }

    private struct Inner: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 12.5)).foregroundStyle(hovering ? Tone.text : Tone.faint)
                .padding(.horizontal, 8).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Tone.hover : .clear))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}
