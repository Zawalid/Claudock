import AppKit
import SwiftUI
import ClaudeAccountsCore

/// The icon in the menu bar: one small gauge per account, filled by how much of its tighter limit is used, red when
/// nearly full.
public struct MenuBarLabel: View {
    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        let gauges = model.menuBarGauges
        Group {
            if gauges.isEmpty {
                Image(systemName: Glyph.accounts)
            } else {
                Image(nsImage: MenuBarGaugeImage.make(gauges))
            }
        }
        .accessibilityLabel(spoken(gauges))
    }

    private func spoken(_ gauges: [MenuBarGauge]) -> String {
        let parts = gauges.map { gauge in gauge.used.map { "\(gauge.label) \($0) percent used" } ?? "\(gauge.label) not read" }
        return ([Brand.productName] + parts).joined(separator: ", ")
    }
}

enum MenuBarGaugeImage {
    /// A template image while every account has room, so the menu bar colours it. With a red gauge it draws its own
    /// colours, taking the text colour of wherever it is drawn for the others.
    static func make(_ gauges: [MenuBarGauge]) -> NSImage {
        let shown = Array(gauges.prefix(6))
        let colored = shown.contains(where: \.isNearlyFull)
        let image = NSImage(size: NSSize(width: CGFloat(shown.count) * 8 - 3, height: 18), flipped: false) { _ in
            for (index, gauge) in shown.enumerated() {
                let ink: NSColor = gauge.isNearlyFull ? .systemRed : colored ? .labelColor : .black
                let frame = NSRect(x: CGFloat(index) * 8, y: 1.5, width: 5, height: 15)
                let outline = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: 2, yRadius: 2)
                ink.withAlphaComponent(0.55).setStroke()
                outline.lineWidth = 1
                outline.stroke()
                if let used = gauge.used, used > 0 {
                    let height = max(2.5, frame.height * CGFloat(min(used, 100)) / 100)
                    ink.setFill()
                    NSBezierPath(roundedRect: NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: height), xRadius: 2, yRadius: 2).fill()
                }
            }
            return true
        }
        image.isTemplate = !colored
        return image
    }
}

/// What the menu bar icon opens: a page across all accounts, then one page per account, side by side. Swipe between
/// them, use the arrow keys, or press a badge at the bottom.
public struct MenuBarPanel: View {
    static let width: CGFloat = 372
    static let height: CGFloat = 512
    /// The page across all accounts.
    static let overview = ""

    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page: String? = MenuBarPanel.overview
    /// Which page is in view, with the fraction of the way to the next.
    @State private var progress: CGFloat = 0

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        let spaces = model.menuBarSpaces
        VStack(spacing: 0) {
            if spaces.isEmpty {
                Text(model.loadState == .loading ? "Reading your accounts" : "No accounts to show. Open \(Brand.productName) to set up.")
                    .font(.system(size: 13)).foregroundStyle(Tone.soft)
                    .multilineTextAlignment(.center)
                    .padding(20)
                    .frame(width: Self.width, height: 160)
            } else {
                pages(spaces)
            }
            // What the window would say in its banner, for when it is closed.
            if let note = model.toast {
                Text(note).font(.system(size: 12)).foregroundStyle(Tone.warn)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).padding(.bottom, 8)
            }
            Rectangle().fill(Tone.line).frame(height: 1)
            dock(spaces)
        }
        .frame(width: Self.width)
        .background(wash(spaces))
        .background(Tone.shell)
        .foregroundStyle(Tone.text)
        .background { arrowKeys(spaces) }
        .onAppear {
            model.startMenuBarWatch()
            Task { await model.refreshForMenuBar(panelOpened: true) }
        }
    }

    private func pages(_ spaces: [AppModel.MenuBarSpace]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                MenuBarOverviewPage(model: model, spaces: spaces, showConversations: showConversations)
                    .frame(width: Self.width, height: Self.height)
                    .id(Self.overview)
                ForEach(spaces) { space in
                    MenuBarAccountPage(model: model, space: space)
                        .frame(width: Self.width, height: Self.height)
                        .id(space.id)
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
        .frame(width: Self.width, height: Self.height)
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

    /// The colour of the page in view, blending into the next one as the finger moves.
    private func wash(_ spaces: [AppModel.MenuBarSpace]) -> Color {
        let colors = [Tone.graphite] + spaces.map { model.tint($0.id) }
        let at = min(max(progress, 0), CGFloat(colors.count - 1))
        let index = Int(at)
        let next = min(index + 1, colors.count - 1)
        return colors[index].mix(with: colors[next], by: Double(at - CGFloat(index))).opacity(0.12)
    }

    private func go(_ id: String) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.32)) { page = id }
    }

    private func step(_ by: Int, _ spaces: [AppModel.MenuBarSpace]) {
        let ids = [Self.overview] + spaces.map(\.id)
        let current = ids.firstIndex(of: page ?? Self.overview) ?? 0
        go(ids[min(max(current + by, 0), ids.count - 1)])
    }

    private func dock(_ spaces: [AppModel.MenuBarSpace]) -> some View {
        HStack(spacing: 2) {
            ScrollView(.horizontal) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Tone.chosen)
                        .frame(width: 34, height: 30)
                        .offset(x: min(max(progress, 0), CGFloat(spaces.count)) * 38)
                    HStack(spacing: 4) {
                        spaceKey(name: "All accounts", id: Self.overview) {
                            Image(systemName: "text.justify.left").font(.system(size: 13, weight: .semibold))
                        }
                        ForEach(spaces) { space in
                            spaceKey(name: space.card.account.label, id: space.id) {
                                MenuBarBadge(account: space.card.account, size: 19)
                            }
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            Spacer(minLength: 6)
            MenuBarIconButton(symbol: "arrow.clockwise", name: "Refresh now") { Task { await model.refreshForMenuBar(panelOpened: true) } }
            MenuBarIconButton(symbol: "macwindow", name: "Open \(Brand.productName)") { showWindow() }
            MenuBarIconButton(symbol: "gearshape", name: "Settings") { model.selection = .settings; showWindow() }
            MenuBarIconButton(symbol: "power", name: "Quit \(Brand.productName)") { NSApplication.shared.terminate(nil) }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    private func spaceKey(name: String, id: String, @ViewBuilder face: () -> some View) -> some View {
        Button { go(id) } label: {
            face().frame(width: 34, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(page == id ? .isSelected : [])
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

/// A square key with a symbol: quiet until the pointer is over it.
private struct MenuBarIconButton: View {
    let symbol: String
    let name: String
    let run: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: run) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovered ? Tone.text : Tone.soft)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovered ? Tone.chosen : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(name)
        .accessibilityLabel(name)
    }
}
