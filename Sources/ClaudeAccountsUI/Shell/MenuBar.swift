import AppKit
import SwiftUI
import ClaudeAccountsCore

/// Lets the app delegate open the main window: only views are handed the action, and the menu bar item is the one view
/// that is always there.
@MainActor
public enum MainWindow {
    static var opener: (() -> Void)?

    public static func open() {
        // First, so the window opens into an app that is allowed to come forward.
        NSApplication.shared.setActivationPolicy(.regular)
        opener?()
        NSApplication.shared.activate()
    }
}

/// The icon in the menu bar: the Claudock spark, one ray pulled out. That ray turns red while an account is at a limit.
public struct MenuBarLabel: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        let _ = MainWindow.opener = { [openWindow] in openWindow(id: "main") }
        let gauges = model.menuBarGauges
        let limit = model.menuBarShowsLimit
        let waiting = model.workspace.settings.showsWaiting ? model.live.waiting : 0
        Image(nsImage: MenuBarSpark.image(
            atLimit: limit, numbers: model.menuBarNumbers, look: model.workspace.settings.menuBar, waiting: waiting
        ))
        .accessibilityLabel(spoken(gauges, limit: limit) + (waiting > 0 ? ", \(waiting) waiting for you" : ""))
    }

    private func spoken(_ gauges: [MenuBarGauge], limit: Bool) -> String {
        let parts = gauges.map { gauge in gauge.used.map { "\(gauge.label) \($0) percent used" } ?? "\(gauge.label) not read" }
        return ([limit ? "\(Brand.productName), an account is at a limit" : Brand.productName] + parts).joined(separator: ", ")
    }
}

/// The app icon's spark, drawn flat for the menu bar. The shape and its proportions are those of
/// `scripts/render-app-icon.py`: eight rods, long and short in turn, the upper right one pulled out of its seat.
enum MenuBarSpark {
    /// The orange of a session that waits for you, on a dark or a light menu bar.
    private static let waitingInk = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? Shade(hex: 0xFFA04D).nsColor : Shade(hex: 0xB35700).nsColor
    }

    /// The spark, how many sessions wait for you, and the limits of one account written the way the look says.
    static func image(
        atLimit: Bool, numbers: AppModel.MenuBarNumbers? = nil, look: MenuBarLook = MenuBarLook(), waiting: Int = 0
    ) -> NSImage {
        // A template image is recoloured by the menu bar; a red ray or an orange count needs the rest to pick its own colour.
        let coloured = atLimit || waiting > 0
        let ink: NSColor = coloured ? .labelColor : .black
        let limits: [(name: String, value: Int?)] = numbers.map { numbers in
            let all = [(MenuBarLook.Limits.five, "5h", numbers.five), (.week, "wk", numbers.week)]
            return all.filter { look.limits == .both || look.limits == $0.0 }
                .map { ($0.1, $0.2.map { look.countsLeft ? max(0, 100 - $0) : $0 }) }
        } ?? []
        let beside = beside(limits, style: look.style, ink: ink)
        let count = waiting > 0 ? NSAttributedString(
            string: "\(waiting)",
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold), .foregroundColor: waitingInk]
        ) : nil
        let counted: CGFloat = count.map { 3 + ceil($0.size().width) } ?? 0
        let width = 18 + counted + (beside.width > 0 ? 4 + ceil(beside.width) : 0)

        let image = NSImage(size: NSSize(width: width, height: 18), flipped: false) { _ in
            spark(ink: ink, atLimit: atLimit)
            if let count { count.draw(at: NSPoint(x: 21, y: (18 - count.size().height) / 2)) }
            beside.draw(22 + counted, width)
            return true
        }
        image.isTemplate = !coloured
        return image
    }

    private static func spark(ink: NSColor, atLimit: Bool) {
        let centre = NSPoint(x: 9, y: 9)
        let unit: CGFloat = 2.75
        let thickness: CGFloat = 0.78
        for ray in 0..<8 {
            let pulled = ray == 7
            let angle = (CGFloat(ray) * 45 + 90) * .pi / 180
            let start: CGFloat = pulled ? 1.42 : 0.62
            let end: CGFloat = pulled ? 3.62 : ray.isMultiple(of: 2) ? 3.12 : 2.55
            func point(_ distance: CGFloat) -> NSPoint {
                NSPoint(x: centre.x + cos(angle) * distance * unit, y: centre.y + sin(angle) * distance * unit)
            }
            let rod = NSBezierPath()
            rod.move(to: point(start + thickness / 2))
            rod.line(to: point(end - thickness / 2))
            rod.lineWidth = thickness * unit
            rod.lineCapStyle = .round
            (atLimit && pulled ? NSColor.systemRed : ink).setStroke()
            rod.stroke()
        }
    }

    /// What goes to the right of the spark: how wide it is, and how to draw it from `left` to the image's width.
    private static func beside(
        _ limits: [(name: String, value: Int?)], style: MenuBarLook.Style, ink: NSColor
    ) -> (width: CGFloat, draw: (_ left: CGFloat, _ width: CGFloat) -> Void) {
        guard !limits.isEmpty else { return (0, { _, _ in }) }
        func text(_ string: String, _ font: NSFont, _ alpha: CGFloat = 1) -> NSAttributedString {
            NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: ink.withAlphaComponent(alpha)])
        }
        func written(_ value: Int?) -> String { value.map { "\($0)%" } ?? "-" }
        switch style {
        case .line:
            let line = text(limits.map { written($0.value) }.joined(separator: "  "), .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium))
            return (line.size().width, { left, _ in line.draw(at: NSPoint(x: left, y: (18 - line.size().height) / 2)) })
        case .stacked:
            let rows = limits.map { limit in
                (text(limit.name, .systemFont(ofSize: 8, weight: .medium), 0.6),
                 text(written(limit.value), .monospacedDigitSystemFont(ofSize: 9, weight: .semibold)))
            }
            let names = rows.map { $0.0.size().width }.max() ?? 0
            let values = rows.map { $0.1.size().width }.max() ?? 0
            return (names + 2 + values, { left, width in
                for (index, row) in rows.enumerated() {
                    let y: CGFloat = rows.count == 1 ? 3.5 : index == 0 ? 8.2 : -1.2
                    row.0.draw(at: NSPoint(x: left, y: y + 0.4))
                    row.1.draw(at: NSPoint(x: width - row.1.size().width, y: y))
                }
            })
        case .bars:
            let length: CGFloat = 22
            return (length, { left, _ in
                for (index, limit) in limits.enumerated() {
                    let height: CGFloat = limits.count == 1 ? 6 : 4.5
                    let y: CGFloat = limits.count == 1 ? 6 : index == 0 ? 10 : 3.5
                    let track = NSRect(x: left, y: y, width: length, height: height)
                    ink.withAlphaComponent(0.28).setFill()
                    NSBezierPath(roundedRect: track, xRadius: height / 2, yRadius: height / 2).fill()
                    guard let value = limit.value, value > 0 else { continue }
                    ink.setFill()
                    let filled = NSRect(x: left, y: y, width: max(height, length * CGFloat(min(value, 100)) / 100), height: height)
                    NSBezierPath(roundedRect: filled, xRadius: height / 2, yRadius: height / 2).fill()
                }
            })
        }
    }
}
