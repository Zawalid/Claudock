import AppKit
import SwiftUI
import ClaudeAccountsCore

/// What the footer switches between.
enum MenuBarMode: Equatable { case overview, skills }

/// What the menu bar icon opens, on the system's glass: a page across all accounts, then one per account, side by side.
/// Swipe between them, use the arrow keys, or press a name at the top. The footer chooses what the pages show.
public struct MenuBarPanel: View {
    static let width: CGFloat = 340
    static var tallest: CGFloat { min(660, (NSScreen.main?.visibleFrame.height ?? 800) - 110) }
    /// The page across all accounts.
    static let overview = ""

    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page: String? = MenuBarPanel.overview
    @State private var mode: MenuBarMode
    @State private var query = ""
    /// Which page is in view, with the fraction of the way to the next.
    @State private var progress: CGFloat = 0
    /// What each page needs, so the panel is as tall as the page in view and no taller.
    @State private var heights: [String: CGFloat] = [:]

    public init(model: AppModel) {
        self.init(model: model, mode: .overview)
    }

    init(model: AppModel, mode: MenuBarMode, page: String = MenuBarPanel.overview) {
        self.model = model
        _mode = State(initialValue: mode)
        _page = State(initialValue: page)
    }

    public var body: some View {
        let spaces = model.menuBarSpaces
        VStack(spacing: 0) {
            if spaces.isEmpty {
                Text(model.loadState == .loading ? "Reading your accounts" : "No accounts to show. Open \(Brand.productName) to set up.")
                    .font(.system(size: 13)).foregroundStyle(MenuBarInk.dim)
                    .multilineTextAlignment(.center)
                    .padding(20)
                    .frame(width: Self.width)
            } else {
                tabs(spaces)
                pages(spaces)
            }
            // What the window would say in its banner, for when it is closed.
            if let note = model.toast {
                Text(note).font(.system(size: 11.5)).foregroundStyle(MenuBarInk.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.bottom, 8)
            }
            MenuBarRule()
            dock
        }
        .frame(width: Self.width)
        .foregroundStyle(MenuBarInk.text)
        .background(MenuBarInk.glass)
        .containerBackground(.regularMaterial, for: .window)
        .background { if mode == .overview { arrowKeys(spaces) } }
        .onAppear {
            model.startMenuBarWatch()
            Task { await model.refreshForMenuBar(panelOpened: true) }
            if mode == .skills { Task { await model.refreshMenuBarSkills() } }
        }
    }

    /// The pages by name, with a marker that moves with the finger.
    private func tabs(_ spaces: [AppModel.MenuBarSpace]) -> some View {
        let names: [(id: String, name: String, color: Color?)] = [(Self.overview, "All", nil)]
            + spaces.map { ($0.id, $0.card.account.label, AccountColor.resolve(for: $0.card.account).color) }
        let each = (Self.width - 24 - 4) / CGFloat(min(names.count, 4))
        return ScrollView(.horizontal) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MenuBarInk.text.opacity(0.17))
                    .frame(width: each, height: 24)
                    .offset(x: min(max(progress, 0), CGFloat(names.count - 1)) * each)
                HStack(spacing: 0) {
                    ForEach(names, id: \.id) { entry in
                        Button { go(entry.id) } label: {
                            HStack(spacing: 6) {
                                if let color = entry.color { Circle().fill(color).frame(width: 7, height: 7) }
                                Text(entry.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            }
                            .padding(.horizontal, 4)
                            .frame(width: each, height: 24)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(page == entry.id ? .isSelected : [])
                    }
                }
            }
            .padding(2)
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MenuBarInk.text.opacity(0.07)))
        .padding(.horizontal, 12).padding(.top, 10)
    }

    private func pages(_ spaces: [AppModel.MenuBarSpace]) -> some View {
        // Until the page has been measured, the tallest one stands in.
        let shown = heights[key(page ?? Self.overview)] ?? heights.values.max()
        let height = min(Self.tallest, shown ?? 320)
        return ScrollView(.horizontal) {
            HStack(spacing: 0) {
                measured(Self.overview, height: height) {
                    if mode == .overview {
                        MenuBarOverviewPage(model: model, spaces: spaces, showWindow: showWindow, showConversations: showConversations)
                    } else {
                        MenuBarSkillsPage(model: model, accounts: model.accounts.map(\.id), query: $query, showWindow: showWindow)
                    }
                }
                ForEach(spaces) { space in
                    measured(space.id, height: height) {
                        if mode == .overview {
                            MenuBarAccountPage(model: model, space: space, showWindow: showWindow, showConversations: showConversations)
                        } else {
                            MenuBarSkillsPage(model: model, accounts: [space.id], query: $query, showWindow: showWindow)
                        }
                    }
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

    private func key(_ id: String) -> String { "\(mode == .overview ? "o" : "s")|\(id)" }

    /// One page: it reports the height it wants and scrolls when that is more than the panel has.
    private func measured(_ id: String, height: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        ScrollView {
            content()
                .padding(12)
                .frame(width: Self.width, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { heights[key(id)] = $0 }
                .id(mode)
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

    /// What the pages show on the left, the app itself on the right.
    private var dock: some View {
        HStack(spacing: 2) {
            HStack(spacing: 2) {
                MenuBarModeButton(symbol: "gauge.medium", title: "Overview", chosen: mode == .overview) { mode = .overview }
                MenuBarModeButton(symbol: "sparkles", title: "Skills", chosen: mode == .skills) {
                    mode = .skills
                    Task { await model.refreshMenuBarSkills() }
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MenuBarInk.text.opacity(0.07)))
            Spacer(minLength: 8)
            MenuBarIconButton(symbol: "macwindow", name: "Open \(Brand.productName)", run: showWindow)
            MenuBarIconButton(symbol: "gearshape", name: "Settings") { model.selection = .settings; showWindow() }
            MenuBarIconButton(symbol: "power", name: "Quit \(Brand.productName)") { NSApplication.shared.terminate(nil) }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(MenuBarInk.dock)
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

private struct MenuBarModeButton: View {
    let symbol: String
    let title: String
    let chosen: Bool
    let run: () -> Void

    var body: some View {
        Button(action: run) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(chosen ? MenuBarInk.text : MenuBarInk.dim)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MenuBarInk.text.opacity(chosen ? 0.15 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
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
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovered ? MenuBarInk.text : MenuBarInk.dim)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MenuBarInk.text.opacity(hovered ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(name)
        .accessibilityLabel(name)
    }
}
