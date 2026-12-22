import SwiftUI
import ClaudeAccountsCore

// The pages of the panel. They stand on glass, so they use the system's label colours and no fills of their own.
// Colour means one thing here: a limit is close (orange) or reached (red).

private func level(_ percent: Int) -> Color {
    percent >= 90 ? .red : percent >= 80 ? .orange : .primary
}

/// One limit: its name, the number, when it starts over, and a thin bar.
private struct MenuBarLimit: View {
    var name: String
    var percent: Int?
    var note: String = ""
    var showsBar = true

    var body: some View {
        VStack(spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(name).font(.system(size: 12))
                Spacer(minLength: 8)
                if !note.isEmpty { Text(note).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                Text(percent.map { "\($0)%" } ?? "No reading")
                    .font(.system(size: 12, weight: percent == nil ? .regular : .semibold).monospacedDigit())
                    .foregroundStyle(percent.map(level) ?? .secondary)
            }
            if showsBar {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.primary.opacity(0.12))
                        if let percent, percent > 0 {
                            Capsule().fill(level(percent).opacity(percent >= 80 ? 1 : 0.75))
                                .frame(width: max(4, geometry.size.width * CGFloat(min(percent, 100)) / 100))
                        }
                    }
                }
                .frame(height: 4)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// "resets in about 3 h" as it stands in a row.
private func note(_ meter: AppModel.PlanMeter) -> String { meter.percent == nil ? "" : meter.note }

/// The name of an account, its plan, and the button that opens it.
private struct MenuBarAccountHead: View {
    let model: AppModel
    let card: AppModel.PlanCard
    var size: CGFloat = 13

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(card.account.label).font(.system(size: size, weight: .semibold)).lineLimit(1)
            if let plan = card.plan { Text(plan).font(.system(size: 11)).foregroundStyle(.secondary) }
            if card.isOpen { Text("Open").font(.system(size: 11)).foregroundStyle(.tertiary) }
            Spacer(minLength: 8)
            // Before the first setup no account can be opened from here; the page says so once instead.
            if !model.legacyImportPending {
                Button(card.action) { model.open(accountId: card.id) }
                    .buttonStyle(MenuBarPillStyle())
                    .disabled(card.disabledReason != nil)
                    .reason(card.disabledReason)
                    .accessibilityLabel("\(card.action) \(card.account.label)")
            }
        }
    }
}

private struct MenuBarSetupNote: View {
    let showWindow: () -> Void

    var body: some View {
        Button(action: showWindow) {
            Text("Finish setup in \(Brand.productName) to open accounts from here")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .underline()
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.plain)
    }
}

/// A conversation as a menu item: the whole row resumes it.
private struct MenuBarConversation: View {
    let title: String
    let detail: String
    let help: String
    let run: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: run) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12)).lineLimit(1)
                    Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                Image(systemName: "arrow.uturn.forward").font(.system(size: 10)).foregroundStyle(.secondary).opacity(hovered ? 1 : 0)
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.primary.opacity(hovered ? 0.1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityHint(help)
        .padding(.horizontal, -6)
    }
}

private struct MenuBarSectionTitle: View {
    var title: String

    var body: some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
    }
}

// MARK: - One account

struct MenuBarAccountPage: View {
    let model: AppModel
    let space: AppModel.MenuBarSpace
    let showWindow: () -> Void

    private var card: AppModel.PlanCard { space.card }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MenuBarAccountHead(model: model, card: card, size: 14)
            if model.legacyImportPending { MenuBarSetupNote(showWindow: showWindow) }
            if space.isEmpty {
                Text("No reading yet. Claude records its limits while it is open, so open \(card.account.label) once.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                verdict
                Divider()
                if let five = card.meters.first {
                    MenuBarLimit(name: "5-hour limit", percent: five.percent, note: note(five), showsBar: space.chart == nil)
                }
                if let chart = space.chart { MenuBarWindowChart(chart: chart) }
                if let week = space.week {
                    MenuBarLimit(name: "Week", percent: week.percent, note: card.meters.count > 1 ? note(card.meters[1]) : "")
                    if !week.days.isEmpty { MenuBarWeek(days: week.days) }
                }
                if card.meters.count > 2 { MenuBarLimit(name: "Opus week", percent: card.meters[2].percent) }
                conversations
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(card.footnote).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if card.waiting > 0 { Text("\(card.waiting) waiting") }
                }
                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
        }
    }

    private var verdict: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(space.verdict.headline)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(space.verdict.bad ? Color.red : .primary)
            if !space.verdict.detail.isEmpty {
                Text(space.verdict.detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var conversations: some View {
        let sessions = Array(model.menuBarRecent.prefix(2))
        if !sessions.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                MenuBarSectionTitle(title: "Continue in \(card.account.label)")
                ForEach(sessions) { session in
                    MenuBarConversation(
                        title: session.title,
                        detail: [session.project.isEmpty ? "No project" : session.project, Words.ago(minutes: session.minutesAgo)].joined(separator: ", "),
                        help: "Resume in \(card.account.label)"
                    ) { model.resumeFromMenuBar(session, preferred: card.id) }
                }
            }
        }
    }
}

/// The 5 hour window as one line: what was used since it started, and where this pace goes.
private struct MenuBarWindowChart: View {
    let chart: AppModel.WindowChart

    var body: some View {
        VStack(spacing: 3) {
            Canvas { context, size in
                let inset: CGFloat = 4
                func point(_ p: AppModel.WindowChart.Point) -> CGPoint {
                    CGPoint(x: inset + p.x * (size.width - inset * 2), y: size.height - 1 - min(p.percent, 100) / 100 * (size.height - inset - 1))
                }
                let points = chart.points.map(point)
                guard let first = points.first, let last = points.last else { return }

                var frame = Path()
                frame.move(to: CGPoint(x: 0, y: inset))
                frame.addLine(to: CGPoint(x: size.width, y: inset))
                context.stroke(frame, with: .color(.primary.opacity(0.25)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                var base = Path()
                base.move(to: CGPoint(x: 0, y: size.height - 0.5))
                base.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
                context.stroke(base, with: .color(.primary.opacity(0.18)), lineWidth: 1)

                var line = Path()
                line.move(to: first)
                points.dropFirst().forEach { line.addLine(to: $0) }
                var area = line
                area.addLine(to: CGPoint(x: last.x, y: size.height))
                area.addLine(to: CGPoint(x: first.x, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .color(.primary.opacity(0.08)))
                context.stroke(line, with: .color(.primary.opacity(0.85)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))

                if let projection = chart.projection {
                    var ahead = Path()
                    ahead.move(to: last)
                    ahead.addLine(to: point(projection))
                    context.stroke(ahead, with: .color(chart.fills ? .red : .primary.opacity(0.4)),
                                   style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [2, 3]))
                }
                context.fill(Path(ellipseIn: CGRect(x: last.x - 3, y: last.y - 3, width: 6, height: 6)), with: .color(.primary))
            }
            .frame(height: 52)
            .accessibilityLabel("\(chart.percent) percent of the 5 hour limit used")
            HStack {
                Text(AppModel.clock(chart.startsAt, now: chart.startsAt))
                Spacer()
                Text(AppModel.clock(chart.endsAt, now: chart.endsAt))
            }
            .font(.system(size: 10).monospacedDigit()).foregroundStyle(.tertiary)
        }
    }
}

/// Seven days of the week's limit, one thin column each.
private struct MenuBarWeek: View {
    let days: [AppModel.WeekStrip.Day]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(days) { day in
                VStack(spacing: 3) {
                    GeometryReader { geometry in
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(.primary.opacity(day.fill == nil ? 0.08 : 0.6))
                                .frame(height: max(2, geometry.size.height * (day.fill ?? 0)))
                        }
                    }
                    .frame(height: 26)
                    Text(day.name.prefix(1))
                        .font(.system(size: 9.5, weight: day.isToday ? .bold : .regular))
                        .foregroundStyle(day.isToday ? .primary : .tertiary)
                }
                .help(day.used.map { "\(day.name): \(Int($0.rounded()))% of the week" } ?? "\(day.name): still ahead")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(day.used.map { "\(day.name), \(Int($0.rounded())) percent of the week" } ?? "\(day.name), still ahead")
            }
        }
    }
}

// MARK: - All accounts

struct MenuBarOverviewPage: View {
    let model: AppModel
    let spaces: [AppModel.MenuBarSpace]
    let showWindow: () -> Void
    let showConversations: () -> Void

    var body: some View {
        let best = model.planBest(spaces.map(\.card))
        VStack(alignment: .leading, spacing: 12) {
            if model.legacyImportPending {
                MenuBarSetupNote(showWindow: showWindow)
            }
            ForEach(Array(spaces.enumerated()), id: \.element.id) { index, space in
                if index > 0 { Divider() }
                account(space, isBest: best?.accountId == space.id && spaces.count > 1)
            }
            recent(best)
        }
    }

    private func account(_ space: AppModel.MenuBarSpace, isBest: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            MenuBarAccountHead(model: model, card: space.card)
            if isBest { Text("Most room right now").font(.system(size: 11)).foregroundStyle(.secondary) }
            if space.isEmpty {
                Text("No reading yet").font(.system(size: 11.5)).foregroundStyle(.secondary)
            } else {
                ForEach(Array(space.card.meters.prefix(2).enumerated()), id: \.offset) { index, meter in
                    MenuBarLimit(name: index == 0 ? "5-hour limit" : "Week", percent: meter.percent, note: note(meter))
                }
            }
        }
    }

    @ViewBuilder private func recent(_ best: AppModel.PlanBest?) -> some View {
        let sessions = Array(model.menuBarRecent.prefix(2))
        if !sessions.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    MenuBarSectionTitle(title: best.map { "Continue in \($0.label)" } ?? "Recent conversations")
                    Spacer(minLength: 8)
                    Button("All", action: showConversations)
                        .buttonStyle(.plain)
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .accessibilityLabel("All conversations")
                }
                ForEach(sessions) { session in
                    let target = best?.accountId ?? session.account
                    MenuBarConversation(
                        title: session.title,
                        detail: [session.project.isEmpty ? "No project" : session.project, Words.ago(minutes: session.minutesAgo)].joined(separator: ", "),
                        help: "Resume in \(model.accountLabel(target))"
                    ) { model.resumeFromMenuBar(session, preferred: target) }
                }
            }
        }
    }
}
