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
        Image(nsImage: MenuBarSpark.image(atLimit: limit))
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
    static func image(atLimit: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let centre = NSPoint(x: rect.midX, y: rect.midY)
            let unit: CGFloat = 2.75
            let width: CGFloat = 0.78
            for ray in 0..<8 {
                let pulled = ray == 7
                let angle = (CGFloat(ray) * 45 + 90) * .pi / 180
                let start: CGFloat = pulled ? 1.42 : 0.62
                let end: CGFloat = pulled ? 3.62 : ray.isMultiple(of: 2) ? 3.12 : 2.55
                func point(_ distance: CGFloat) -> NSPoint {
                    NSPoint(x: centre.x + cos(angle) * distance * unit, y: centre.y + sin(angle) * distance * unit)
                }
                let rod = NSBezierPath()
                rod.move(to: point(start + width / 2))
                rod.line(to: point(end - width / 2))
                rod.lineWidth = width * unit
                rod.lineCapStyle = .round
                // A template image is recoloured by the menu bar; a red ray needs the others to pick their own colour.
                (atLimit ? (pulled ? NSColor.systemRed : .labelColor) : .black).setStroke()
                rod.stroke()
            }
            return true
        }
        image.isTemplate = !atLimit
        return image
    }
}
