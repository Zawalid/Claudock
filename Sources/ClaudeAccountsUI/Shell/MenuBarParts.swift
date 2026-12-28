import SwiftUI
import ClaudeAccountsCore

// The pieces the panel's pages are made of. Colour carries meaning only: an account has its own, a project has its own,
// and a limit turns orange when close and red when reached. Buttons have none.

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
        indices(names).mapValues { Color(hex: palette[$0]) }
    }

    /// Which colour of the palette each name takes, so another surface can give the same names its own shades.
    static func indices(_ names: [String]) -> [String: Int] {
        var taken = Set<Int>()
        var result: [String: Int] = [:]
        for name in names where !name.isEmpty && result[name] == nil {
            var index = ProjectHue.hash(name) % palette.count
            if taken.count < palette.count {
                while taken.contains(index) { index = (index + 1) % palette.count }
            }
            taken.insert(index)
            result[name] = index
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

/// A plain icon, with a surface only under the pointer.
struct MenuBarIconButton: View {
    let symbol: String
    let name: String
    var help: String?
    /// Drawn faint: what it names is not available yet, and the press leads to what is missing.
    var faint = false
    /// What it opens is showing.
    var chosen = false
    let run: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
        let lit = hovered && enabled
        Button(action: run) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(MenuBarInk.text.opacity(!enabled || faint ? 0.28 : lit ? 1 : 0.7))
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MenuBarInk.text.opacity(chosen ? 0.15 : lit ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help ?? name)
        .accessibilityLabel(name)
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
    /// The number and the bar say what is left.
    var countsLeft = false

    var body: some View {
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(name).font(.system(size: 12))
                Spacer(minLength: 8)
                if let percent {
                    Text("\(countsLeft ? max(0, 100 - percent) : percent)%").font(.system(size: 19, weight: .bold).monospacedDigit())
                        .foregroundStyle(level(percent, or: MenuBarInk.text))
                    if countsLeft { Text("left").font(.system(size: 11)).foregroundStyle(MenuBarInk.dim) }
                } else {
                    Text("No reading").font(.system(size: 12)).foregroundStyle(MenuBarInk.dim)
                }
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(MenuBarInk.track)
                    if let percent, case let shown = countsLeft ? 100 - percent : percent, shown > 0 {
                        Capsule().fill(level(percent, or: color))
                            .frame(width: max(7, geometry.size.width * CGFloat(min(shown, 100)) / 100))
                    }
                    if let pace {
                        RoundedRectangle(cornerRadius: 1).fill(pace.reserve >= -3 ? MenuBarInk.green : .orange)
                            .frame(width: 2, height: 11)
                            .offset(x: (geometry.size.width - 2) * (countsLeft ? 100 - pace.expected : pace.expected) / 100)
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
    let look: MenuBarLook

    private var card: AppModel.PlanCard { space.card }

    var body: some View {
        let color = AccountColor.resolve(for: card.account).color
        VStack(alignment: .leading, spacing: 9) {
            if let alert = card.alert {
                Text(alert).font(.system(size: 12, weight: .semibold)).foregroundStyle(MenuBarInk.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if space.isEmpty {
                Text(card.refreshFailed ? card.footnote
                     : "No reading yet. Claude records its limits while it is open, so open \(card.account.label) once.")
                    .font(.system(size: 12)).foregroundStyle(MenuBarInk.dim)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if let five = card.meters.first {
                    MenuBarLimit(name: "5-hour limit", percent: five.percent, color: color, pace: space.fivePace,
                                 leading: space.fivePace?.words ?? other(five), trailing: five.percent == nil ? "" : five.note,
                                 countsLeft: look.countsLeft)
                }
                if card.meters.count > 1 {
                    let week = card.meters[1]
                    MenuBarLimit(name: "Week", percent: week.percent, color: color, pace: space.weekPace,
                                 leading: (look.weekEstimate ? space.weekForecast : nil) ?? space.weekPace?.words ?? other(week),
                                 trailing: week.endsAt != nil ? week.note : space.stale ? "" : space.read ?? "",
                                 countsLeft: look.countsLeft)
                }
                if card.meters.count > 2 {
                    MenuBarLimit(name: "Opus week", percent: card.meters[2].percent, color: color, trailing: card.meters[2].note,
                                 countsLeft: look.countsLeft)
                }
            }
            // How old the numbers are, or why asking for new ones gave none. An empty card has said so above.
            let note = !space.isEmpty && (space.stale || card.refreshFailed) ? card.footnote : ""
            if !note.isEmpty || card.waiting > 0 {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(note).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if card.waiting > 0 { Text("\(card.waiting) waiting") }
                }
                .font(.system(size: 10.5)).foregroundStyle(MenuBarInk.dim)
            }
        }
        .menuBarCard()
    }

    /// The count the big number does not show.
    private func other(_ meter: AppModel.PlanMeter) -> String {
        meter.percent.map { look.countsLeft ? "\($0)% used" : "\(max(0, 100 - $0))% left" } ?? meter.note
    }
}

// MARK: - The head of an account

/// The account, and what can be done with its Claude app: show or open it, start a session, quit it.
struct MenuBarAccountHead: View {
    let model: AppModel
    let card: AppModel.PlanCard
    var best = false
    let showWindow: () -> Void
    /// The first press on quit only asks.
    @State private var asking = false

    var body: some View {
        let running = model.isClaudeRunning(card.id)
        let look = model.workspace.settings.menuBar
        HStack(spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(AccountColor.resolve(for: card.account).color).frame(width: 9, height: 9)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                    .accessibilityHidden(true)
                Text(card.account.label).font(.system(size: 14.5, weight: .bold)).lineLimit(1).layoutPriority(1)
                Text(state(running: running)).font(.system(size: 11.5)).foregroundStyle(MenuBarInk.dim).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 6)
            showButton(running: running)
            if asking {
                Button {
                    asking = false
                    Task { await model.quitClaude(card.id) }
                } label: {
                    Text("Quit Claude?").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(MenuBarInk.red)
                        .padding(.horizontal, 8).frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MenuBarInk.red.opacity(0.16)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Quits \(card.account.label)'s Claude. Anything it is still running stops.")
            } else {
                if look.newSession {
                    MenuBarIconButton(
                        symbol: "plus", name: "New session in \(card.account.label)", help: model.newSessionBlockedReason(card.id)
                    ) { model.startSession(in: card.id) }
                        .disabled(model.newSessionBlockedReason(card.id) != nil)
                }
                if running, look.quit {
                    MenuBarIconButton(symbol: "power", name: "Quit \(card.account.label)'s Claude") { asking = true }
                }
            }
        }
        .padding(.leading, 2)
        // A question nobody answers is taken back.
        .task(id: asking) {
            guard asking else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { asking = false }
        }
    }

    private func state(running: Bool) -> String {
        let open = running ? "open" : card.isOpen ? "open in Terminal" : "closed"
        let words = ([card.plan, open] + [best ? "most room" : nil]).compactMap { $0 }.joined(separator: ", ")
        // Without a plan name the state starts the line.
        return card.plan == nil ? words.prefix(1).uppercased() + words.dropFirst() : words
    }

    @ViewBuilder private func showButton(running: Bool) -> some View {
        let symbol = "arrow.up.forward.square"
        if running {
            MenuBarIconButton(symbol: symbol, name: "Show \(card.account.label)") { Task { await model.showClaude(card.id) } }
        } else if model.legacyImportPending {
            // Before the first setup a closed account cannot be opened from here, so the press leads to the setup.
            MenuBarIconButton(
                symbol: symbol, name: "Set up to open \(card.account.label)",
                help: "Finish setup in \(Brand.productName) to open accounts from here", faint: true, run: showWindow
            )
        } else {
            MenuBarIconButton(symbol: symbol, name: "Open \(card.account.label)", help: card.disabledReason) { model.open(accountId: card.id) }
                .disabled(card.disabledReason != nil)
        }
    }
}
