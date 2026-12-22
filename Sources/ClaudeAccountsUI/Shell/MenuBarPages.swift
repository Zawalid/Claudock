import SwiftUI
import ClaudeAccountsCore

// The pages of the panel. Colour means one thing here: a limit is close (orange) or reached (red). The pace mark is
// green or orange.

/// The panel's colours, as plain colours: the system's label styles would blend into whatever is behind the glass.
enum MenuBarInk {
    static let text = dynamic(light: .black, dark: .white)
    static let dim = text.opacity(0.6)
    static let faint = text.opacity(0.4)
    static let rule = text.opacity(0.14)
    static let track = text.opacity(0.12)
    /// Laid over the window's material, so that only a little of what is behind comes through.
    static let glass = dynamic(light: NSColor(white: 0.97, alpha: 0.78), dark: NSColor(srgbRed: 40 / 255, green: 40 / 255, blue: 44 / 255, alpha: 0.74))

    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
}

/// A hairline between the sections of a page.
struct MenuBarRule: View {
    var vertical = false

    var body: some View {
        Rectangle().fill(MenuBarInk.rule).frame(width: vertical ? 0.5 : nil, height: vertical ? nil : 0.5)
    }
}

private func level(_ percent: Int) -> Color {
    percent >= 90 ? .red : percent >= 80 ? .orange : MenuBarInk.text
}

/// One limit: its name and number, a bar with a mark where an even pace would be, and what that means.
private struct MenuBarLimit: View {
    var name: String
    var percent: Int?
    var pace: AppModel.Pace?
    var leading: String = ""
    var trailing: String = ""

    var body: some View {
        VStack(spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(name).font(.system(size: 12))
                Spacer(minLength: 8)
                Text(percent.map { "\($0)%" } ?? "No reading")
                    .font(.system(size: 12, weight: percent == nil ? .regular : .semibold).monospacedDigit())
                    .foregroundStyle(percent.map(level) ?? MenuBarInk.dim)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(MenuBarInk.track)
                    if let percent, percent > 0 {
                        Capsule().fill(level(percent).opacity(percent >= 80 ? 1 : 0.8))
                            .frame(width: max(6, geometry.size.width * CGFloat(min(percent, 100)) / 100))
                    }
                    if let pace {
                        Rectangle().fill(pace.reserve >= -3 ? Color.green : .orange)
                            .frame(width: 2, height: 10)
                            .offset(x: (geometry.size.width - 2) * pace.expected / 100)
                    }
                }
                // The mark is taller than the bar and reaches out of it evenly.
                .frame(height: 6)
            }
            .frame(height: 6)
            if !leading.isEmpty || !trailing.isEmpty {
                HStack(spacing: 8) {
                    Text(leading)
                    Spacer(minLength: 8)
                    Text(trailing)
                }
                .font(.system(size: 10.5)).foregroundStyle(MenuBarInk.dim).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The two limits of an account, and the Opus week when it is in use.
private struct MenuBarLimits: View {
    let space: AppModel.MenuBarSpace

    private var card: AppModel.PlanCard { space.card }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let alert = card.alert {
                Text(alert).font(.system(size: 12, weight: .semibold)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if space.isEmpty {
                Text("No reading yet. Claude records its limits while it is open, so open \(card.account.label) once.")
                    .font(.system(size: 12)).foregroundStyle(MenuBarInk.dim)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if let five = card.meters.first {
                    MenuBarLimit(name: "5-hour limit", percent: five.percent, pace: space.fivePace,
                                 leading: space.fivePace?.words ?? left(five), trailing: five.percent == nil ? "" : five.note)
                }
                if card.meters.count > 1 {
                    let week = card.meters[1]
                    MenuBarLimit(name: "Week", percent: week.percent, pace: space.weekPace,
                                 leading: space.weekPace?.words ?? left(week),
                                 trailing: week.endsAt != nil ? week.note : space.stale ? "" : space.read ?? "")
                }
                if card.meters.count > 2 {
                    MenuBarLimit(name: "Opus week", percent: card.meters[2].percent, trailing: card.meters[2].note)
                }
            }
            if space.stale || card.waiting > 0 {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(space.stale ? card.footnote : "").fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if card.waiting > 0 { Text("\(card.waiting) waiting") }
                }
                .font(.system(size: 10.5)).foregroundStyle(MenuBarInk.dim)
            }
        }
    }

    private func left(_ meter: AppModel.PlanMeter) -> String {
        meter.percent.map { "\(max(0, 100 - $0))% left" } ?? meter.note
    }
}

/// The name of an account, its plan, and the button that opens it.
private struct MenuBarAccountHead: View {
    let model: AppModel
    let card: AppModel.PlanCard
    var best = false
    let showWindow: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(card.account.label).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            if let plan = card.plan { Text(plan).font(.system(size: 12)).foregroundStyle(MenuBarInk.dim) }
            if best { Text("Most room").font(.system(size: 11.5)).foregroundStyle(.green) }
            Spacer(minLength: 8)
            // Before the first setup no account can be opened from here, so the button leads to the setup.
            if model.legacyImportPending {
                Button("Set up", action: showWindow)
                    .buttonStyle(MenuBarPillStyle())
                    .help("Finish setup in \(Brand.productName) to open accounts from here")
                    .accessibilityLabel("Set up \(Brand.productName)")
            } else {
                Button(card.action) { model.open(accountId: card.id) }
                    .buttonStyle(MenuBarPillStyle())
                    .disabled(card.disabledReason != nil)
                    .reason(card.disabledReason)
                    .accessibilityLabel("\(card.action) \(card.account.label)")
            }
        }
    }
}

// MARK: - Figures

/// Today, the week and how many conversations, then the last two weeks day by day.
private struct MenuBarFigures: View {
    let stats: AppModel.MenuBarStats?
    /// Why the numbers are more than this account's, when they are.
    var note: String?

    var body: some View {
        if let stats, stats.busiest == 0 {
            Text("No tokens counted in the last 14 days").font(.system(size: 11.5)).foregroundStyle(MenuBarInk.dim)
        } else if let stats {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    figure("Today", Words.tokens(k: stats.today))
                    MenuBarRule(vertical: true).padding(.trailing, 10)
                    figure("7 days", Words.tokens(k: stats.week))
                    MenuBarRule(vertical: true).padding(.trailing, 10)
                    figure("Conversations", "\(stats.conversations)")
                        .help("Conversations that used tokens in the last 7 days")
                }
                .fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(note).font(.system(size: 10.5)).foregroundStyle(MenuBarInk.dim)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                }
            }
            MenuBarRule()
            chart(stats)
        } else {
            Text("Counting tokens").font(.system(size: 11.5)).foregroundStyle(MenuBarInk.dim)
        }
    }

    private func figure(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.system(size: 10.5)).foregroundStyle(MenuBarInk.dim)
            Text(value).font(.system(size: 17, weight: .semibold).monospacedDigit())
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func chart(_ stats: AppModel.MenuBarStats) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Tokens, last 14 days").font(.system(size: 12))
                Spacer(minLength: 8)
                Text("busiest \(Words.tokens(k: stats.busiest))").font(.system(size: 12)).foregroundStyle(MenuBarInk.dim)
            }
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(stats.days) { day in
                    let words = "\(day.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(Locale(identifier: "en_GB")))): \(Words.tokens(k: day.tokensK)) tokens"
                    UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2)
                        .fill(MenuBarInk.text.opacity(day.id == 0 ? 1 : 0.35))
                        .frame(height: max(2, 54 * CGFloat(day.tokensK) / CGFloat(stats.busiest)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .contentShape(Rectangle())
                        .help(words)
                        .accessibilityLabel(words)
                }
            }
            .frame(height: 54)
        }
    }
}

/// Which folders the week's tokens went to.
private struct MenuBarProjects: View {
    let projects: [AppModel.MenuBarStats.Project]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Where this week went").font(.system(size: 12))
            ForEach(projects) { project in
                HStack(spacing: 8) {
                    Text(project.name).lineLimit(1).truncationMode(.middle)
                        .frame(width: 96, alignment: .leading)
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(MenuBarInk.track)
                            Capsule().fill(MenuBarInk.text.opacity(0.7))
                                .frame(width: max(4, geometry.size.width * CGFloat(project.percent) / 100))
                        }
                    }
                    .frame(height: 4)
                    Text("\(project.percent)%").foregroundStyle(MenuBarInk.dim).monospacedDigit()
                        .frame(width: 38, alignment: .trailing)
                }
                .font(.system(size: 12))
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - Conversations

/// A conversation as a menu item: the whole row resumes it.
private struct MenuBarConversation: View {
    let title: String
    let age: String
    let help: String
    let run: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: run) {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 12)).lineLimit(1)
                Spacer(minLength: 6)
                Text(age).font(.system(size: 12).monospacedDigit()).foregroundStyle(MenuBarInk.faint)
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(MenuBarInk.text.opacity(hovered ? 0.1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityHint(help)
        .padding(.horizontal, -6)
    }
}

/// The newest conversations, to carry on in `target` (nil: each in its own account).
private struct MenuBarContinue: View {
    let model: AppModel
    let target: String?
    var showAll: (() -> Void)?

    var body: some View {
        let sessions = Array(model.menuBarRecent.prefix(2))
        if !model.sessionFiles.loaded {
            MenuBarRule()
            Text("Reading your conversations").font(.system(size: 12)).foregroundStyle(MenuBarInk.dim)
        } else if !sessions.isEmpty {
            MenuBarRule()
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(heading(sessions)).font(.system(size: 12)).foregroundStyle(MenuBarInk.dim)
                    Spacer(minLength: 8)
                    if let showAll {
                        Button("All", action: showAll)
                            .buttonStyle(.plain)
                            .font(.system(size: 11)).foregroundStyle(MenuBarInk.dim)
                            .accessibilityLabel("All conversations")
                    }
                }
                ForEach(sessions) { session in
                    let account = model.menuBarTarget(session, preferred: target) ?? target ?? session.account
                    MenuBarConversation(title: session.title, age: age(session.minutesAgo), help: "Resume in \(model.accountLabel(account))") {
                        model.resumeFromMenuBar(session, preferred: target)
                    }
                }
            }
        }
    }

    /// Names an account only when every row would open in it.
    private func heading(_ sessions: [WorkSession]) -> String {
        guard let target, sessions.allSatisfy({ model.menuBarTarget($0, preferred: target) == target }) else { return "Continue" }
        return "Continue in \(model.accountLabel(target))"
    }

    private func age(_ minutes: Int) -> String {
        if minutes < 1 { return "now" }
        return minutes < 60 ? "\(minutes) m" : minutes < 1440 ? "\(minutes / 60) h" : "\(minutes / 1440) d"
    }
}

// MARK: - Pages

struct MenuBarAccountPage: View {
    let model: AppModel
    let space: AppModel.MenuBarSpace
    let showWindow: () -> Void

    private var card: AppModel.PlanCard { space.card }

    var body: some View {
        // Accounts that share their conversations have one set of numbers, under the first of them.
        let counted = model.workspace.watch.group(of: card.id).first ?? card.id
        let stats = model.menuBarStats([counted])
        VStack(alignment: .leading, spacing: 11) {
            MenuBarAccountHead(model: model, card: card, showWindow: showWindow)
            MenuBarRule()
            MenuBarLimits(space: space)
            MenuBarRule()
            MenuBarFigures(stats: stats, note: model.countedTogetherNote(card.id))
            if model.sessionFiles.loaded, let projects = stats?.projects, !projects.isEmpty {
                MenuBarRule()
                MenuBarProjects(projects: projects)
            }
            MenuBarContinue(model: model, target: card.id)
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
        VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(spaces.enumerated()), id: \.element.id) { index, space in
                if index > 0 { MenuBarRule() }
                VStack(alignment: .leading, spacing: 8) {
                    MenuBarAccountHead(model: model, card: space.card, best: best?.accountId == space.id && spaces.count > 1, showWindow: showWindow)
                    MenuBarLimits(space: space)
                }
            }
            MenuBarRule()
            MenuBarFigures(stats: model.menuBarStats(model.countedIds), note: nil)
            MenuBarContinue(model: model, target: best?.accountId, showAll: showConversations)
        }
    }
}
