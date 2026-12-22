import SwiftUI
import ClaudeAccountsCore

/// Text that stands on an account's colour.
private let onAccount = Color(dark: Shade(hex: 0x14110F), light: Shade(hex: 0xFFFFFF))

/// The account's letter on its colour.
struct MenuBarBadge: View {
    let account: AccountCopy
    var size: CGFloat = 30

    var body: some View {
        let badge = account.badge.trimmingCharacters(in: .whitespaces)
        Text(String((badge.isEmpty ? account.label : badge).prefix(1)).uppercased())
            .font(.system(size: size * 0.47, weight: .bold, design: .rounded))
            .foregroundStyle(onAccount)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(AccountColor.resolve(for: account).color))
            .accessibilityHidden(true)
    }
}

/// A page of the panel: it fills the height, and scrolls when it has more than that.
private struct MenuBarPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { content }
                    .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 10)
                    .frame(width: geometry.size.width, alignment: .topLeading)
                    .frame(minHeight: geometry.size.height, alignment: .top)
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct MenuBarTitle: View {
    var title: String
    var detail = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 8)
            Text(detail).font(.system(size: 11.5)).foregroundStyle(Tone.soft)
        }
        .padding(.top, 18).padding(.bottom, 8)
    }
}

private struct MenuBarVerdict: View {
    var verdict: AppModel.Verdict
    var size: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verdict.headline)
                .font(.system(size: size, weight: .semibold, design: .rounded))
                .foregroundStyle(verdict.bad ? Tone.danger : Tone.text)
                .fixedSize(horizontal: false, vertical: true)
            if !verdict.detail.isEmpty {
                Text(verdict.detail).font(.system(size: 13)).foregroundStyle(Tone.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// "Open" or "Show" for an account, with the reason when it cannot be pressed.
private struct MenuBarOpenButton: View {
    let model: AppModel
    let card: AppModel.PlanCard
    var raised: Bool

    var body: some View {
        Group {
            if raised {
                button.buttonStyle(.keySmall)
            } else {
                button.buttonStyle(.lineSmall)
            }
        }
        .disabled(card.disabledReason != nil)
        .reason(card.disabledReason)
    }

    private var button: some View {
        Button(card.action) { model.open(accountId: card.id) }
            .accessibilityLabel("\(card.action) \(card.account.label)")
    }
}

private struct MenuBarConversation: View {
    let title: String
    let detail: String
    let action: String
    let run: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13)).lineLimit(1)
                Text(detail).font(.system(size: 11)).foregroundStyle(Tone.faint).lineLimit(1)
            }
            Spacer(minLength: 6)
            Button(action, action: run)
                .buttonStyle(.lineSmall)
                .fixedSize()
                .accessibilityLabel("\(action): \(title)")
        }
        .padding(.vertical, 7)
    }
}

// MARK: - One account

struct MenuBarAccountPage: View {
    let model: AppModel
    let space: AppModel.MenuBarSpace

    private var card: AppModel.PlanCard { space.card }
    private var tint: Color { model.tint(card.id) }

    var body: some View {
        MenuBarPage {
            head
            if space.isEmpty {
                empty
            } else {
                MenuBarVerdict(verdict: space.verdict).padding(.top, 18)
                window
                week
                opus
                conversations
                Spacer(minLength: 8)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(card.footnote).foregroundStyle(Tone.faint).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if card.waiting > 0 { Text("\(card.waiting) waiting").foregroundStyle(Tone.warn) }
                }
                .font(.system(size: 11))
                .padding(.top, 6)
            }
        }
    }

    private var head: some View {
        HStack(spacing: 10) {
            MenuBarBadge(account: card.account)
            VStack(alignment: .leading, spacing: 1) {
                Text(card.account.label).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(([card.plan.map { "\($0) plan" }, card.isOpen ? "open" : "closed"].compactMap { $0 }).joined(separator: ", "))
                    .font(.system(size: 11.5)).foregroundStyle(Tone.soft)
            }
            Spacer(minLength: 8)
            MenuBarOpenButton(model: model, card: card, raised: !card.isOpen)
        }
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Text("No reading yet").font(.system(size: 20, weight: .semibold, design: .rounded))
            Text("Claude records its limits while it is open. Open \(card.account.label) once and they show here.")
                .font(.system(size: 13)).foregroundStyle(Tone.soft)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var window: some View {
        if let chart = space.chart {
            MenuBarWindowChart(chart: chart, tint: tint).padding(.top, 12)
        } else if let meter = card.meters.first, let percent = meter.percent {
            VStack(alignment: .leading, spacing: 5) {
                PlanBar(percent: percent, tint: tint, height: 8)
                Text("\(percent)% of 5 hours used").font(.system(size: 11)).foregroundStyle(Tone.faint)
            }
            .padding(.top, 14)
        }
    }

    @ViewBuilder private var week: some View {
        if let week = space.week {
            MenuBarTitle(title: "This week", detail: "\(week.percent)% used, \(week.left)")
            if week.days.isEmpty {
                PlanBar(percent: week.percent, tint: tint, height: 8)
            } else {
                MenuBarWeek(days: week.days, tint: tint)
            }
        }
    }

    @ViewBuilder private var opus: some View {
        if card.meters.count > 2, let percent = card.meters[2].percent {
            MenuBarTitle(title: "Opus this week", detail: "\(percent)% used")
            PlanBar(percent: percent, tint: tint)
        }
    }

    @ViewBuilder private var conversations: some View {
        let sessions = Array(model.menuBarRecent.prefix(2))
        if !sessions.isEmpty {
            MenuBarTitle(title: "Continue here")
            ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
                if index > 0 { Rectangle().fill(Tone.line).frame(height: 1) }
                MenuBarConversation(
                    title: session.title,
                    detail: [session.project.isEmpty ? "No project" : session.project, Words.ago(minutes: session.minutesAgo)].joined(separator: ", "),
                    action: "Resume"
                ) { model.resumeFromMenuBar(session, preferred: card.id) }
            }
        }
    }
}

/// The 5 hour window: what was used since it started, and where this pace goes.
private struct MenuBarWindowChart: View {
    let chart: AppModel.WindowChart
    let tint: Color

    var body: some View {
        VStack(spacing: 4) {
            Canvas { context, size in
                let inset: CGFloat = 5
                func point(_ p: AppModel.WindowChart.Point) -> CGPoint {
                    CGPoint(x: p.x * size.width, y: size.height - min(p.percent, 100) / 100 * (size.height - inset))
                }
                let points = chart.points.map(point)
                guard let first = points.first, let last = points.last else { return }
                var line = Path()
                line.move(to: first)
                points.dropFirst().forEach { line.addLine(to: $0) }

                var limit = Path()
                limit.move(to: CGPoint(x: 0, y: inset))
                limit.addLine(to: CGPoint(x: size.width, y: inset))
                context.stroke(limit, with: .color(Tone.faint), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))

                var area = line
                area.addLine(to: CGPoint(x: last.x, y: size.height))
                area.addLine(to: CGPoint(x: first.x, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .color(tint.opacity(0.24)))
                context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))

                if let projection = chart.projection {
                    let end = point(projection)
                    var ahead = Path()
                    ahead.move(to: last)
                    ahead.addLine(to: end)
                    let color = chart.fills ? Tone.danger : tint
                    context.stroke(ahead, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 4]))
                    if chart.fills {
                        context.fill(Path(CGRect(x: end.x, y: 0, width: size.width - end.x, height: size.height)), with: .color(Tone.danger.opacity(0.12)))
                        context.fill(Path(ellipseIn: CGRect(x: end.x - 4, y: end.y - 4, width: 8, height: 8)), with: .color(Tone.danger))
                    }
                }

                var now = Path()
                now.move(to: CGPoint(x: last.x, y: 0))
                now.addLine(to: CGPoint(x: last.x, y: size.height))
                context.stroke(now, with: .color(Tone.lineStrong), lineWidth: 1)
                let dot = CGRect(x: last.x - 4.5, y: last.y - 4.5, width: 9, height: 9)
                context.fill(Path(ellipseIn: dot), with: .color(tint))
                context.stroke(Path(ellipseIn: dot), with: .color(Tone.shell), lineWidth: 2)
            }
            .frame(height: 92)
            .background(Tone.tile)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityLabel("\(chart.percent) percent of the 5 hour limit used")
            HStack {
                Text("Started \(clock(chart.startsAt))")
                Spacer()
                Text("\(chart.percent)% used")
                Spacer()
                Text("Resets \(clock(chart.endsAt))")
            }
            .font(.system(size: 11)).foregroundStyle(Tone.faint)
        }
    }

    private func clock(_ date: Date) -> String { AppModel.clock(date, now: date) }
}

/// Seven days of the week's limit: what each one used, today ringed, the days ahead left open.
private struct MenuBarWeek: View {
    let days: [AppModel.WeekStrip.Day]
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            ForEach(days) { day in
                VStack(spacing: 4) {
                    cell(day)
                    Text(day.name).font(.system(size: 10.5)).foregroundStyle(Tone.faint)
                }
                .help(day.used.map { "\(day.name): \(Int($0.rounded()))% of the week" } ?? "\(day.name): still ahead")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(day.used.map { "\(day.name), \(Int($0.rounded())) percent of the week" } ?? "\(day.name), still ahead")
            }
        }
    }

    @ViewBuilder private func cell(_ day: AppModel.WeekStrip.Day) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        if let fill = day.fill {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Rectangle().fill(tint).frame(height: fill > 0 ? max(3, geometry.size.height * fill) : 0)
                }
            }
            .frame(height: 46)
            .background(Tone.tile)
            .clipShape(shape)
            .overlay { if day.isToday { shape.strokeBorder(tint, lineWidth: 1.5) } }
        } else {
            shape.strokeBorder(Tone.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(height: 46)
        }
    }
}

// MARK: - All accounts

struct MenuBarOverviewPage: View {
    let model: AppModel
    let spaces: [AppModel.MenuBarSpace]
    let showConversations: () -> Void

    var body: some View {
        let lanes = model.relay(spaces)
        let best = model.planBest(spaces.map(\.card))
        MenuBarPage {
            MenuBarVerdict(verdict: model.relayVerdict(spaces))
            VStack(spacing: 10) {
                ForEach(lanes) { lane in
                    HStack(spacing: 10) {
                        MenuBarBadge(account: lane.card.account, size: 26)
                        MenuBarLane(lane: lane, tint: model.tint(lane.id))
                    }
                }
            }
            .padding(.top, 16)
            hours
            table(lanes)
            if spaces.count < 3 { recent(best) }
            Spacer(minLength: 8)
            Text("Times are estimates from the last readings.").font(.system(size: 11)).foregroundStyle(Tone.faint).padding(.top, 6)
        }
    }

    /// The time without the day, also past midnight: the axis runs on from now.
    private func timeOfDay(_ date: Date) -> String { AppModel.clock(date, now: date) }

    private var hours: some View {
        let now = model.now()
        return HStack {
            ForEach(0..<5) { index in
                if index > 0 { Spacer(minLength: 0) }
                Text(index == 0 ? "Now" : timeOfDay(now.addingTimeInterval(Double(index) * AppModel.relayHours / 4 * 3600)))
            }
        }
        .font(.system(size: 11)).foregroundStyle(Tone.faint)
        .padding(.leading, 36).padding(.top, 4)
        .accessibilityHidden(true)
    }

    private func table(_ lanes: [AppModel.RelayLane]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer()
                Text("5 hours").frame(width: 52, alignment: .trailing)
                Text("Week").frame(width: 46, alignment: .trailing)
                Color.clear.frame(width: 58, height: 1)
            }
            .font(.system(size: 11)).foregroundStyle(Tone.faint)
            .padding(.bottom, 4)
            ForEach(lanes) { lane in
                Rectangle().fill(Tone.line).frame(height: 1)
                HStack(spacing: 8) {
                    Text(lane.card.account.label).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    number(lane.five, warnAt: 80).frame(width: 52, alignment: .trailing)
                    number(lane.week, warnAt: 90).frame(width: 46, alignment: .trailing)
                    MenuBarOpenButton(model: model, card: lane.card, raised: false).frame(width: 58, alignment: .trailing)
                }
                .padding(.vertical, 7)
            }
        }
        .padding(.top, 18)
    }

    private func number(_ value: Int?, warnAt: Int) -> some View {
        Text(value.map { "\($0)%" } ?? "?")
            .font(.system(size: 13, weight: (value ?? 0) >= warnAt ? .semibold : .regular).monospacedDigit())
            .foregroundStyle((value ?? 0) >= warnAt ? Tone.danger : Tone.text)
    }

    @ViewBuilder private func recent(_ best: AppModel.PlanBest?) -> some View {
        let sessions = Array(model.menuBarRecent.prefix(2))
        if !sessions.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                Text("Pick up where you left off").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Button("All conversations", action: showConversations).buttonStyle(.quietSmall)
            }
            .padding(.top, 14).padding(.bottom, 4)
            ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
                if index > 0 { Rectangle().fill(Tone.line).frame(height: 1) }
                let target = best?.accountId ?? session.account
                MenuBarConversation(
                    title: session.title,
                    detail: [session.project.isEmpty ? "No project" : session.project, Words.ago(minutes: session.minutesAgo), "from \(model.accountLabel(session.account))"].joined(separator: ", "),
                    action: "Resume in \(model.accountLabel(target))"
                ) { model.resumeFromMenuBar(session, preferred: target) }
            }
        }
    }
}

/// One account's next hours: its colour while it can work, hatched while it cannot.
private struct MenuBarLane: View {
    let lane: AppModel.RelayLane
    let tint: Color

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                ForEach(lane.segments) { segment in
                    let width = max(0, (segment.to - segment.from) * geometry.size.width)
                    ZStack(alignment: .leading) {
                        if segment.kind == .blocked {
                            Hatching().stroke(Tone.lineStrong, lineWidth: 1.5)
                        } else {
                            Rectangle().fill(tint.opacity(segment.kind == .nearlyFull ? 0.42 : 1))
                        }
                        // A label shows only where its stretch is wide enough to hold it.
                        if width >= CGFloat(segment.label.count) * 6.5 + 10 {
                            Text(segment.label)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(segment.kind == .free ? onAccount : segment.kind == .nearlyFull ? Tone.text : Tone.soft)
                                .padding(.leading, 8)
                        }
                    }
                    .frame(width: width, height: 26)
                    .clipped()
                    .offset(x: segment.from * geometry.size.width)
                }
            }
        }
        .frame(height: 26)
        .background(Tone.tile)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(lane.card.account.label), \(lane.segments.map { $0.label.isEmpty ? ($0.kind == .blocked ? "out" : "free") : $0.label }.joined(separator: ", then "))")
    }
}

/// Diagonal lines across a rectangle.
private struct Hatching: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        var x = -rect.height
        while x < rect.width {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += 7
        }
        return path
    }
}
