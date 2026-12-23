import SwiftUI
import ClaudeAccountsCore

/// A small count or mark at the right of a sidebar row.
struct SidebarBadge: Equatable {
    enum Kind { case count, amber, red, dot }
    var text: String
    var kind: Kind
}

/// The sidebar: search, Home, Sessions, Projects, the accounts, Library, Watch, Safety, and Settings at the bottom.
struct SidebarView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 40)
            SearchButton { model.showPalette = true }.padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    NavRow(title: "Home", symbol: "house", selected: model.selection == .home || model.selection == nil) { model.selection = .home }
                    NavRow(title: "Sessions", symbol: "bubble.left.and.bubble.right", selected: model.selection == .sessions, badge: model.badge(.sessions)) { model.selection = .sessions }
                    NavRow(title: "Projects", symbol: "folder", selected: isProjects) { model.selection = .projects }

                    accountsSection

                    GroupTitle("Library")
                    NavRow(title: "Skills", symbol: "puzzlepiece.extension", selected: model.selection == .skills) { model.selection = .skills }
                    NavRow(title: "Agents", symbol: "person.crop.square", selected: model.selection == .agents) { model.selection = .agents }
                    NavRow(title: "Plugins", symbol: "shippingbox", selected: model.selection == .plugins, badge: model.badge(.plugins)) { model.selection = .plugins }
                    NavRow(title: "MCP servers", symbol: "point.3.connected.trianglepath.dotted", selected: model.selection == .mcp, badge: model.badge(.mcp)) { model.selection = .mcp }
                    NavRow(title: "Instructions", symbol: "text.alignleft", selected: model.selection == .instructions) { model.selection = .instructions }
                    NavRow(title: "Unused", symbol: "minus.circle", selected: model.selection == .unused, badge: model.badge(.unused)) { model.selection = .unused }

                    GroupTitle("Watch")
                    NavRow(title: "Usage", symbol: "chart.bar", selected: model.selection == .usage) { model.selection = .usage }
                    NavRow(title: "Limits", symbol: "gauge.with.needle", selected: model.selection == .limits, badge: model.badge(.limits)) { model.selection = .limits }

                    GroupTitle("Safety")
                    NavRow(title: "Backups", symbol: "externaldrive", selected: model.selection == .backups) { model.selection = .backups }
                    NavRow(title: "Activity", symbol: "clock.arrow.circlepath", selected: model.selection == .activity) { model.selection = .activity }
                    NavRow(title: "Health", symbol: "heart.text.square", selected: model.selection == .health, badge: model.badge(.health)) { model.selection = .health }
                }
            }
            .scrollIndicators(.hidden)

            if let banner = model.overrideBanner { OverrideChip(text: banner).padding(.bottom, 8) }
            Rectangle().fill(Tone.line).frame(height: 1).padding(.top, 6).padding(.bottom, 6)
            NavRow(title: "Settings", symbol: "gearshape", selected: model.selection == .settings) { model.selection = .settings }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .frame(width: Metrics.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(Tone.sidebar)
        .overlay(alignment: .trailing) { Rectangle().fill(Tone.line).frame(width: 1) }
    }

    private var isProjects: Bool {
        if case .project = model.selection { return true }
        return model.selection == .projects
    }

    @ViewBuilder
    private var accountsSection: some View {
        HStack {
            Text("Accounts").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tone.faint)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            AddAccountButton { model.presentAddAccount() }
                .disabled(model.addAccount != nil || model.legacyImportPending)
        }
        .padding(.leading, 10).padding(.trailing, 2).padding(.top, 16).padding(.bottom, 3)

        NavRow(title: "All accounts", symbol: "person.2", selected: model.selection == .overview) { model.selection = .overview }
        ForEach(model.summaries, id: \.id) { summary in
            if let account = model.account(id: summary.id) {
                AccountNavRow(account: account, summary: summary, selected: model.selection == .account(summary.id), showCounts: model.workspace.settings.showCounts) {
                    model.show(account: summary.id)
                }
            }
        }
        if model.accounts.isEmpty, model.loadState != .loading {
            Text("No accounts yet").font(.system(size: 12)).foregroundStyle(Tone.faint)
                .padding(.horizontal, 10).frame(height: 30, alignment: .leading)
        }
    }
}

private struct GroupTitle: View {
    var title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tone.faint)
            .padding(.leading, 10).padding(.top, 16).padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct SearchButton: View {
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium))
                Text("Search").font(.system(size: 13))
                Spacer()
                Text("\u{2318}K").font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 5).background(RoundedRectangle(cornerRadius: 4).fill(Tone.tile))
            }
            .foregroundStyle(Tone.faint)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous).fill(hovering ? Tone.chosen : Tone.tile))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("Search")
        .keyboardShortcut("k", modifiers: .command)
    }
}

private struct AddAccountButton: View {
    var action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Symbol(Glyph.plus, size: 11)
                .foregroundStyle(hovering ? Tone.text : Tone.soft)
                .frame(width: 20, height: 20)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Tone.hover : .clear))
                .opacity(enabled ? 1 : 0.4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Add an account")
        .accessibilityLabel("Add account")
    }
}

private struct BadgeView: View {
    var badge: SidebarBadge

    var body: some View {
        switch badge.kind {
        case .dot:
            Circle().fill(Tone.fine).frame(width: 7, height: 7).padding(.trailing, 3)
        default:
            Text(badge.text)
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(badge.kind == .amber ? Tone.warn : badge.kind == .red ? Tone.danger : Tone.faint)
        }
    }
}

/// One row of the sidebar.
private struct NavRow: View {
    var title: String
    var symbol: String
    var selected: Bool
    var badge: SidebarBadge?
    var action: () -> Void
    @State private var hovering = false
    @Environment(\.isFocused) private var focused

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(selected ? Tone.accentLine : Tone.soft)
                    .frame(width: 18)
                Text(title).font(.system(size: 13.5, weight: selected ? .semibold : .regular)).foregroundStyle(Tone.text).lineLimit(1)
                Spacer(minLength: 0)
                if let badge { BadgeView(badge: badge) }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous).fill(selected ? Tone.chosen : (hovering ? Tone.hover : .clear)))
            .overlay { if focused { RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous).stroke(Tone.accentLine, lineWidth: 2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct AccountNavRow: View {
    var account: AccountCopy
    var summary: AccountSummary
    var selected: Bool
    var showCounts: Bool
    var action: () -> Void
    @State private var hovering = false
    @Environment(\.isFocused) private var focused

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Avatar(account: account, size: 18).frame(width: 18)
                Text(summary.label).font(.system(size: 13.5, weight: selected ? .semibold : .regular)).foregroundStyle(Tone.text).lineLimit(1)
                Spacer(minLength: 0)
                if summary.needsAttention {
                    Circle().fill(Tone.warn).frame(width: 7, height: 7).padding(.trailing, 3)
                } else if showCounts, summary.waitingCount > 0 {
                    Text("\(summary.waitingCount)").font(.system(size: 11.5, weight: .semibold).monospacedDigit()).foregroundStyle(Tone.warn)
                } else if summary.isOpen && summary.isChecked {
                    Circle().fill(Tone.fine).frame(width: 7, height: 7).padding(.trailing, 3)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous).fill(selected ? Tone.chosen : (hovering ? Tone.hover : .clear)))
            .overlay { if focused { RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous).stroke(Tone.accentLine, lineWidth: 2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(summary.label), \(summary.stateText)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A small notice that this window is not working with the real accounts. The full text is its help and its spoken label.
private struct OverrideChip: View {
    var text: String

    var body: some View {
        HStack(spacing: 6) {
            Symbol(Glyph.warn, size: 11).foregroundStyle(Tone.warn)
            Text("Override active").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tone.text)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Tone.warn.opacity(0.16)))
        .help(text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Override active")
        .accessibilityHint(text)
    }
}
