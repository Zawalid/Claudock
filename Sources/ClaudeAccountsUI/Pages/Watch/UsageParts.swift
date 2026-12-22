import SwiftUI

/// Weekday by hour as a grid of cells, one hue, intensity by opacity.
struct UsageHeat: View {
    let grid: HeatGrid
    @State private var hover: (weekday: Int, hour: Int)?
    @State private var hoverPoint: CGPoint = .zero

    private let order = [1, 2, 3, 4, 5, 6, 0]
    private let labelWidth: CGFloat = 30
    private let gap: CGFloat = 2
    private let cellHeight: CGFloat = 18

    private var gridHeight: CGFloat { 7 * (cellHeight + gap) + 18 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GeometryReader { proxy in
                let width = proxy.size.width
                let cellWidth = (width - labelWidth) / 24
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in draw(context, cellWidth: cellWidth, width: width) }
                        .accessibilityElement()
                        .accessibilityLabel("Activity by weekday and hour")
                    Color.clear
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let point):
                                hoverPoint = point
                                let column = Int(floor((point.x - labelWidth) / cellWidth))
                                let row = Int(floor(point.y / (cellHeight + gap)))
                                if (0..<24).contains(column), (0..<7).contains(row), point.y < CGFloat(row) * (cellHeight + gap) + cellHeight {
                                    hover = (order[row], column)
                                } else {
                                    hover = nil
                                }
                            case .ended: hover = nil
                            }
                        }
                    if let hover, let cell = grid.cell(weekday: hover.weekday, hour: hover.hour) {
                        tip(cell)
                            .offset(x: min(max(0, hoverPoint.x + 12), max(0, width - 200)), y: hoverPoint.y + 14)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: gridHeight)
            HStack(spacing: 4) {
                Text("Less")
                ForEach([0.1, 0.3, 0.5, 0.7, 0.9], id: \.self) { opacity in
                    RoundedRectangle(cornerRadius: 2).fill(Tone.text.opacity(opacity)).frame(width: 14, height: 10)
                }
                Text("More")
            }
            .font(.system(size: 12))
            .foregroundStyle(Tone.faint)
            .padding(.top, 10)
            Text("Weekdays peak from \(String(format: "%02d", grid.peakHour)):00 to \(String(format: "%02d", grid.peakHour + 2)):00. A weekend day is about \(grid.weekendPercent)% of a weekday.")
                .font(.system(size: 12.5))
                .foregroundStyle(Tone.soft)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        }
    }

    private func draw(_ context: GraphicsContext, cellWidth: CGFloat, width: CGFloat) {
        guard grid.maxValue > 0 else { return }
        for (row, weekday) in order.enumerated() {
            let y = CGFloat(row) * (cellHeight + gap)
            context.draw(
                Text(WatchDates.weekdayShort[weekday]).font(.system(size: 11)).foregroundColor(Tone.faint),
                at: CGPoint(x: 0, y: y + cellHeight / 2), anchor: .leading
            )
            for hour in 0..<24 {
                guard let cell = grid.cell(weekday: weekday, hour: hour) else { continue }
                let opacity = 0.06 + 0.86 * pow(cell.value / grid.maxValue, 0.85)
                let rect = CGRect(x: labelWidth + CGFloat(hour) * cellWidth, y: y, width: cellWidth - gap, height: cellHeight)
                let path = Path(roundedRect: rect, cornerRadius: 3)
                context.fill(path, with: .color(Tone.text.opacity(opacity)))
                if let hover, hover.weekday == weekday, hover.hour == hour {
                    context.stroke(path, with: .color(Tone.text), lineWidth: 1.2)
                }
            }
        }
        for hour in [0, 6, 12, 18, 23] {
            let x = labelWidth + CGFloat(hour) * cellWidth + (cellWidth - gap) / 2
            let anchor: UnitPoint = hour == 0 ? .bottomLeading : hour == 23 ? .bottomTrailing : .bottom
            let point = CGPoint(x: hour == 0 ? labelWidth : hour == 23 ? labelWidth + 24 * cellWidth - gap : x, y: gridHeight - 3)
            context.draw(Text(String(format: "%02d", hour)).font(.system(size: 11)).foregroundColor(Tone.faint), at: point, anchor: anchor)
        }
    }

    private func tip(_ cell: HeatCell) -> some View {
        let share = grid.sum > 0 ? cell.value / grid.sum * grid.perWeekK : 0
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(WatchDates.weekdayLong[cell.weekday]), \(String(format: "%02d", cell.hour)):00 to \(String(format: "%02d", (cell.hour + 1) % 24)):00")
                .font(.system(size: 13, weight: .semibold))
            HStack {
                Text("About")
                Spacer(minLength: 16)
                Text("\(UsageFormat.tokens(share)) tokens a week").fontWeight(.semibold).foregroundStyle(Tone.text)
            }
            .font(.system(size: 12.5)).foregroundStyle(Tone.soft)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 200, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Tone.thumb))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tone.lineStrong, lineWidth: 1))
    }
}

/// Share of tokens per model.
struct UsageModels: View {
    let models: [ModelUse]
    var openLimits: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(models) { use in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(use.name).font(.system(size: 13.5, weight: .semibold))
                        Spacer(minLength: 0)
                        Text("\(use.percent)%").font(.system(size: 13.5, weight: .semibold)).monospacedDigit()
                        Text(UsageFormat.tokens(use.tokensK))
                            .font(.system(size: 12.5)).foregroundStyle(Tone.faint).monospacedDigit()
                            .frame(minWidth: 54, alignment: .trailing)
                    }
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Tone.tile)
                            Capsule().fill(Tone.soft).frame(width: proxy.size.width * CGFloat(use.percent) / 100)
                        }
                    }
                    .frame(height: 8)
                }
                .padding(.bottom, 15)
            }
            if let top = models.max(by: { $0.tokensK < $1.tokensK }) {
                Text(note(top))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Tone.faint)
                    .environment(\.openURL, OpenURLAction { _ in
                        openLimits()
                        return .handled
                    })
            }
        }
    }

    private func note(_ top: ModelUse) -> AttributedString {
        var text = AttributedString("\(top.name.split(separator: " ").first.map(String.init) ?? top.name) carries most of it. ")
        var link = AttributedString("See the Opus week")
        link.link = URL(string: "claude-accounts://limits")
        link.foregroundColor = Tone.soft
        link.font = .system(size: 12.5, weight: .semibold)
        text.append(link)
        return text
    }
}

/// The top projects by tokens, as plain rows: the name over a bar, the conversations and accounts beneath.
struct UsageProjects: View {
    let model: AppModel
    let projects: [ProjectUse]

    var body: some View {
        if projects.isEmpty {
            Text("No conversations in this period for the chosen accounts.")
                .font(.system(size: 13.5)).foregroundStyle(Tone.soft).padding(.vertical, 18)
        } else {
            let peak = max(projects.first?.tokensK ?? 1, 1)
            VStack(spacing: 0) {
                ForEach(projects) { project in
                    Button { model.selection = .project(project.name) } label: {
                        ProjectUseRow(model: model, project: project, peak: peak)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct ProjectUseRow: View {
    let model: AppModel
    let project: ProjectUse
    let peak: Int
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(project.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 8)
                Text(UsageFormat.tokens(project.tokensK)).font(.system(size: 13.5).monospacedDigit())
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Tone.tile)
                    Capsule().fill(Tone.soft).frame(width: max(3, proxy.size.width * CGFloat(project.tokensK) / CGFloat(peak)))
                }
            }
            .frame(height: 4)
            HStack(spacing: 10) {
                Text(Words.plural(project.chats, "conversation")).font(.system(size: 12.5)).foregroundStyle(Tone.faint)
                Spacer(minLength: 8)
                AccountDots(model: model, ids: project.accounts, ring: hovering ? Tone.hover : Tone.shell, named: false)
            }
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Tone.hover : Color.clear))
        .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1).padding(.horizontal, 8) }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}
