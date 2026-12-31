import SwiftUI

/// The folders worked in with Claude: a table with the branch, the sessions and who worked there.
struct ProjectsPage: View {
    /// Widths the row shares with the header above it.
    enum ColumnWidths {
        static let branch: CGFloat = 200
        static let activity: CGFloat = 150
        static let accounts: CGFloat = 150
        static let action: CGFloat = 36
    }

    let model: AppModel

    @State private var tableWidth: CGFloat = 1000

    private var store: SessionStore { model.workspace.sessions }

    private func filterBinding<Value>(_ path: WritableKeyPath<ProjectFilter, Value>) -> Binding<Value> {
        Binding(get: { store.projectFilter[keyPath: path] }, set: { store.projectFilter[keyPath: path] = $0 })
    }

    var body: some View {
        let dirty = store.projects.filter { $0.dirty > 0 }.count
        let without = store.projects.filter { !$0.hasInstructions }.count
        let changed = dirty == 0 ? "None has changes that are not committed." : "\(dirty) \(dirty == 1 ? "has" : "have") changes that are not committed."
        Page() {
            PageHead(
                "Projects",
                subtitle: "\(Words.plural(store.projects.count, "folder")) you have worked in with Claude. \(changed)"
            ) {
                if model.reorganizing == nil {
                    Button("Reorganize folders...") { model.presentReorganize() }.buttonStyle(.capsule)
                }
                Button {
                    Task { await model.startSessionInFolder() }
                } label: {
                    HStack(spacing: 6) { Symbol(Glyph.plus, size: 12); Text("Start in a folder") }
                }
                .buttonStyle(.line)
            }
            if let notes = model.reorganizing { ReorganizeBanner(app: model, notes: notes).padding(.top, 18) }
            toolbar(dirty: dirty, without: without)
            list
        }
        .task { model.loadReorganizing() }
    }

    private func toolbar(dirty: Int, without: Int) -> some View {
        WrapLayout(spacing: 8, rowSpacing: 8) {
            SearchField(prompt: "Search projects", text: filterBinding(\.query), width: 260)
            FieldMenu(
                options: ProjectSort.allCases.map { FieldOption(value: $0, title: $0.title) },
                selection: filterBinding(\.sort), width: 156, label: "Sort"
            )
            Chip(title: "All", selected: store.projectFilter.scope == .all) { store.projectFilter.scope = .all }
            Chip(title: "Uncommitted", count: dirty, selected: store.projectFilter.scope == .dirty) { store.projectFilter.scope = .dirty }
            Chip(title: "No CLAUDE.md", count: without, selected: store.projectFilter.scope == .noInstructions) { store.projectFilter.scope = .noInstructions }
        }
        .padding(.top, 18)
    }

    @ViewBuilder
    private var list: some View {
        let projects = store.visibleProjects()
        if store.projects.isEmpty, !model.sessionFiles.loaded {
            EmptyNote(symbol: "folder", title: "Reading your projects", text: "One moment.")
        } else if store.projects.isEmpty {
            EmptyNote(symbol: "folder", title: "No projects yet", text: "A project is a folder you start a Claude session in. They appear here after your first session.")
        } else if projects.isEmpty {
            EmptyNote(symbol: "magnifyingglass", title: "Nothing matches", text: "No project fits the search or the filter.") {
                Button("Clear") { store.projectFilter = ProjectFilter() }.buttonStyle(.line)
            }
        } else {
            let wide = tableWidth >= 820
            VStack(spacing: 0) {
                if wide { header }
                ForEach(Array(projects.enumerated()), id: \.element.id) { index, project in
                    ProjectTableRow(model: model, project: project, wide: wide, rule: index > 0)
                }
            }
            .padding(.top, 14)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tableWidth = $0 }
        }
    }

    private typealias Column = ColumnWidths

    private var header: some View {
        HStack(spacing: 14) {
            cell("Project").frame(maxWidth: .infinity, alignment: .leading)
            cell("Branch").frame(width: Column.branch, alignment: .leading)
            cell("Sessions").frame(width: Column.activity, alignment: .leading)
            cell("Worked on by").frame(width: Column.accounts, alignment: .leading)
            Color.clear.frame(width: Column.action)
        }
        .padding(.horizontal, 10)
    }

    private func cell(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Tone.faint)
            .lineLimit(1)
            .padding(.vertical, 6)
    }
}

private struct ProjectTableRow: View {
    let model: AppModel
    let project: WorkProject
    let wide: Bool
    let rule: Bool
    @State private var hovering = false

    private var store: SessionStore { model.workspace.sessions }

    private typealias Column = ProjectsPage.ColumnWidths

    var body: some View {
        let sessions = store.sessions(in: project.id)
        let preferred = store.defaultAccount(of: project)
        let holders = store.accounts(in: project.id, order: model.accounts.map(\.id))
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(project.id).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Tone.text).lineLimit(1)
                    if !project.hasInstructions { Tag("No CLAUDE.md") }
                }
                Text("\(project.path)  \u{00B7}  \(project.language)")
                    .font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if wide {
                branch.frame(width: Column.branch, alignment: .leading)
                activity(sessions).frame(width: Column.activity, alignment: .leading)
                AccountDots(model: model, ids: holders, ring: Tone.shell)
                    .frame(width: Column.accounts, alignment: .leading)
            } else {
                VStack(alignment: .trailing, spacing: 4) {
                    branchLine
                    AccountDots(model: model, ids: holders)
                }
            }

            Button {
                if model.desktopLinksAvailable {
                    model.newDesktopSession(in: preferred, folder: project.full ?? project.path)
                } else {
                    model.openInTerminal(command: model.shellCommand(for: preferred), directory: project.full ?? project.path, named: model.command(for: preferred))
                }
            } label: {
                Symbol(model.desktopLinksAvailable ? "macwindow" : "terminal", size: 14)
                    .foregroundStyle(Tone.soft)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.quiet)
            .opacity(hovering ? 1 : 0)
            .help(model.desktopLinksAvailable ? "Open in \(model.accountLabel(preferred))" : "Open in Terminal with \(model.accountLabel(preferred))")
            .accessibilityLabel(model.desktopLinksAvailable ? "Open in \(model.accountLabel(preferred))" : "Open in Terminal with \(model.accountLabel(preferred))")
            .frame(width: Column.action, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous).fill(hovering ? Tone.hover : .clear))
        .overlay(alignment: .top) { if rule && !hovering { RowRule() } }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.selection = .project(project.id) }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(project.id)
    }

    private func activity(_ sessions: [WorkSession]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Words.plural(sessions.count, "session")).font(.system(size: 13.5)).foregroundStyle(Tone.text)
            Text(sessions.first.map { Words.ago(minutes: $0.minutesAgo) } ?? "None yet")
                .font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1)
        }
    }

    @ViewBuilder
    private var branch: some View {
        if project.branch.isEmpty {
            Text("Not a git folder").font(.system(size: 13.5)).foregroundStyle(Tone.faint)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Tone.faint)
                    Text(project.branch).font(.system(size: 13.5)).foregroundStyle(Tone.text).lineLimit(1).truncationMode(.tail)
                }
                Text(project.dirty > 0 ? Words.plural(project.dirty, "uncommitted change") : "Clean")
                    .font(.system(size: 12.5))
                    .foregroundStyle(project.dirty > 0 ? Tone.warn : Tone.faint)
            }
        }
    }

    private var branchLine: some View {
        Text(project.branch.isEmpty ? "Not a git folder" : project.dirty > 0 ? "\(project.branch), \(project.dirty) changed" : project.branch)
            .font(.system(size: 12.5)).foregroundStyle(project.dirty > 0 ? Tone.warn : Tone.faint).lineLimit(1)
    }
}
