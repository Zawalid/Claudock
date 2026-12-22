import SwiftUI
import ClaudeAccountsCore

/// A glance at every other page, under the main part of Home: usage, limits, projects, the library and safety.
/// Each panel shows a few real numbers and opens its page. A panel with nothing real to say is left out.
struct HomeAround: View {
    let model: AppModel

    private var watch: WatchStore { model.workspace.watch }
    private var lib: LibraryStore { model.workspace.library }
    private var ids: [String] { model.accounts.map(\.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHead("Around the app") {}
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 520), spacing: 36, alignment: .top)], alignment: .leading, spacing: 30) {
                HomeUsagePanel(model: model)
                if !model.workspace.sessions.projects.isEmpty { projectsPanel }
                libraryPanel
                safetyPanel
            }
        }
    }

    // MARK: Projects

    private var projectsPanel: some View {
        let store = model.workspace.sessions
        let recent: [(WorkProject, Int, Int)] = store.projects.map { project in
            let own = store.sessions.filter { $0.project == project.id }
            return (project, own.count, own.map(\.minutesAgo).min() ?? Int.max)
        }
        .sorted { $0.2 < $1.2 }
        .prefix(4).map { $0 }
        return HomePanel(title: "Projects", link: "All \(store.projects.count)") { model.selection = .projects } content: {
            ForEach(Array(recent.enumerated()), id: \.element.0.id) { index, item in
                let (project, count, ago) = item
                Button { model.selection = .project(project.id) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "folder").font(.system(size: 12.5)).foregroundStyle(Tone.faint).frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(project.id).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Tone.text).lineLimit(1)
                            Text([count > 0 ? Words.plural(count, "session") : "No sessions", project.branch.isEmpty ? nil : project.branch, project.dirty > 0 ? "\(project.dirty) changed" : nil].compactMap { $0 }.joined(separator: ", "))
                                .font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        if ago != Int.max { Text(Words.ago(minutes: ago)).font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, index > 0 ? 4 : 0)
            }
        }
    }

    // MARK: Library

    private var libraryPanel: some View {
        let plugins = lib.plugins.filter { !$0.market }
        let updates = plugins.filter { $0.hasUpdate && !$0.installedOn.isEmpty }.count
        return HomePanel(title: "Library", link: nil) {} content: {
            libraryLine("Skills", "puzzlepiece.extension", "\(lib.skills.count)", nil, .skills)
            libraryLine("Agents", "person.crop.square", "\(lib.agents.count)", nil, .agents)
            libraryLine("Plugins", "shippingbox", "\(plugins.count)", updates > 0 ? Words.plural(updates, "update") : nil, .plugins)
            libraryLine("MCP servers", "point.3.connected.trianglepath.dotted", "\(lib.servers.count)", nil, .mcp)
            libraryLine("Instructions", "text.alignleft", "CLAUDE.md", nil, .instructions)
        }
    }

    private func libraryLine(_ title: String, _ symbol: String, _ value: String, _ note: String?, _ page: Selection) -> some View {
        Button { model.selection = page } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 12.5)).foregroundStyle(Tone.faint).frame(width: 16)
                Text(title).font(.system(size: 13.5)).foregroundStyle(Tone.text)
                Spacer(minLength: 6)
                if let note { Text(note).font(.system(size: 12.5)).foregroundStyle(Tone.warn) }
                Text(value).font(.system(size: 13.5).monospacedDigit()).foregroundStyle(Tone.soft)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Safety

    private var safetyPanel: some View {
        let safety = model.workspace.safety
        let last = model.backups.lastBackup
        let bad = safety.checks.filter { $0.status != .ok }.count
        return HomePanel(title: "Safety", link: nil) {} content: {
            safetyLine("Backups", "externaldrive", last.map { Words.ago(minutes: max(0, Int(Date().timeIntervalSince($0) / 60))) } ?? "None yet", .backups)
            if !safety.checks.isEmpty {
                safetyLine("Health", "checkmark.shield", bad == 0 ? "All checks pass" : Words.plural(bad, "check") + " to look at", .health, warn: bad > 0)
            }
            if !safety.entries.isEmpty {
                safetyLine("Activity", "clock.arrow.circlepath", safety.undoableCount > 0 ? "\(Words.plural(safety.undoableCount, "change")) you can undo" : "Nothing to undo", .activity)
            }
        }
    }

    private func safetyLine(_ title: String, _ symbol: String, _ value: String, _ page: Selection, warn: Bool = false) -> some View {
        Button { model.selection = page } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 12.5)).foregroundStyle(warn ? Tone.warn : Tone.faint).frame(width: 16)
                Text(title).font(.system(size: 13.5)).foregroundStyle(Tone.text)
                Spacer(minLength: 6)
                Text(value).font(.system(size: 13)).foregroundStyle(warn ? Tone.warn : Tone.soft).lineLimit(1)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Usage in the side column: seven days in tokens, the last fourteen days as bars, who spent it, and the main model.
struct HomeUsagePanel: View {
    let model: AppModel

    var body: some View {
        let watch = model.workspace.watch
        let ids = model.countedIds
        let last = watch.usageDays.filter { $0.daysAgo < 14 }.sorted { $0.daysAgo > $1.daysAgo }
        let totals = last.map { $0.tokens(ids) }
        let peak = max(totals.max() ?? 1, 1)
        let week = watch.summary(range: 7, ids: ids)
        let top = watch.modelUse(week).first
        if week.total > 0 || totals.contains(where: { $0 > 0 }) {
            HomePanel(title: "Usage", link: "Open") { model.selection = .usage } content: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(Words.tokens(k: week.total)).font(.system(size: 22, weight: .bold).monospacedDigit())
                    Text("tokens in 7 days").font(.system(size: 13)).foregroundStyle(Tone.faint)
                }
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(Array(totals.enumerated()), id: \.offset) { index, value in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(index == totals.count - 1 ? Tone.text : Tone.faint.opacity(value > 0 ? 0.9 : 0.35))
                            .frame(height: max(3, 46 * CGFloat(value) / CGFloat(peak)))
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 46, alignment: .bottom)
                .padding(.top, 4)
                Text("Last 14 days").font(.system(size: 12.5)).foregroundStyle(Tone.faint)
                if week.total > 0 {
                    GeometryReader { proxy in
                        HStack(spacing: 2) {
                            ForEach(ids, id: \.self) { id in
                                let share = Double(week.current.reduce(0) { $0 + ($1.tokensK[id] ?? 0) }) / Double(week.total)
                                RoundedRectangle(cornerRadius: 2).fill(model.tint(id)).frame(width: max(2, proxy.size.width * share - 2))
                            }
                        }
                    }
                    .frame(height: 8).clipShape(Capsule()).padding(.top, 4)
                    FlowLayout(spacing: 14, lineSpacing: 4) {
                        ForEach(ids, id: \.self) { id in
                            let tokens = week.current.reduce(0) { $0 + ($1.tokensK[id] ?? 0) }
                            HStack(spacing: 6) {
                                AccountDot(color: model.tint(id), size: 8)
                                Text("\(model.countedLabel(id)) \(Int((Double(tokens) / Double(week.total) * 100).rounded()))%")
                            }
                            .font(.system(size: 12.5)).foregroundStyle(Tone.soft)
                        }
                    }
                }
                if let top { Text("\(top.name) carries \(top.percent)% of the week.").font(.system(size: 12.5)).foregroundStyle(Tone.faint) }
                ForEach(model.countedTogetherNotes, id: \.self) { note in
                    Text(note).font(.system(size: 12.5)).foregroundStyle(Tone.faint).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// A raised panel with a title, an optional link to its page and its lines.
struct HomePanel<Content: View>: View {
    var title: String
    var link: String?
    var open: () -> Void
    @ViewBuilder var content: Content

    init(title: String, link: String?, open: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.title = title
        self.link = link
        self.open = open
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 8)
                if let link { LinkButton(link, action: open) }
            }
            content
        }
        .padding(.top, 14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .overlay(alignment: .top) { Rectangle().fill(Tone.line).frame(height: 1) }
    }
}
