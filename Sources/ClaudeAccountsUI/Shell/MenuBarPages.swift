import SwiftUI
import ClaudeAccountsCore

// The overview pages: each account's limits, the newest conversations, where the week went and the tokens.

// MARK: - Sessions

/// A conversation as a card: pressing it carries it on. The newest stands out with a play button.
private struct MenuBarSessionCard: View {
    let model: AppModel
    let session: WorkSession
    /// The account asked for, and the one the press really goes to.
    let preferred: String?
    let target: String
    /// The account whose page this is; nil on the page across all of them.
    let page: String?
    let color: Color
    let newest: Bool
    @State private var hovered = false

    var body: some View {
        Button { model.resumeFromMenuBar(session, preferred: preferred) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text("\(project)\(rest)").font(.system(size: 10.5)).lineLimit(1)
                }
                Spacer(minLength: 6)
                if newest {
                    Image(systemName: "play.fill").font(.system(size: 9))
                        .frame(width: 24, height: 24).background(Circle().fill(MenuBarInk.text.opacity(0.12)))
                } else {
                    Text(age).font(.system(size: 11).monospacedDigit()).foregroundStyle(MenuBarInk.faint)
                }
            }
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(MenuBarInk.text.opacity(hovered ? 0.14 : newest ? 0.1 : 0.06)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Resume in \(model.accountLabel(target)), used \(age) ago. Right-click for more.")
        .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        ForEach(model.resumeChoices(session)) { choice in
            Button(choice.title) { model.resumeInDesktop(session, in: choice.id) }
                .disabled(!choice.possible)
        }
        let terminal = model.terminalTarget(session, preferred: preferred)
        Button("Resume in Terminal") {
            if let terminal { model.resume(session, in: terminal) }
        }
        .disabled(terminal == nil)
        if let folder = model.folder(of: session) {
            Divider()
            Button("Show folder in Finder") { model.reveal(path: model.resolvedPath(folder)) }
        }
    }

    private var project: Text {
        Text(session.project.isEmpty ? "No project" : session.project).fontWeight(.semibold).foregroundStyle(color)
    }

    private var rest: Text {
        Text(detail.map { ", \($0)" } ?? "").foregroundStyle(MenuBarInk.dim)
    }

    private var detail: String? {
        if page != target { return "in \(model.accountLabel(target))" }
        return session.hasTranscript && session.messages > 0 ? Words.plural(session.messages, "message") : nil
    }

    private var age: String {
        let minutes = session.minutesAgo
        if minutes < 1 { return "now" }
        return minutes < 60 ? "\(minutes) m" : minutes < 1440 ? "\(minutes / 60) h" : "\(minutes / 1440) d"
    }
}

private struct MenuBarSessions: View {
    let model: AppModel
    var preferred: String?
    var page: String?
    let colors: [String: Color]
    let showAll: () -> Void
    let showWindow: () -> Void

    var body: some View {
        let look = model.workspace.settings.menuBar
        let sessions = Array(model.menuBarRecent.prefix(look.sessionCount))
        if !model.sessionFiles.loaded {
            MenuBarSectionTitle(title: "Sessions")
            Text("Reading your conversations").font(.system(size: 11.5)).foregroundStyle(MenuBarInk.dim).menuBarCard()
        } else if !sessions.isEmpty {
            MenuBarSectionTitle(title: "Sessions", detail: "All \(model.workspace.sessions.sessions.count)", action: showAll)
            VStack(spacing: 6) {
                ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
                    MenuBarSessionCard(
                        model: model, session: session, preferred: preferred,
                        target: model.menuBarTarget(session, preferred: preferred) ?? preferred ?? session.account,
                        page: page, color: colors[session.project] ?? MenuBarInk.dim, newest: index == 0
                    )
                }
                if look.moveAdvice, let move = model.menuBarMove(preferred: preferred) {
                    MenuBarMoveCard(model: model, move: move, showWindow: showWindow)
                }
            }
        }
    }
}

/// Said when the account at hand is nearly full: the other one, and the way there.
private struct MenuBarMoveCard: View {
    let model: AppModel
    let move: AppModel.MenuBarMove
    let showWindow: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(move.words).font(.system(size: 11)).foregroundStyle(MenuBarInk.dim)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                if move.possible {
                    model.resumeFromMenuBar(move.session, preferred: move.to)
                } else {
                    showWindow()
                }
            } label: {
                Text(move.possible ? "Resume in \(model.accountLabel(move.to))" : "Finish setup")
                    .font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                    .padding(.horizontal, 9).frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MenuBarInk.text.opacity(0.1)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(move.possible ? "Carries on \(move.session.title)" : "\(model.accountLabel(move.to)) cannot be opened from here until the setup is finished")
        }
        .menuBarCard(vertical: 8)
    }
}

// MARK: - What used the 5 hours

private struct MenuBarUsedMost: View {
    let model: AppModel
    let card: BreakdownCard
    let showWindow: () -> Void

    var body: some View {
        let rows = Array(card.rows.filter { $0.kind == .conversation }.prefix(3))
        if !rows.isEmpty {
            MenuBarSectionTitle(title: "Used most", detail: card.byTokens ? "5 hours, by tokens" : "of the 5 hours")
            VStack(spacing: 7) {
                ForEach(rows) { row in
                    Button {
                        showWindow()
                        if let session = row.open { model.openSession(session) }
                    } label: {
                        HStack(spacing: 8) {
                            Text(row.title).lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 4)
                            Text("\(row.percent)%").foregroundStyle(MenuBarInk.dim).monospacedDigit()
                        }
                        .font(.system(size: 12))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(row.detail)
                }
            }
            .menuBarCard()
        }
    }
}

// MARK: - Projects and tokens

/// Where the week's tokens went: one bar in the projects' colours, and what each colour is.
private struct MenuBarProjects: View {
    let stats: AppModel.MenuBarStats
    let colors: [String: Color]

    private var parts: [(name: String, percent: Int, color: Color)] {
        stats.projects.map { ($0.name, $0.percent, colors[$0.name] ?? MenuBarInk.dim) }
            + (stats.otherPercent > 0 ? [("Other", stats.otherPercent, MenuBarInk.faint)] : [])
    }

    var body: some View {
        MenuBarSectionTitle(title: "Projects", detail: "last 7 days")
        VStack(alignment: .leading, spacing: 9) {
            GeometryReader { geometry in
                let room = geometry.size.width - CGFloat(max(0, parts.count - 1)) * 2
                HStack(spacing: 2) {
                    ForEach(parts.indices, id: \.self) { index in
                        Rectangle().fill(parts[index].color).frame(width: max(3, room * CGFloat(parts[index].percent) / 100))
                    }
                }
            }
            .frame(height: 10)
            .clipShape(Capsule())
            .accessibilityHidden(true)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], spacing: 6) {
                ForEach(parts.indices, id: \.self) { index in
                    HStack(spacing: 7) {
                        RoundedRectangle(cornerRadius: 3).fill(parts[index].color).frame(width: 9, height: 9)
                        Text(parts[index].name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text("\(parts[index].percent)%").foregroundStyle(MenuBarInk.dim).monospacedDigit()
                    }
                    .font(.system(size: 12))
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .menuBarCard()
    }
}

/// Today, the week and how many conversations, over the last two weeks day by day.
private struct MenuBarTokens: View {
    let stats: AppModel.MenuBarStats?
    let color: Color
    /// Why the numbers are more than this account's, when they are.
    var note: String?

    var body: some View {
        if let stats, stats.busiest > 0 {
            MenuBarSectionTitle(title: "Tokens", detail: "busiest \(Words.tokens(k: stats.busiest))")
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 18) {
                    figure(Words.tokens(k: stats.today), "today")
                    figure(Words.tokens(k: stats.week), "7 days")
                    figure("\(stats.conversations)", "conversations")
                        .help("Conversations that used tokens in the last 7 days")
                }
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(stats.days) { day in
                        let words = "\(day.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(Locale(identifier: "en_GB")))): \(Words.tokens(k: day.tokensK)) tokens"
                        UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3)
                            .fill(color.opacity(day.id == 0 ? 1 : 0.45))
                            .frame(height: max(2, 40 * CGFloat(day.tokensK) / CGFloat(stats.busiest)))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .contentShape(Rectangle())
                            .help(words)
                            .accessibilityLabel(words)
                    }
                }
                .frame(height: 40)
                if let note {
                    Text(note).font(.system(size: 10.5)).foregroundStyle(MenuBarInk.dim).fixedSize(horizontal: false, vertical: true)
                }
            }
            .menuBarCard()
        } else {
            Text(stats == nil ? "Counting tokens" : "No tokens counted in the last 14 days")
                .font(.system(size: 11.5)).foregroundStyle(MenuBarInk.dim).menuBarCard()
        }
    }

    private func figure(_ value: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.system(size: 17, weight: .bold).monospacedDigit())
            Text(name).font(.system(size: 10.5)).foregroundStyle(MenuBarInk.dim)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Asking for the limits

/// When the limits were last asked for, and the way to ask again. Only with Claude Code to ask.
private struct MenuBarRefresh: View {
    let model: AppModel

    var body: some View {
        if model.usageFiles.canAsk {
            let asking = model.usageFiles.asking
            HStack(spacing: 8) {
                Text(model.limitsRefreshWords).font(.system(size: 10.5)).foregroundStyle(MenuBarInk.dim)
                Spacer(minLength: 8)
                Button { Task { await model.usageFiles.ask() } } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .semibold))
                        Text("Refresh").font(.system(size: 11.5, weight: .semibold))
                    }
                    .padding(.horizontal, 9).frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MenuBarInk.text.opacity(0.1)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(asking)
                .opacity(asking ? 0.45 : 1)
                .help("Asks each account's Claude Code where its limits stand")
            }
            .padding(.leading, 2)
        }
    }
}

// MARK: - Pages

/// The colours of the project names a page shows: those of the week first, then those of the conversations.
@MainActor
private func projectColors(_ model: AppModel, _ stats: AppModel.MenuBarStats?) -> [String: Color] {
    MenuBarHue.map((stats?.projects.map(\.name) ?? []) + model.menuBarRecent.map(\.project))
}

struct MenuBarAccountPage: View {
    let model: AppModel
    let space: AppModel.MenuBarSpace
    let showWindow: () -> Void
    let showConversations: () -> Void

    private var card: AppModel.PlanCard { space.card }

    var body: some View {
        // Accounts that share their conversations have one set of numbers, under the first of them.
        let counted = model.workspace.watch.group(of: card.id).first ?? card.id
        let stats = model.menuBarStats([counted])
        let colors = projectColors(model, stats)
        let look = model.workspace.settings.menuBar
        VStack(alignment: .leading, spacing: 10) {
            MenuBarRefresh(model: model)
            MenuBarAccountHead(model: model, card: card, showWindow: showWindow)
            MenuBarLimitsCard(space: space, look: look)
            if look.breakdown, model.sessionFiles.loaded {
                MenuBarUsedMost(model: model, card: model.breakdownCard(card.id, window: .five), showWindow: showWindow)
            }
            if look.sessions {
                MenuBarSessions(
                    model: model, preferred: card.id, page: card.id, colors: colors, showAll: showConversations, showWindow: showWindow
                )
            }
            if look.projects, model.sessionFiles.loaded, let stats, !stats.projects.isEmpty {
                MenuBarProjects(stats: stats, colors: colors)
            }
            if look.tokens {
                MenuBarTokens(stats: stats, color: AccountColor.resolve(for: card.account).color, note: model.countedTogetherNote(card.id))
            }
        }
    }
}

struct MenuBarOverviewPage: View {
    let model: AppModel
    let spaces: [AppModel.MenuBarSpace]
    let showWindow: () -> Void
    let showConversations: () -> Void

    var body: some View {
        let best = model.planBest(spaces.map(\.card))
        let look = model.workspace.settings.menuBar
        VStack(alignment: .leading, spacing: 10) {
            MenuBarRefresh(model: model)
            ForEach(spaces) { space in
                MenuBarAccountHead(model: model, card: space.card, best: best?.accountId == space.id && spaces.count > 1, showWindow: showWindow)
                MenuBarLimitsCard(space: space, look: look)
            }
            if look.sessions {
                MenuBarSessions(
                    model: model, preferred: best?.accountId, page: nil,
                    colors: projectColors(model, model.menuBarStats(model.countedIds)), showAll: showConversations, showWindow: showWindow
                )
            }
        }
    }
}
