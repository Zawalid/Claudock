import SwiftUI
import ClaudeAccountsCore

/// Skills: a matrix of what each account has (a filled circle for its own copy, a ring for "reads Main's", a dot for
/// not there), with a panel for the skill chosen.
struct SkillsPage: View {
    let model: AppModel

    @State private var query = ""
    @State private var onlyOne = false
    @State private var picks: Set<String> = []
    @State private var listWidth: CGFloat = 800

    private var ctx: LibraryContext { LibraryContext(model: model) }
    private var lib: LibraryStore { model.workspace.library }

    private var filtered: [LibraryItem] {
        lib.skills.filter { skill in
            if onlyOne, ctx.holders(skill.has).count != 1 { return false }
            let q = query.trimmingCharacters(in: .whitespaces).lowercased()
            return q.isEmpty || (skill.name + " " + skill.desc).lowercased().contains(q)
        }
    }

    private var selected: LibraryItem? { lib.selectedSkill.flatMap { id in lib.skills.first { $0.id == id } } }

    var body: some View {
        let ctx = ctx
        let shared = lib.skills.filter { !ctx.sharers($0.has).isEmpty }.count
        LibraryFrame {
            PageHead("Skills", subtitle: "\(Words.plural(lib.skills.count, "skill")) across \(Words.plural(ctx.accounts.count, "account")), \(shared) of them shared with Main.") {
                Button { ctx.model.presentAddFromGitHub() } label: { IconLabel("Add from GitHub", symbol: "link") }.buttonStyle(.line)
                Button { ctx.presentImportSkill() } label: { IconLabel("Import skill", symbol: "square.and.arrow.down") }.buttonStyle(.line)
                Button { ctx.presentNewSkill() } label: { IconLabel("New skill", symbol: "plus") }.buttonStyle(.keySmall)
            }
            toolbar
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

    // MARK: Toolbar

    private var toolbar: some View {
        let oneCount = lib.skills.filter { ctx.holders($0.has).count == 1 }.count
        return LibraryToolbar {
            SearchField(prompt: "Search skills", text: $query, width: 250).padding(.trailing, 6)
            Chip(title: "All", count: lib.skills.count, selected: !onlyOne) { onlyOne = false }
            ToolbarRule()
            Chip(title: "Only on one account", count: oneCount, selected: onlyOne) { onlyOne.toggle() }
        } legend: {
            HoldLegend()
        }
    }

    // MARK: List

    @ViewBuilder
    private var list: some View {
        let skills = filtered
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if lib.skills.isEmpty, !model.libraryFiles.loaded {
                    EmptyNote(symbol: "puzzlepiece.extension", title: "Reading your skills", text: "One moment.")
                } else if lib.skills.isEmpty {
                    EmptyNote(symbol: "puzzlepiece.extension", title: "No skills yet", text: "A skill teaches Claude how you do something. Write one, or import one from a folder.") {
                        Button { ctx.presentNewSkill() } label: { IconLabel("New skill") }.buttonStyle(.keySmall)
                    }
                } else if skills.isEmpty {
                    EmptyNote(
                        symbol: "magnifyingglass", title: "No skill matches",
                        text: query.isEmpty ? "No skill is on just one account." : "Nothing is called or described like \(query)."
                    ) {
                        Button("Clear search and filters") { query = ""; onlyOne = false }.buttonStyle(.line)
                    }
                } else {
                    table(skills)
                }
                FootNote(title: "Skills from a plugin follow the plugin", text: "They are not listed here. They are installed, updated and removed with their plugin, in Plugins.") {
                    Button("Open Plugins") { model.selection = .plugins }.buttonStyle(.lineSmall)
                }
                .padding(.bottom, 40)
            }
        }
        .scrollIndicators(.never)
        .safeAreaInset(edge: .bottom, spacing: 0) { selectionBar }
    }

    private func table(_ skills: [LibraryItem]) -> some View {
        let ctx = ctx
        let ids = ctx.accounts.map(\.id)
        let allOn = !skills.isEmpty && skills.allSatisfy { picks.contains($0.id) }
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button {
                    if allOn { skills.forEach { picks.remove($0.id) } } else { skills.forEach { picks.insert($0.id) } }
                } label: { TickBox(on: allOn).padding(.leading, 4) }
                    .buttonStyle(.plain)
                    .frame(width: 30, alignment: .leading)
                TableHeadText("Skill").padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
                ForEach(ids, id: \.self) { AccountColumnHead(ctx: ctx, id: $0).frame(width: 68) }
            }
            HeadRule()
            ForEach(skills) { skill in row(skill, ids: ids) }
        }
    }

    private func row(_ skill: LibraryItem, ids: [String]) -> some View {
        let ctx = ctx
        let on = picks.contains(skill.id)
        return HStack(spacing: 0) {
            Button { if on { picks.remove(skill.id) } else { picks.insert(skill.id) } } label: { TickBox(on: on).padding(.leading, 4).padding(.vertical, 8) }
                .buttonStyle(.plain)
                .frame(width: 30, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(skill.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).frame(height: 20, alignment: .leading)
                Text(skill.desc).font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1).frame(height: 18, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(ids, id: \.self) { id in
                MarkerMenu(state: skill.has[id], color: ctx.tint(id), label: "\(ctx.name(id)): \(ctx.stateText(skill.has[id], id))") {
                    HoldingMenu(ctx: ctx, item: skill, account: id)
                }
                .frame(width: 68)
            }
        }
        .frame(minHeight: 56)
        .tableRow(selected: lib.selectedSkill == skill.id)
        .onTapGesture { lib.selectedSkill = lib.selectedSkill == skill.id ? nil : skill.id }
    }

    // MARK: Selection bar

    @ViewBuilder
    private var selectionBar: some View {
        let ctx = ctx
        let chosen = picks.compactMap { id in lib.skills.first { $0.id == id } }
        if !chosen.isEmpty {
            let targets = ctx.accounts.map(\.id).map { id in (id: id, n: chosen.filter { $0.has[id] == nil }.count) }.filter { $0.n > 0 }
            let first = targets.first
            HStack(spacing: 8) {
                Text("\(chosen.count) selected").font(.system(size: 14, weight: .semibold)).padding(.trailing, 6)
                if let first {
                    Button { ctx.copy(chosen, to: first.id); picks = [] } label: { IconLabel("Copy \(first.n) \(first.n == 1 ? "skill" : "skills") to \(ctx.name(first.id))") }
                        .buttonStyle(.keySmall)
                } else {
                    Text("Every account already has these.").font(.system(size: 14)).foregroundStyle(Tone.soft)
                }
                if targets.count > 1 || (first != nil && ctx.accounts.contains { !ctx.isMain($0.id) }) {
                    Menu {
                        Section("Copy the selected skills to") {
                            ForEach(targets, id: \.id) { target in
                                Button("\(ctx.name(target.id))   \(target.n)") { ctx.copy(chosen, to: target.id); picks = [] }
                            }
                        }
                        let sharable = ctx.accounts.map(\.id).filter { id in !ctx.isMain(id) && chosen.contains { $0.has[ctx.mainID] == .own && $0.has[id] != .shared } }
                        if !sharable.isEmpty {
                            Section("Read Main's copy instead") {
                                ForEach(sharable, id: \.self) { id in
                                    Button("Share with \(ctx.name(id))") { ctx.share(chosen, with: id); picks = [] }
                                }
                            }
                        }
                    } label: { IconLabel("More", trailing: "chevron.down") }
                        .menuStyle(.button).buttonStyle(.line).menuIndicator(.hidden).fixedSize()
                }
                Spacer(minLength: 8)
                Button("Clear") { picks = [] }.buttonStyle(.quiet)
            }
            .padding(.leading, 16).padding(8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Tone.rowHover))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tone.lineStrong, lineWidth: 1))
            .padding(.bottom, 4)
            .padding(.top, 8)
            .background(Tone.shell)
        }
    }

    // MARK: Detail

    private func detail(_ skill: LibraryItem) -> some View {
        let ctx = ctx
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                DetailHead(symbol: "puzzlepiece.extension", title: skill.name, close: { lib.selectedSkill = nil }) {
                    Tag("Yours")
                }
                Text(skill.desc).font(.system(size: 13.5)).foregroundStyle(Tone.soft).fixedSize(horizontal: false, vertical: true).padding(.top, 12)
                PanelTitle("SKILL.md")
                CodeBox(text: CodeText.markdown(skill.body ?? ""), maxHeight: 210).padding(.top, 6)
                PanelTitle("Where it lives")
                ForEach(ctx.accounts.map(\.id), id: \.self) { id in
                    let state = skill.has[id]
                    if id != ctx.accounts.first?.id { Rectangle().fill(Tone.line).frame(height: 1) }
                    AccountLocation(ctx: ctx, id: id, state: ctx.stateText(state, id), path: state == nil ? nil : ctx.path(skill, on: id)) {
                        if state != nil { PanelLink(title: "Show in Finder") { ctx.showInFinder(ctx.path(skill, on: id)) } }
                    }
                }
                PanelTitle("Use")
                KeyValue(key: "Last updated", value: skill.updated)
                if let source = skill.source { KeyValue(key: "From", value: source) }
                FlowLayout(spacing: 6) {
                    Menu {
                        let missing = ctx.accounts.map(\.id).filter { skill.has[$0] == nil }
                        Section("Copy \(skill.name) to") {
                            ForEach(missing, id: \.self) { id in Button(ctx.name(id)) { ctx.addCopy(skill, to: id) } }
                        }
                        if missing.isEmpty { Text("Every account has it already") }
                    } label: { IconLabel("Copy to", trailing: "chevron.down") }
                        .menuStyle(.button).buttonStyle(.line).menuIndicator(.hidden).fixedSize()
                    Menu {
                        Section("Share \(skill.name) with") {
                            if skill.has[ctx.mainID] == .own {
                                ForEach(ctx.accounts.map(\.id).filter { !ctx.isMain($0) && skill.has[$0] != .shared }, id: \.self) { id in
                                    Button("\(ctx.name(id))   reads Main's") { ctx.shareMains(skill, with: id) }
                                }
                            }
                        }
                        if skill.has[ctx.mainID] != .own { Text("Main has no copy to share") }
                        else if ctx.accounts.allSatisfy({ ctx.isMain($0.id) || skill.has[$0.id] == .shared }) { Text("Everyone reads Main already") }
                    } label: { IconLabel("Share with", trailing: "chevron.down") }
                        .menuStyle(.button).buttonStyle(.line).menuIndicator(.hidden).fixedSize()
                    Button { ctx.openInEditor(skill) } label: { IconLabel("Open in editor", symbol: "pencil") }.buttonStyle(.line)
                }
                .padding(.top, 18)
                Button("Delete from all") { ctx.confirmDeleteEverywhere(skill) { picks.remove(skill.id); lib.selectedSkill = nil } }
                    .buttonStyle(DangerQuietStyle())
                    .padding(.top, 8)
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
    }
}

/// A plain button in the danger colour: "Delete from all".
struct DangerQuietStyle: ButtonStyle {
    var small = false

    func makeBody(configuration: Configuration) -> some View {
        Inner(configuration: configuration, small: small)
    }

    private struct Inner: View {
        let configuration: ButtonStyleConfiguration
        let small: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: small ? 12.5 : 13, weight: .semibold))
                .foregroundStyle(Tone.danger)
                .padding(.horizontal, small ? 8 : 10)
                .frame(height: small ? 24 : 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering && enabled ? Tone.hover : .clear))
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .disabledLook(0.4)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}
