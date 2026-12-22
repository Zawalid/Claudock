import AppKit
import SwiftUI
import ClaudeAccountsCore

/// The icon in the menu bar: the Claudock spark, one ray pulled out. That ray turns red while an account is at a limit.
public struct MenuBarLabel: View {
    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        let gauges = model.menuBarGauges
        let limit = model.menuBarShowsLimit
        Image(nsImage: MenuBarSpark.image(atLimit: limit, numbers: model.menuBarNumbers))
            .accessibilityLabel(spoken(gauges, limit: limit))
    }

    private func spoken(_ gauges: [MenuBarGauge], limit: Bool) -> String {
        let parts = gauges.map { gauge in gauge.used.map { "\(gauge.label) \($0) percent used" } ?? "\(gauge.label) not read" }
        return ([limit ? "\(Brand.productName), an account is at a limit" : Brand.productName] + parts).joined(separator: ", ")
    }
}

/// The app icon's spark, drawn flat for the menu bar. The shape and its proportions are those of
/// `scripts/render-app-icon.py`: eight rods, long and short in turn, the upper right one pulled out of its seat.
enum MenuBarSpark {
    /// The spark, and beside it the two limits of one account on two small lines.
    static func image(atLimit: Bool, numbers: AppModel.MenuBarNumbers? = nil) -> NSImage {
        // A template image is recoloured by the menu bar; a red ray needs everything else to pick its own colour.
        let ink: NSColor = atLimit ? .labelColor : .black
        let lines = numbers.map { [("5h", $0.five), ("wk", $0.week)] } ?? []
        let name: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 8, weight: .medium), .foregroundColor: ink.withAlphaComponent(0.6)]
        let value: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold), .foregroundColor: ink]
        let texts = lines.map { (NSAttributedString(string: $0.0, attributes: name), NSAttributedString(string: $0.1.map { "\($0)%" } ?? "-", attributes: value)) }
        let names = texts.map { $0.0.size().width }.max() ?? 0
        let values = texts.map { $0.1.size().width }.max() ?? 0
        let width: CGFloat = texts.isEmpty ? 18 : 18 + 4 + ceil(names + 2 + values)

        let image = NSImage(size: NSSize(width: width, height: 18), flipped: false) { _ in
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
            for (index, text) in texts.enumerated() {
                let y: CGFloat = index == 0 ? 8.2 : -1.2
                text.0.draw(at: NSPoint(x: 22, y: y + 0.4))
                text.1.draw(at: NSPoint(x: width - text.1.size().width, y: y))
            }
            return true
        }
        image.isTemplate = !atLimit
        return image
    }
}
