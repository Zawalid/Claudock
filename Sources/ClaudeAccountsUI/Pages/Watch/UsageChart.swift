import SwiftUI

/// How the Usage page writes token counts. Numbers are in thousands.
enum UsageFormat {
    /// "840 k", "2.9 M", "4.6 M".
    static func tokens(_ k: Double) -> String {
        func trimmed(_ value: Double, _ digits: Int) -> String {
            let text = String(format: "%.\(digits)f", value)
            return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
        }
        if k >= 1_000_000 {
            var text = String(format: "%.2f", k / 1_000_000)
            if text.hasSuffix("0") { text.removeLast() }
            return text + " B"
        }
        if k >= 1000 { return trimmed(k / 1000, k >= 100_000 ? 0 : 1) + " M" }
        return "\(Int(k.rounded())) k"
    }

    static func tokens(_ k: Int) -> String { tokens(Double(k)) }

    /// The axis labels: "0 k", "500 k", "2 M", "1.2 M".
    static func axis(_ k: Double) -> String {
        guard k >= 1000 else { return "\(Int(k)) k" }
        let millions = (k / 1000 * 10).rounded(.down) / 10
        let text = String(format: "%.1f", millions)
        return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + " M"
    }

    static func percentChange(_ now: Int, _ before: Int) -> Int {
        before == 0 ? 0 : Int((Double(now - before) / Double(before) * 100).rounded())
    }

    static func comparison(_ now: Int, _ before: Int?, label: String) -> String {
        guard let before else { return "No earlier data on this Mac" }
        if before == 0 { return "None in the \(label)" }
        let change = percentChange(now, before)
        return "\(change >= 0 ? "+" : "")\(change)% vs \(label)"
    }
}

/// Stacked bars of tokens per day, one colour per account, with a hover tip, an average line and a pinnable day.
struct UsageChart: View {
    let model: AppModel
    let summary: UsageSummary
    @Binding var pinned: Int?
    @State private var hover: Int?

    private let height: CGFloat = 270
    private let left: CGFloat = 46
    private let right: CGFloat = 4
    private let top: CGFloat = 10
    private let bottom: CGFloat = 26
    private let tipWidth: CGFloat = 190

    /// Oldest first.
    private var list: [UsageDay] { summary.current.sorted { $0.daysAgo > $1.daysAgo } }

    private func niceStep(_ maxValue: Double) -> Double {
        let raw = maxValue / 4
        let magnitude = pow(10, floor(log10(raw)))
        for factor in [1.0, 2, 2.5, 5, 10] where raw <= factor * magnitude { return factor * magnitude }
        return 10 * magnitude
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .topLeading) {
                Canvas { context, size in draw(context, size) }
                    .accessibilityElement()
                    .accessibilityLabel("Tokens per day")
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point): hover = index(at: point.x, width: width)
                        case .ended: hover = nil
                        }
                    }
                    .gesture(
                        SpatialTapGesture().onEnded { value in
                            let day = list[index(at: value.location.x, width: width)].daysAgo
                            pinned = pinned == day ? nil : day
                        }
                    )
                if let hover, list.indices.contains(hover) {
                    tip(for: list[hover], index: hover, width: width)
                        .offset(x: tipX(index: hover, width: width), y: 8)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(height: height)
    }

    private func slot(_ width: CGFloat) -> CGFloat { (width - left - right) / CGFloat(max(list.count, 1)) }

    private func index(at x: CGFloat, width: CGFloat) -> Int {
        let slot = slot(width)
        return max(0, min(list.count - 1, Int(floor((x - left) / slot))))
    }

    private func tipX(index: Int, width: CGFloat) -> CGFloat {
        let center = left + slot(width) * CGFloat(index) + slot(width) / 2
        var x = center + 14
        if x + tipWidth > width { x = center - tipWidth - 14 }
        return max(0, x)
    }

    private func tip(for day: UsageDay, index: Int, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(WatchDates.long(day.date)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tone.text)
            ForEach(summary.ids, id: \.self) { id in
                HStack(spacing: 7) {
                    WatchDot(color: model.tint(id))
                    Text(model.countedLabel(id))
                    Spacer(minLength: 16)
                    Text(UsageFormat.tokens(day.tokensK[id] ?? 0)).fontWeight(.semibold).foregroundStyle(Tone.text).monospacedDigit()
                }
                .font(.system(size: 12.5)).foregroundStyle(Tone.soft)
                .padding(.top, 4)
            }
            HStack {
                Text("Total")
                Spacer(minLength: 16)
                Text(UsageFormat.tokens(day.tokens(summary.ids))).fontWeight(.semibold).foregroundStyle(Tone.text).monospacedDigit()
            }
            .font(.system(size: 12.5)).foregroundStyle(Tone.soft)
            .padding(.top, 6)
            .overlay(alignment: .top) { Rectangle().fill(Tone.line).frame(height: 1) }
            .padding(.top, 6)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: tipWidth)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Tone.thumb))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tone.lineStrong, lineWidth: 1))
    }

    // MARK: Drawing

    private func draw(_ context: GraphicsContext, _ size: CGSize) {
        let list = self.list
        guard !list.isEmpty else { return }
        let n = list.count
        let width = size.width
        let plotWidth = width - left - right
        let plotHeight = height - top - bottom
        let slot = plotWidth / CGFloat(n)
        let barWidth = max(2, min(52, slot * (n > 60 ? 0.66 : 0.72)))
        let peak = Double(max(1, list.map { $0.tokens(summary.ids) }.max() ?? 1))
        let step = niceStep(peak)
        let ceiling = (peak / step).rounded(.up) * step
        func y(_ value: Double) -> CGFloat { top + plotHeight - CGFloat(value / ceiling) * plotHeight }

        let faint = GraphicsContext.Shading.color(Tone.faint)

        // grid and the labels of the vertical axis
        var value = 0.0
        while value <= ceiling + 0.1 {
            var line = Path()
            line.move(to: CGPoint(x: left, y: y(value)))
            line.addLine(to: CGPoint(x: width - right, y: y(value)))
            context.stroke(line, with: .color(Tone.line), lineWidth: 1)
            context.draw(Text(UsageFormat.axis(value)).font(.system(size: 11)).foregroundColor(Tone.faint), at: CGPoint(x: left - 10, y: y(value)), anchor: .trailing)
            value += step
        }

        let dim = hover != nil
        for (i, day) in list.enumerated() {
            let center = left + slot * CGFloat(i) + slot / 2
            let x0 = center - barWidth / 2
            let weekday = WatchDates.weekday(day.date)
            if n <= 31, weekday == 0 || weekday == 6 {
                context.fill(Path(CGRect(x: left + slot * CGFloat(i), y: top, width: slot, height: plotHeight)), with: .color(Tone.hover))
            }
            var layer = context
            layer.opacity = dim && hover != i ? 0.5 : 1
            var accumulated = 0.0
            let segments = summary.ids.filter { (day.tokensK[$0] ?? 0) > 0 }
            for (k, id) in segments.enumerated() {
                let amount = Double(day.tokensK[id] ?? 0)
                let h = CGFloat(amount / ceiling) * plotHeight
                let y1 = y(accumulated + amount)
                accumulated += amount
                var path = Path()
                if k == segments.count - 1 {
                    let r = min(3, barWidth / 2, h)
                    path.move(to: CGPoint(x: x0, y: y1 + h))
                    path.addLine(to: CGPoint(x: x0, y: y1 + r))
                    path.addQuadCurve(to: CGPoint(x: x0 + r, y: y1), control: CGPoint(x: x0, y: y1))
                    path.addLine(to: CGPoint(x: x0 + barWidth - r, y: y1))
                    path.addQuadCurve(to: CGPoint(x: x0 + barWidth, y: y1 + r), control: CGPoint(x: x0 + barWidth, y: y1))
                    path.addLine(to: CGPoint(x: x0 + barWidth, y: y1 + h))
                    path.closeSubpath()
                } else {
                    path.addRect(CGRect(x: x0, y: y1, width: barWidth, height: h))
                }
                layer.fill(path, with: .color(model.tint(id)))
                if n <= 60 { layer.stroke(path, with: .color(Tone.shell), lineWidth: 0.75) }
            }
            let showLabel = n <= 7 ? true : n <= 31 ? (n - 1 - i) % 5 == 0 : WatchDates.day(day.date) == 1
            if showLabel {
                let label = n <= 7 ? "\(WatchDates.weekdayShort[weekday]) \(WatchDates.day(day.date))" : "\(WatchDates.day(day.date)) \(WatchDates.monthShort[WatchDates.month(day.date)])"
                let edge = center + 16 > width
                context.draw(
                    Text(label).font(.system(size: 11)).foregroundColor(Tone.faint),
                    at: CGPoint(x: edge ? width : center, y: height - 6), anchor: edge ? .bottomTrailing : .bottom
                )
            }
        }

        // the average
        let average = Double(list.reduce(0) { $0 + $1.tokens(summary.ids) }) / Double(n)
        var dashed = Path()
        dashed.move(to: CGPoint(x: left, y: y(average)))
        dashed.addLine(to: CGPoint(x: width - right, y: y(average)))
        context.stroke(dashed, with: faint, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

        if let pinned, let i = list.firstIndex(where: { $0.daysAgo == pinned }) {
            let rect = CGRect(x: left + slot * CGFloat(i), y: top - 4, width: slot, height: plotHeight + 4)
            context.stroke(Path(roundedRect: rect, cornerRadius: 4), with: faint, lineWidth: 1.2)
        }
        if let hover {
            let rect = CGRect(x: left + slot * CGFloat(hover), y: top - 4, width: slot, height: plotHeight + 4)
            context.stroke(Path(roundedRect: rect, cornerRadius: 4), with: .color(Tone.soft), lineWidth: 1)
        }
    }
}

/// The box under the chart that opens when a day is pinned.
struct UsagePinBox: View {
    let model: AppModel
    let day: UsageDay
    let summary: UsageSummary
    let conversations: [WorkSession]
    var close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(WatchDates.long(day.date)), \(UsageFormat.tokens(day.tokens(summary.ids))) tokens")
                    .font(.system(size: 14, weight: .semibold))
                HStack(spacing: 16) {
                    ForEach(summary.ids, id: \.self) { id in
                        HStack(spacing: 6) {
                            WatchDot(color: model.tint(id))
                            Text(model.countedLabel(id))
                            Text(UsageFormat.tokens(day.tokensK[id] ?? 0)).fontWeight(.semibold).foregroundStyle(Tone.text).monospacedDigit()
                        }
                    }
                }
                .font(.system(size: 13)).foregroundStyle(Tone.soft)
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 0) {
                if conversations.isEmpty {
                    Text("This app does not list conversations for that day any more. The numbers come from the logs.")
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(conversations.prefix(3)) { session in
                        HStack(spacing: 8) {
                            WatchDot(color: model.tint(session.account))
                            Text(session.title).lineLimit(1)
                        }
                    }
                    if conversations.count > 3 {
                        Text("and \(conversations.count - 3) more").foregroundStyle(Tone.faint)
                    }
                }
            }
            .font(.system(size: 13)).foregroundStyle(Tone.soft)
            .frame(maxWidth: 340, alignment: .leading)
            Button(action: close) {
                Symbol("xmark", size: 12).foregroundStyle(Tone.soft).frame(width: 28, height: 28)
            }
            .buttonStyle(.quiet)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Tone.row))
        .padding(.top, 10)
    }
}
