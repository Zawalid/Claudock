import SwiftUI

private enum ProjectTab: String, Hashable {
    case sessions, instructions, servers, activity
}

/// One folder: who worked in it, its instructions and servers, what Claude changed, and which account it opens with.
struct ProjectPage: View {
    let model: AppModel
    let id: String

    @State private var tab: ProjectTab = .sessions
    @State private var menu: PopMenuSpec?

    private var store: SessionStore { model.workspace.sessions }

    var body: some View {
        Group {
            if let project = store.project(id: id) {
                content(project)
            } else {
                missing
            }
        }
        .background(Tone.shell)
        .popMenuHost($menu, model: model)
        .onChange(of: id) { tab = .sessions }
    }

    private var missing: some View {
        Page() {
            Crumb(title: "Projects") { model.selection = .projects }
            EmptyNote(symbol: "folder", title: "No project called \(id)", text: "It may have been moved or renamed.") {
                Button("Back to Projects") { model.selection = .projects }.buttonStyle(.line)
            }
        }
    }

    private func content(_ project: WorkProject) -> some View {
        let sessions = store.sessions(in: project.id)
        let servers = store.servers(of: project.id)
        let preferred = store.defaultAccount(of: project)
        let messages = sessions.reduce(0) { $0 + $1.messages }
        let files = sessions.reduce(0) { $0 + $1.files }
        let commits = sessions.reduce(0) { $0 + $1.commits }
        return Page() {
            Crumb(title: "Projects") { model.selection = .projects }
            head(project, preferred: preferred)
            tags(project).padding(.top, 12)
            StatStrip(stats: [
                Stat(value: "\(sessions.count)", label: Words.noun(sessions.count, "session")),
                Stat(value: "\(messages)", label: Words.noun(messages, "message")),
                Stat(value: Words.tokens(k: sessions.reduce(0) { $0 + $1.tokensK }), label: "tokens"),
                Stat(value: "\(files)", label: Words.noun(files, "file") + " changed"),
                Stat(value: "\(commits)", label: Words.noun(commits, "commit")),
            ])
            TabBar(items: [
                .init(id: .sessions, title: "Sessions", count: "\(sessions.count)"),
                .init(id: .instructions, title: "Instructions", count: nil),
                .init(id: .servers, title: "Servers", count: "\(servers.count)"),
                .init(id: .activity, title: "Activity", count: nil),
            ], selection: $tab)
            SideBySide(side: 320, main: 420, spacing: 36, stackedSpacing: 22) {
                tabBody(project, sessions: sessions, servers: servers)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                side(project, preferred: preferred)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Tone.row))
            }
            .padding(.top, 22)
        }
    }

    // MARK: Head

    private func folderPath(_ project: WorkProject) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "folder").font(.system(size: 11.5)).foregroundStyle(Tone.faint)
            Text(project.path).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Tone.soft).lineLimit(1).truncationMode(.middle)
        }
    }

    private func folderActions(_ project: WorkProject) -> some View {
        HStack(spacing: 8) {
            Button("Show in Finder") { showInFinder(project) }.buttonStyle(.quietSmall).fixedSize()
            if let folder = project.full {
                Button("Rename folder...") { model.presentProjectRename(of: folder) }.buttonStyle(.quietSmall).fixedSize()
            }
        }
    }

    private func head(_ project: WorkProject, preferred: String) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text(project.id)
                    .font(.system(size: 28, weight: .bold)).tracking(-0.4)
                    .foregroundStyle(Tone.text)
                    .accessibilityAddTraits(.isHeader)
                // The actions go under the path when the two do not fit beside each other.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        folderPath(project)
                        folderActions(project)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        folderPath(project)
                        folderActions(project)
                    }
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 1) {
                Button {
                    if model.desktopLinksAvailable {
                        model.newDesktopSession(in: preferred, folder: project.full ?? project.path)
                    } else {
                        openTerminal(project, with: preferred)
                    }
                } label: {
                    if model.desktopLinksAvailable {
                        HStack(spacing: 6) { Symbol("macwindow", size: 12); Text("Open in \(model.accountLabel(preferred))") }
                    } else {
                        HStack(spacing: 6) { Symbol("terminal", size: 12); Text("Open in Terminal with \(model.accountLabel(preferred))") }
                    }
                }
                .buttonStyle(SplitKeyStyle(leading: true))
                Button {
                    menu = PopMenuSpec(anchor: "open", entries: terminalEntries(project, current: preferred), trailingEdge: true)
                } label: {
                    Symbol("chevron.down", size: 11)
                }
                .buttonStyle(SplitKeyStyle(leading: false))
                .help("Choose another account")
                .accessibilityLabel("Choose another account")
                .popAnchor("open")
            }
        }
    }

    private func showInFinder(_ project: WorkProject) {
        if let full = project.full { model.sessionFiles.reveal(full) }
    }

    private func openTerminal(_ project: WorkProject, with account: String) {
        model.openInTerminal(command: model.shellCommand(for: account), directory: project.full ?? project.path, named: model.command(for: account))
    }

    private func terminalEntries(_ project: WorkProject, current: String) -> [PopMenuEntry] {
        var entries: [PopMenuEntry] = []
        if model.desktopLinksAvailable {
            entries.append(.head("Open in the desktop app"))
            for account in model.accounts {
                var entry = PopMenuEntry(kind: .item, title: account.label, avatar: account.id, on: account.id == current)
                entry.action = { model.newDesktopSession(in: account.id, folder: project.full ?? project.path) }
                entries.append(entry)
            }
            entries.append(.rule)
        }
        entries.append(.head("Open in Terminal with"))
        for account in model.accounts {
            var entry = PopMenuEntry(kind: .item, title: account.label, avatar: account.id, trailing: model.command(for: account.id), on: account.id == current)
            entry.action = { openTerminal(project, with: account.id) }
            entries.append(entry)
        }
        entries.append(.rule)
        var copy = PopMenuEntry(kind: .item, title: "Copy the command", symbol: Glyph.copy)
        copy.action = {
            let command = model.shellCommand(for: current)
            guard !command.isEmpty else {
                model.notify("\(model.accountLabel(current)) has no Terminal command, so there is nothing to copy.")
                return
            }
            model.copyToPasteboard("cd \(TerminalLauncher.quote(model.resolvedPath(project.full ?? project.path))) && { \(command); }")
            model.notify("Copied the command")
        }
        entries.append(copy)
        return entries
    }

    private func tags(_ project: WorkProject) -> some View {
        HStack(spacing: 10) {
            if project.branch.isEmpty {
                Tag("Not a git folder")
            } else {
                IconTag(symbol: "arrow.triangle.branch", text: project.branch)
                if project.dirty > 0 { Tag("\(Words.plural(project.dirty, "file")) changed", mood: .amber) } else { Tag("Clean", mood: .green) }
            }
            Tag(project.language)
            if project.hasInstructions { Tag("Has CLAUDE.md") }
            Spacer(minLength: 0)
        }
    }

    // MARK: Tabs

    @ViewBuilder
    private func tabBody(_ project: WorkProject, sessions: [WorkSession], servers: [ProjectServer]) -> some View {
        switch tab {
        case .sessions: sessionsTab(project, sessions: sessions)
        case .instructions: instructionsTab(project)
        case .servers: serversTab(project, servers: servers)
        case .activity: activityTab(sessions)
        }
    }

    private func sessionsTab(_ project: WorkProject, sessions: [WorkSession]) -> some View {
        let chosen = store.projectAccountFilter[project.id] ?? "all"
        let counts = store.counts(in: project.id)
        let shown = sessions.filter { chosen == "all" || $0.account == chosen }
        let items: [Seg<String>.Item] = [.init(id: "all", title: "All \(sessions.count)")]
            + model.accounts.map { .init(id: $0.id, title: "\($0.label) \(counts[$0.id] ?? 0)") }
        return VStack(alignment: .leading, spacing: 12) {
            Seg(items: items, selection: Binding(get: { chosen }, set: { store.projectAccountFilter[project.id] = $0 }))
            if shown.isEmpty {
                EmptyNote(symbol: "bubble.left", title: "No sessions with this account", text: "Nobody has used \(project.id) with it yet.")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, session in
                        sessionRow(session, rule: index > 0)
                    }
                }
            }
        }
    }

    private func sessionRow(_ session: WorkSession, rule: Bool) -> some View {
        Button {
            model.openSession(session.id)
        } label: {
            HStack(spacing: 14) {
                AccountDot(color: model.tint(session.account), size: 8).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(session.title).font(.system(size: 14, weight: .medium)).foregroundStyle(Tone.text).lineLimit(1)
                        if session.pinned { Tag("Pinned") }
                    }
                    Text(subtitle(session)).font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(Words.duration(session.minutes)).font(.system(size: 12.5).monospacedDigit()).foregroundStyle(Tone.soft)
                Text(Words.ago(minutes: session.minutesAgo)).font(.system(size: 13)).foregroundStyle(Tone.soft)
                    .frame(width: 112, alignment: .trailing)
            }
            .rowSurface()
            .frame(minHeight: 52)
            .overlay(alignment: .top) { if rule { RowRule() } }
        }
        .buttonStyle(.plain)
    }

    private func subtitle(_ session: WorkSession) -> String {
        var parts = [model.accountLabel(session.account), session.model, Words.plural(session.messages, "message")]
        if !session.branch.isEmpty { parts.append(session.branch) }
        return parts.joined(separator: "  ·  ")
    }

    private func editedText(_ project: WorkProject) -> String {
        guard let days = project.instructionsAgeDays else { return "at an unknown time" }
        return days == 0 ? "today" : "\(Words.plural(days, "day")) ago"
    }

    @ViewBuilder
    private func instructionsTab(_ project: WorkProject) -> some View {
        if !project.hasInstructions {
            EmptyNote(
                symbol: "text.alignleft", title: "No instructions in this folder",
                text: "A CLAUDE.md file tells Claude how this project works: the stack, the rules, the commands. Every account that opens the folder reads it."
            ) {
                Button("Create CLAUDE.md") { model.present { CreateInstructionsSheet(model: model, project: project) } }.buttonStyle(.key)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    IconTile(symbol: "doc.text", size: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("CLAUDE.md").font(.system(size: 14, weight: .semibold)).foregroundStyle(Tone.text)
                        Text("\(project.path)/CLAUDE.md  ·  edited \(editedText(project))")
                            .font(.system(size: 12.5)).foregroundStyle(Tone.soft).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    Button("Show in Finder") { showInFinder(project) }.buttonStyle(.quietSmall)
                    Button("Open on the Instructions page") { model.selection = .instructions }.buttonStyle(.lineSmall)
                }
                .padding(.vertical, 12)
                ScrollView {
                    Text(project.instructionsText ?? "This file could not be read.")
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(Tone.text)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                }
                .frame(maxHeight: 340)
                .fixedSize(horizontal: false, vertical: true)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Tone.tile))
                .padding(.top, 6)
                HStack(spacing: 8) {
                    Text("Read by")
                    ForEach(store.accounts(in: project.id, order: model.accounts.map(\.id)), id: \.self) { account in
                        HStack(spacing: 5) {
                            AccountDot(color: model.tint(account), size: 8)
                            Text(model.accountLabel(account))
                        }
                    }
                    Text(". It adds to the instructions each account already has.")
                }
                .font(.system(size: 12.5))
                .foregroundStyle(Tone.faint)
                .padding(.top, 12)
            }
        }
    }

    @ViewBuilder
    private func serversTab(_ project: WorkProject, servers: [ProjectServer]) -> some View {
        if servers.isEmpty {
            EmptyNote(
                symbol: "point.3.connected.trianglepath.dotted", title: "No servers of its own",
                text: "This project uses the MCP servers of the account it opens with. Servers written in .mcp.json in this folder are listed here."
            )
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("Defined in .mcp.json in this folder. Only sessions started here can use them.")
                    .font(.system(size: 13)).foregroundStyle(Tone.soft)
                VStack(spacing: 0) {
                    ForEach(Array(servers.enumerated()), id: \.element.id) { index, server in
                        HStack(spacing: 14) {
                            IconTile(symbol: "point.3.connected.trianglepath.dotted", size: 28)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(server.name).font(.system(size: 14, weight: .medium)).foregroundStyle(Tone.text)
                                Text(server.transport).font(.system(size: 12.5)).foregroundStyle(Tone.faint)
                            }
                            Spacer(minLength: 8)
                            Text("Any account that opens this folder").font(.system(size: 13)).foregroundStyle(Tone.faint)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 11)
                        .frame(minHeight: 52)
                        .overlay(alignment: .top) { if index > 0 { RowRule() } }
                    }
                }
            }
        }
    }

    private func activityTab(_ sessions: [WorkSession]) -> some View {
        var groups: [(title: String, sessions: [WorkSession])] = []
        for session in sessions {
            let title = Words.dayGroup(minutes: session.minutesAgo)
            if let index = groups.firstIndex(where: { $0.title == title }) {
                groups[index].sessions.append(session)
            } else {
                groups.append((title, [session]))
            }
        }
        return VStack(alignment: .leading, spacing: 0) {
            Text("What Claude changed in this folder, from the sessions that ran here.")
                .font(.system(size: 13)).foregroundStyle(Tone.soft)
            ForEach(groups, id: \.title) { group in
                Text(group.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Tone.text)
                    .padding(.horizontal, 10)
                    .padding(.top, 22)
                    .padding(.bottom, 4)
                ForEach(Array(group.sessions.enumerated()), id: \.element.id) { index, session in
                    activityRow(session, rule: index > 0)
                }
            }
        }
    }

    private func activityRow(_ session: WorkSession, rule: Bool) -> some View {
        let bits = [
            session.files > 0 ? "\(Words.plural(session.files, "file")) changed" : "",
            session.commits > 0 ? Words.plural(session.commits, "commit") : "",
        ].filter { !$0.isEmpty }.joined(separator: ", ")
        return Button {
            model.openSession(session.id)
        } label: {
            HStack(spacing: 14) {
                IconTile(symbol: session.commits > 0 ? "arrow.triangle.branch" : session.files > 0 ? "doc.text" : "bubble.left", size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(bits.isEmpty ? "No file changes" : bits).font(.system(size: 14, weight: .medium)).foregroundStyle(Tone.text)
                    Text(session.title).font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1)
                }
                Spacer(minLength: 8)
                HStack(spacing: 7) {
                    AccountDot(color: model.tint(session.account), size: 8)
                    Text(model.accountLabel(session.account))
                }
                .font(.system(size: 13)).foregroundStyle(Tone.soft)
                Text(Words.ago(minutes: session.minutesAgo)).font(.system(size: 13)).foregroundStyle(Tone.soft)
                    .frame(width: 112, alignment: .trailing)
            }
            .rowSurface()
            .frame(minHeight: 52)
            .overlay(alignment: .top) { if rule { RowRule() } }
        }
        .buttonStyle(.plain)
    }

    // MARK: Side

    private func side(_ project: WorkProject, preferred: String) -> some View {
        let counts = store.counts(in: project.id)
        return VStack(alignment: .leading, spacing: 0) {
            heading("Opens with", first: true)
            Button {
                menu = PopMenuSpec(anchor: "def", entries: defaultEntries(project, current: preferred), trailingEdge: false, minWidth: 280)
            } label: {
                HStack(spacing: 9) {
                    Circle().fill(model.tint(preferred)).frame(width: 8, height: 8)
                    Text(model.accountLabel(preferred)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tone.text)
                    Text(model.command(for: preferred)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tone.faint)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Tone.faint)
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Tone.tile))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popAnchor("def")
            Text("The account suggested when you open this project from the list, Home or the menu bar. You can still pick another each time.")
                .font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            heading("Folder")
            fact("Path", project.path, mono: true)
            fact("Branch", project.branch.isEmpty ? "None" : project.branch, faint: project.branch.isEmpty)
            fact("Language", project.language)
            fact("Instructions", project.hasInstructions ? "CLAUDE.md" : "None", faint: !project.hasInstructions)
            heading("Worked on by")
            ForEach(model.accounts, id: \.id) { account in
                HStack(spacing: 10) {
                    Circle().fill(model.tint(account.id)).frame(width: 8, height: 8).frame(width: 18)
                    Text(account.label).font(.system(size: 13.5)).foregroundStyle(counts[account.id] == nil ? Tone.faint : Tone.text)
                    Spacer(minLength: 8)
                    Text(counts[account.id].map { Words.plural($0, "session") } ?? "None")
                        .font(.system(size: 12.5).monospacedDigit()).foregroundStyle(Tone.faint)
                }
                .padding(.vertical, 5)
            }
        }
    }

    private func heading(_ title: String, first: Bool = false) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Tone.soft)
            .padding(.top, first ? 0 : 22)
            .padding(.bottom, 9)
            .accessibilityAddTraits(.isHeader)
    }

    private func fact(_ key: String, _ value: String, mono: Bool = false, faint: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(key).foregroundStyle(Tone.soft)
            Spacer(minLength: 8)
            Text(value)
                .font(mono ? .system(size: 12.5, design: .monospaced) : .system(size: 13.5))
                .foregroundStyle(faint ? Tone.faint : Tone.text)
                .lineLimit(1)
                .truncationMode(mono ? .middle : .tail)
                .frame(maxWidth: 170, alignment: .trailing)
                .help(value)
        }
        .font(.system(size: 13.5))
        .padding(.vertical, 5)
    }

    private func defaultEntries(_ project: WorkProject, current: String) -> [PopMenuEntry] {
        var entries: [PopMenuEntry] = [.head("Opens with")]
        for account in model.accounts {
            var entry = PopMenuEntry(kind: .item, title: account.label, avatar: account.id, trailing: model.command(for: account.id), on: account.id == current)
            entry.action = {
                store.setDefaultAccount(account.id, for: project.id)
                model.notify("\(project.id) opens with \(account.label)")
            }
            entries.append(entry)
        }
        return entries
    }
}

/// One half of the split key at the head of a project: the main part or the chevron beside it.
private struct SplitKeyStyle: ButtonStyle {
    var leading: Bool

    func makeBody(configuration: Configuration) -> some View {
        Inner(configuration: configuration, leading: leading)
    }

    private struct Inner: View {
        let configuration: ButtonStyleConfiguration
        let leading: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            let corners = RectangleCornerRadii(
                topLeading: leading ? 7 : 0, bottomLeading: leading ? 7 : 0,
                bottomTrailing: leading ? 0 : 7, topTrailing: leading ? 0 : 7
            )
            configuration.label
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Tone.accentInk)
                .padding(.horizontal, leading ? 18 : 10)
                .frame(height: 34)
                .background(UnevenRoundedRectangle(cornerRadii: corners, style: .continuous).fill(Tone.accent))
                .brightness(configuration.isPressed ? -0.06 : (hovering ? 0.07 : 0))
                .contentShape(UnevenRoundedRectangle(cornerRadii: corners, style: .continuous))
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : Motion.quick, value: configuration.isPressed)
        }
    }
}
