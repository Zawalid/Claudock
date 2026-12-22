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

/// What the menu bar icon opens, on the system's glass: a page across all accounts, then one per account, side by side.
/// Swipe between them, use the arrow keys, or press a name at the top.
public struct MenuBarPanel: View {
    static let width: CGFloat = 330
    static var tallest: CGFloat { min(660, (NSScreen.main?.visibleFrame.height ?? 800) - 110) }
    /// The page across all accounts.
    static let overview = ""

    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page: String? = MenuBarPanel.overview
    /// Which page is in view, with the fraction of the way to the next.
    @State private var progress: CGFloat = 0
    /// What each page needs, so the panel is as tall as its tallest page and no taller.
    @State private var heights: [String: CGFloat] = [:]

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        let spaces = model.menuBarSpaces
        VStack(spacing: 0) {
            if spaces.isEmpty {
                Text(model.loadState == .loading ? "Reading your accounts" : "No accounts to show. Open \(Brand.productName) to set up.")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(20)
                    .frame(width: Self.width)
            } else {
                tabs(spaces)
                pages(spaces)
            }
            // What the window would say in its banner, for when it is closed.
            if let note = model.toast {
                Text(note).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.bottom, 8)
            }
            Divider()
            footer
        }
        .frame(width: Self.width)
        .containerBackground(.regularMaterial, for: .window)
        .background { arrowKeys(spaces) }
        .onAppear {
            model.startMenuBarWatch()
            Task { await model.refreshForMenuBar(panelOpened: true) }
        }
    }

    /// The pages by name, with a marker that moves with the finger.
    private func tabs(_ spaces: [AppModel.MenuBarSpace]) -> some View {
        let names = [(Self.overview, "All")] + spaces.map { ($0.id, $0.card.account.label) }
        let each = (Self.width - 28 - 4) / CGFloat(min(names.count, 4))
        return ScrollView(.horizontal) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.primary.opacity(0.12))
                    .frame(width: each, height: 22)
                    .offset(x: min(max(progress, 0), CGFloat(names.count - 1)) * each)
                HStack(spacing: 0) {
                    ForEach(names, id: \.0) { id, name in
                        Button { go(id) } label: {
                            Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                .padding(.horizontal, 4)
                                .frame(width: each, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(page == id ? .isSelected : [])
                    }
                }
            }
            .padding(2)
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.06)))
        .padding(.horizontal, 14).padding(.top, 12)
    }

    private func pages(_ spaces: [AppModel.MenuBarSpace]) -> some View {
        let height = min(Self.tallest, heights.values.max() ?? 320)
        return ScrollView(.horizontal) {
            HStack(spacing: 0) {
                measured(Self.overview, height: height) {
                    MenuBarOverviewPage(model: model, spaces: spaces, showWindow: showWindow, showConversations: showConversations)
                }
                ForEach(spaces) { space in
                    measured(space.id, height: height) { MenuBarAccountPage(model: model, space: space, showWindow: showWindow) }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $page)
        .scrollIndicators(.never)
        .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.x / max(1, $0.containerSize.width) }) { _, new in
            progress = new
        }
        .frame(width: Self.width, height: height)
    }

    /// One page: it reports the height it wants and scrolls when that is more than the panel has.
    private func measured(_ id: String, height: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        ScrollView {
            content()
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(width: Self.width, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { heights[id] = $0 }
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: Self.width, height: height)
        .id(id)
    }

    /// Left and right move between pages. Shortcuts rather than a focused view, so no button on a page looks focused.
    private func arrowKeys(_ spaces: [AppModel.MenuBarSpace]) -> some View {
        Group {
            Button("Previous page") { step(-1, spaces) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("Next page") { step(1, spaces) }.keyboardShortcut(.rightArrow, modifiers: [])
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func go(_ id: String) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { page = id }
    }

    private func step(_ by: Int, _ spaces: [AppModel.MenuBarSpace]) {
        let ids = [Self.overview] + spaces.map(\.id)
        let current = ids.firstIndex(of: page ?? Self.overview) ?? 0
        go(ids[min(max(current + by, 0), ids.count - 1)])
    }

    private var footer: some View {
        HStack(spacing: 6) {
            MenuBarTextButton(title: "Open \(Brand.productName)", action: showWindow)
            MenuBarIconButton(symbol: "arrow.clockwise", name: "Refresh now") { Task { await model.refreshForMenuBar(panelOpened: true) } }
            Spacer(minLength: 8)
            MenuBarTextButton(title: "Settings") { model.selection = .settings; showWindow() }
            Spacer(minLength: 8)
            MenuBarTextButton(title: "Quit") { NSApplication.shared.terminate(nil) }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    private func showConversations() {
        model.selection = .sessions
        showWindow()
    }

    private func showWindow() {
        openWindow(id: "main")
        NSApplication.shared.activate()
    }
}

/// A small quiet button that sits on glass.
struct MenuBarPillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration)
    }

    private struct Pill: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 11.5, weight: .medium))
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Capsule().fill(.primary.opacity(configuration.isPressed ? 0.2 : hovered && enabled ? 0.15 : 0.09)))
                .opacity(enabled ? 1 : 0.4)
                .contentShape(Capsule())
                .onHover { hovered = $0 }
        }
    }
}

private struct MenuBarTextButton: View {
    let title: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundStyle(hovered ? .primary : .secondary)
                .padding(.horizontal, 4)
                .frame(height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct MenuBarIconButton: View {
    let symbol: String
    let name: String
    let run: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: run) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hovered ? .primary : .secondary)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.primary.opacity(hovered ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(name)
        .accessibilityLabel(name)
    }
}
