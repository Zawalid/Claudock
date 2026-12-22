import SwiftUI
import ClaudeAccountsCore

// The pieces the panel's pages are made of. Colour carries meaning: an account has its own, a project has its own, a
// limit turns orange when close and red when reached, and clay marks what a press does.

/// The panel's colours, as plain colours: the system's label styles would blend into whatever is behind the glass.
enum MenuBarInk {
    static let text = dynamic(light: .black, dark: .white)
    static let dim = text.opacity(0.6)
    static let faint = text.opacity(0.45)
    static let rule = text.opacity(0.12)
    static let track = text.opacity(0.11)
    static let card = text.opacity(0.06)
    static let dock = dynamic(light: NSColor(white: 0, alpha: 0.05), dark: NSColor(white: 0, alpha: 0.18))
    /// Laid over the window's material, so that only a little of what is behind comes through.
    static let glass = dynamic(light: NSColor(white: 0.97, alpha: 0.78), dark: NSColor(srgbRed: 39 / 255, green: 39 / 255, blue: 43 / 255, alpha: 0.78))
    static let red = Color(.sRGB, red: 1, green: 69 / 255, blue: 58 / 255)
    static let green = Color(.sRGB, red: 48 / 255, green: 209 / 255, blue: 88 / 255)

    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
}

/// A project's colour in the panel: bright enough to tell apart on glass, and the same in every section.
enum MenuBarHue {
    private static let palette: [UInt32] = [0x2EC4B6, 0xF2B84B, 0xEC6FA9, 0x55B6F2, 0xA78BFA, 0xA8CC5A, 0xFF7A6B, 0xD483E0]

    /// One colour for each name, in the order given: two names that would share one do not.
    static func map(_ names: [String]) -> [String: Color] {
        var taken = Set<Int>()
        var result: [String: Color] = [:]
        for name in names where !name.isEmpty && result[name] == nil {
            var index = ProjectHue.hash(name) % palette.count
            if taken.count < palette.count {
                while taken.contains(index) { index = (index + 1) % palette.count }
            }
            taken.insert(index)
            result[name] = Color(hex: palette[index])
        }
        return result
    }
}

struct MenuBarRule: View {
    var body: some View {
        Rectangle().fill(MenuBarInk.rule).frame(height: 0.5)
    }
}

extension View {
    /// A section's own surface.
    func menuBarCard(horizontal: CGFloat = 11, vertical: CGFloat = 10) -> some View {
        padding(.horizontal, horizontal).padding(.vertical, vertical)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MenuBarInk.card))
    }
}

struct MenuBarSectionTitle: View {
    var title: String
    var detail: String = ""
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 12.5, weight: .bold))
            Spacer(minLength: 8)
            if let action {
                Button(detail, action: action).buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(MenuBarInk.dim)
            } else {
                Text(detail).font(.system(size: 11)).foregroundStyle(MenuBarInk.dim)
            }
        }
        .padding(.horizontal, 2)
        .padding(.top, 2)
    }
}

// MARK: - Buttons

struct MenuBarButtonStyle: ButtonStyle {
    enum Look { case plain, action, danger, warning }

    var look: Look = .plain

    func makeBody(configuration: Configuration) -> some View {
        Inner(configuration: configuration, look: look)
    }

    private struct Inner: View {
        let configuration: ButtonStyleConfiguration
        let look: Look
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(look == .action || look == .danger ? Color.white : look == .warning ? MenuBarInk.red : MenuBarInk.text)
                .padding(.horizontal, 9)
                .frame(minWidth: 28, minHeight: 28, maxHeight: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill))
                .opacity(enabled ? configuration.isPressed ? 0.75 : 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }

        private var fill: Color {
            switch look {
            case .action: Tone.accent.opacity(hovered && enabled ? 0.88 : 1)
            case .danger: MenuBarInk.red
            case .plain, .warning: MenuBarInk.text.opacity(hovered && enabled ? 0.16 : 0.09)
            }
        }
    }
}

// MARK: - Limits

private func level(_ percent: Int, or color: Color) -> Color {
    percent >= 90 ? MenuBarInk.red : percent >= 80 ? .orange : color
}

/// One limit: its name and number, a bar with a mark where an even pace would be, and what that means.
private struct MenuBarLimit: View {
    var name: String
    var percent: Int?
    var color: Color
    var pace: AppModel.Pace?
    var leading: String = ""
    var trailing: String = ""

    var body: some View {
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(name).font(.system(size: 12))
                Spacer(minLength: 8)
                if let percent {
                    Text("\(percent)%").font(.system(size: 19, weight: .bold).monospacedDigit())
                        .foregroundStyle(level(percent, or: MenuBarInk.text))
                } else {
                    Text("No reading").font(.system(size: 12)).foregroundStyle(MenuBarInk.dim)
                }
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(MenuBarInk.track)
                    if let percent, percent > 0 {
                        Capsule().fill(level(percent, or: color))
                            .frame(width: max(7, geometry.size.width * CGFloat(min(percent, 100)) / 100))
                    }
                    if let pace {
                        RoundedRectangle(cornerRadius: 1).fill(pace.reserve >= -3 ? MenuBarInk.green : .orange)
                            .frame(width: 2, height: 11)
                            .offset(x: (geometry.size.width - 2) * pace.expected / 100)
                    }
                }
                // The mark is taller than the bar and reaches out of it evenly.
                .frame(height: 7)
            }
            .frame(height: 7)
            .padding(.vertical, 1)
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
struct MenuBarLimitsCard: View {
    let space: AppModel.MenuBarSpace

    private var card: AppModel.PlanCard { space.card }

    var body: some View {
        let color = AccountColor.resolve(for: card.account).color
        VStack(alignment: .leading, spacing: 9) {
            if let alert = card.alert {
                Text(alert).font(.system(size: 12, weight: .semibold)).foregroundStyle(MenuBarInk.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if space.isEmpty {
                Text("No reading yet. Claude records its limits while it is open, so open \(card.account.label) once.")
                    .font(.system(size: 12)).foregroundStyle(MenuBarInk.dim)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if let five = card.meters.first {
                    MenuBarLimit(name: "5-hour limit", percent: five.percent, color: color, pace: space.fivePace,
                                 leading: space.fivePace?.words ?? left(five), trailing: five.percent == nil ? "" : five.note)
                }
                if card.meters.count > 1 {
                    let week = card.meters[1]
                    MenuBarLimit(name: "Week", percent: week.percent, color: color, pace: space.weekPace,
                                 leading: space.weekPace?.words ?? left(week),
                                 trailing: week.endsAt != nil ? week.note : space.stale ? "" : space.read ?? "")
                }
                if card.meters.count > 2 {
                    MenuBarLimit(name: "Opus week", percent: card.meters[2].percent, color: color, trailing: card.meters[2].note)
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
        .menuBarCard()
    }

    private func left(_ meter: AppModel.PlanMeter) -> String {
        meter.percent.map { "\(max(0, 100 - $0))% left" } ?? meter.note
    }
}

// MARK: - The head of an account

/// The account, and what can be done with its Claude app: a new conversation, show or open it, quit it.
struct MenuBarAccountHead: View {
    let model: AppModel
    let card: AppModel.PlanCard
    var best = false
    let showWindow: () -> Void
    /// The first press on quit only asks.
    @State private var asking = false

    var body: some View {
        let running = model.isClaudeRunning(card.id)
        let color = AccountColor.resolve(for: card.account).color
        HStack(spacing: 10) {
            Text(String(card.account.label.prefix(1)).uppercased())
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Color.black.opacity(0.75))
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(color))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(card.account.label).font(.system(size: 15, weight: .bold)).lineLimit(1)
                HStack(spacing: 5) {
                    Circle().fill(running ? MenuBarInk.green : MenuBarInk.faint).frame(width: 7, height: 7)
                    Text(state(running: running)).font(.system(size: 11)).foregroundStyle(MenuBarInk.dim).lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 6)
            if asking {
                showButton(running: running)
                Button("Quit Claude?") {
                    asking = false
                    Task { await model.quitClaude(card.id) }
                }
                .buttonStyle(MenuBarButtonStyle(look: .danger))
                .help("Quits \(card.account.label)'s Claude. Anything it is still running stops.")
            } else {
                newButton
                showButton(running: running)
                if running {
                    Button { asking = true } label: { Image(systemName: "power").font(.system(size: 12, weight: .semibold)) }
                        .buttonStyle(MenuBarButtonStyle(look: .warning))
                        .help("Quit \(card.account.label)'s Claude")
                        .accessibilityLabel("Quit \(card.account.label)'s Claude")
                }
            }
        }
        .padding(.horizontal, 2)
        // A question nobody answers is taken back.
        .task(id: asking) {
            guard asking else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { asking = false }
        }
    }

    private func state(running: Bool) -> String {
        let open = running ? "Open" : card.isOpen ? "Open in Terminal" : "Closed"
        return ([open, card.plan] + [best ? "most room" : nil]).compactMap { $0 }.joined(separator: ", ")
    }

    private var newButton: some View {
        Button { model.startSession(in: card.id) } label: {
            HStack(spacing: 5) { Image(systemName: "plus").font(.system(size: 10, weight: .bold)); Text("New") }
        }
        .buttonStyle(MenuBarButtonStyle())
        .disabled(model.newSessionBlockedReason(card.id) != nil)
        .help(model.newSessionBlockedReason(card.id) ?? "New session in \(card.account.label)")
        .accessibilityLabel("New session in \(card.account.label)")
    }

    @ViewBuilder private func showButton(running: Bool) -> some View {
        if running {
            Button("Show") { Task { await model.showClaude(card.id) } }
                .buttonStyle(MenuBarButtonStyle(look: .action))
                .accessibilityLabel("Show \(card.account.label)")
        } else if model.legacyImportPending {
            // Before the first setup a closed account cannot be opened from here, so the button leads to the setup.
            Button("Set up", action: showWindow)
                .buttonStyle(MenuBarButtonStyle(look: .action))
                .help("Finish setup in \(Brand.productName) to open accounts from here")
        } else {
            Button("Open") { model.open(accountId: card.id) }
                .buttonStyle(MenuBarButtonStyle(look: .action))
                .disabled(card.disabledReason != nil)
                .reason(card.disabledReason)
                .accessibilityLabel("Open \(card.account.label)")
        }
    }
}
