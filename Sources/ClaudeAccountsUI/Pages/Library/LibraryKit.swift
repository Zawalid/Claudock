import SwiftUI
import ClaudeAccountsCore

// What the five library pages share: the account helpers, the page frame with a fixed head, the markers of the
// skills matrix, detail panel parts and code boxes.

/// The account helpers of the library pages, with the store they change.
@MainActor
struct LibraryContext {
    let model: AppModel

    var lib: LibraryStore { model.workspace.library }
    var accounts: [AccountCopy] { model.accounts }
    var mainID: String { (accounts.first(where: \.isDefault) ?? accounts.first)?.id ?? "main" }

    func isMain(_ id: String) -> Bool { id == mainID }
    func name(_ id: String) -> String { model.accountLabel(id) }
    func tint(_ id: String) -> Color { model.tint(id) }
    func notify(_ text: String) { model.notify(text) }
    /// "~/.claude-beta": where an account keeps its Claude Code files.
    func cliDir(_ id: String) -> String {
        guard let dir = model.account(id: id)?.cliConfigDir else { return "~/.claude" }
        return "~/" + (dir as NSString).lastPathComponent
    }

    /// The Terminal command of an account: "claude", "claude-beta". Empty when it has none.
    func command(_ id: String) -> String { model.command(for: id) }

    /// "Main", "Main and Second", "Main, Second and Work".
    func names(_ ids: [String]) -> String {
        let all = ids.map(name)
        if all.count < 2 { return all.joined() }
        return all.dropLast().joined(separator: ", ") + " and " + (all.last ?? "")
    }

    /// Account ids that appear in `has`, in the order of the account list.
    func holders(_ has: [String: Holding]) -> [String] { accounts.map(\.id).filter { has[$0] != nil } }
    func sharers(_ has: [String: Holding]) -> [String] { holders(has).filter { has[$0] == .shared } }

    func stateText(_ state: Holding?, _ account: String) -> String {
        switch state {
        case .own: return isMain(account) ? "Has it" : "Its own copy"
        case .shared: return "Reads Main's copy"
        case nil: return "Not there"
        }
    }

    /// The folder or file of an item on an account.
    func path(_ item: LibraryItem, on account: String) -> String {
        if let found = item.paths[account] ?? item.paths[mainID] { return files.shown(found) }
        let holding = item.has[account] ?? .own
        let base = holding == .shared ? cliDir(mainID) : cliDir(account)
        switch item.kind {
        case .skill: return "\(base)/skills/\(item.id)"
        case .command: return "\(base)/commands/\(item.id).md"
        case .agent: return "\(base)/agents/\(item.id).md"
        }
    }

    /// One avatar: the account's circle.
    func avatar(_ id: String, _ size: CGFloat) -> some View { model.avatar(id, size: size) }

    /// A sentence that names who reads or has what: "Second and Work read Main's copy".
    func verb(_ ids: [String], singular: String, plural: String) -> String { ids.count == 1 ? singular : plural }
}

/// A page with a fixed head (title, buttons, toolbar) and a body that scrolls by itself. The lists and the detail
/// panels scroll apart, so the panel stays where it is while the list moves, as in the prototype.
struct LibraryFrame<Head: View, Content: View>: View {
    @ViewBuilder var head: Head
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.top, 32)
        .padding(.horizontal, 56)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Tone.shell)
    }
}

/// The row under a page head: search, chips and a legend that drops to its own line when it does not fit.
struct LibraryToolbar<Lead: View, Legend: View>: View {
    @ViewBuilder var lead: Lead
    @ViewBuilder var legend: Legend

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                lead
                Spacer(minLength: 12)
                legend
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) { lead }
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    legend
                }
            }
        }
        .padding(.top, 22)
    }
}

extension LibraryToolbar where Legend == EmptyView {
    init(@ViewBuilder lead: () -> Lead) {
        self.init(lead: lead) { EmptyView() }
    }
}

/// The thin vertical rule between groups of chips.
struct ToolbarRule: View {
    var body: some View {
        Rectangle().fill(Tone.lineStrong).frame(width: 1, height: 16).padding(.horizontal, 6)
    }
}

// MARK: Markers

/// One cell of a matrix: a filled circle with a tick for its own copy, a ring for "reads Main's", a small dot for
/// "not there" that grows into a ring on hover.
struct HoldMarker: View {
    var state: Holding?
    var color: Color
    var hovering = false

    var body: some View {
        ZStack {
            switch state {
            case .own:
                Circle().fill(color).frame(width: 18, height: 18)
                    .overlay { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white) }
            case .shared:
                Circle().strokeBorder(color, lineWidth: 2).frame(width: 18, height: 18)
            case nil:
                if hovering {
                    Circle().strokeBorder(Tone.lineStrong, lineWidth: 1.5).frame(width: 18, height: 18)
                } else {
                    Circle().fill(Tone.lineStrong).frame(width: 5, height: 5)
                }
            }
        }
        .frame(width: 18, height: 18)
    }
}

/// The small dot of an agent row: filled, ring, or an empty ring.
struct HoldDot: View {
    var state: Holding?
    var color: Color

    var body: some View {
        ZStack {
            switch state {
            case .own: Circle().fill(color)
            case .shared: Circle().strokeBorder(color, lineWidth: 1.75)
            case nil: Circle().strokeBorder(Tone.lineStrong, lineWidth: 1.25)
            }
        }
        .frame(width: 9, height: 9)
    }
}

/// The legend of the matrix: grey versions of the three markers.
struct HoldLegend: View {
    var dots = false

    var body: some View {
        HStack(spacing: 14) {
            entry(.own, "Its own copy")
            entry(.shared, "Reads Main's")
            entry(nil, "Not there")
        }
        .font(.system(size: 12))
        .foregroundStyle(Tone.faint)
        .fixedSize()
    }

    private func entry(_ state: Holding?, _ text: String) -> some View {
        HStack(spacing: 6) {
            if dots {
                HoldDot(state: state, color: Tone.soft)
            } else {
                switch state {
                case .own: Circle().fill(Tone.soft).frame(width: 12, height: 12)
                case .shared: Circle().strokeBorder(Tone.soft, lineWidth: 2).frame(width: 12, height: 12)
                case nil: Circle().fill(Tone.lineStrong).frame(width: 5, height: 5).frame(width: 12, height: 12)
                }
            }
            Text(text)
        }
    }
}

/// The head of an account column: avatar over a small name.
struct AccountColumnHead: View {
    let ctx: LibraryContext
    var id: String

    var body: some View {
        VStack(spacing: 4) {
            ctx.avatar(id, 22)
            Text(ctx.name(id)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tone.faint).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }
}

/// Whether an account has an MCP server written in its files: a grey dot and "Not checked", as nothing here starts
/// the server, or a dash when it is not added.
struct McpStatus: View {
    var added: Bool
    var showWord = true

    var body: some View {
        if added {
            HStack(spacing: 6) {
                Circle().fill(Tone.faint).frame(width: 8, height: 8)
                if showWord { Text("Not checked").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tone.faint) }
            }
            .fixedSize()
        } else {
            Rectangle().fill(Tone.lineStrong).frame(width: 10, height: 1.5).clipShape(Capsule())
        }
    }
}

// MARK: Tables

/// A header cell of a table: 11.5 pt uppercase grey.
struct TableHeadText: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased()).tracking(0.5).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tone.faint).lineLimit(1)
    }
}

/// A table row: hover and selected surface, a hairline under it.
struct TableRowSurface: ViewModifier {
    var selected = false
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(selected ? Tone.chosen : (hovering ? Tone.hover : .clear))
            .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

extension View {
    func tableRow(selected: Bool = false) -> some View { modifier(TableRowSurface(selected: selected)) }
}

/// A hairline under a table head.
struct HeadRule: View {
    var body: some View { Rectangle().fill(Tone.line).frame(height: 1) }
}

// MARK: Detail panels

/// The head of a detail panel: a tile, a title, tags, a close button.
struct DetailHead<Tags: View>: View {
    var symbol: String
    var title: String
    var close: () -> Void
    @ViewBuilder var tags: Tags

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(symbol: symbol, size: 36, tint: Tone.soft, background: Tone.row)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 18, weight: .bold)).tracking(-0.2).foregroundStyle(Tone.text).lineLimit(1).truncationMode(.tail)
                HStack(spacing: 6) { tags }
            }
            Spacer(minLength: 4)
            CloseButton(action: close)
        }
    }
}

struct CloseButton: View {
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 12, weight: .medium))
                .foregroundStyle(hovering ? Tone.text : Tone.soft)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Tone.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Close")
        .accessibilityLabel("Close")
    }
}

/// The row of an account in a detail panel: avatar, name, a state in grey, an optional link.
struct AccountLocation<Trailing: View>: View {
    let ctx: LibraryContext
    var id: String
    var state: String
    var path: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                ctx.avatar(id, 18)
                Text(ctx.name(id)).font(.system(size: 13.5, weight: .semibold))
                Text(state).font(.system(size: 12.5)).foregroundStyle(Tone.faint)
                Spacer(minLength: 4)
                trailing
            }
            if let path {
                Text(path).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Tone.faint).padding(.leading, 26)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 8)
    }
}

/// A small link in a detail panel: "Show in Finder".
struct PanelLink: View {
    var title: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(hovering ? Tone.text : Tone.soft).underline(hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A quiet outlined note under a list: an icon, a bold line, a grey line, an optional button.
struct FootNote<Action: View>: View {
    var title: String
    var text: String
    @ViewBuilder var action: Action

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Symbol("info.circle", size: 15).foregroundStyle(Tone.soft)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(text).font(.system(size: 13.5)).foregroundStyle(Tone.soft).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            action
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Tone.line, lineWidth: 1))
        .padding(.top, 26)
    }
}

extension FootNote where Action == EmptyView {
    init(title: String, text: String) {
        self.init(title: title, text: text) { EmptyView() }
    }
}

// MARK: Code

/// A grey block of mono text.
struct CodeBox: View {
    var text: AttributedString
    var size: CGFloat = 12
    var maxHeight: CGFloat?
    var wrap = true

    var body: some View {
        let label = Text(text).font(.system(size: size, design: .monospaced)).lineSpacing(size * 0.55)
        Group {
            if let maxHeight {
                ScrollView(wrap ? .vertical : [.vertical, .horizontal]) { box(label) }.frame(maxHeight: maxHeight)
            } else if wrap {
                box(label)
            } else {
                ScrollView(.horizontal) { box(label) }.scrollIndicators(.never)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Tone.tile))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func box<V: View>(_ label: V) -> some View {
        label
            .textSelection(.enabled)
            .fixedSize(horizontal: !wrap, vertical: true)
            .frame(maxWidth: wrap ? .infinity : nil, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
    }
}

enum CodeText {
    /// Markdown for a skill or an agent: front matter and rules grey, headings bold.
    static func markdown(_ text: String) -> AttributedString {
        var out = AttributedString()
        var dashes = 0
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (index, line) in lines.enumerated() {
            var part = AttributedString(line)
            if line == "---" {
                dashes += 1
                part.foregroundColor = Tone.faint
            } else if dashes == 1 {
                part.foregroundColor = Tone.faint
            } else if line.hasPrefix("# ") || line.hasPrefix("## ") || line.hasPrefix("### ") {
                part.font = .system(size: 12, weight: .bold, design: .monospaced)
            }
            out += part
            if index < lines.count - 1 { out += AttributedString("\n") }
        }
        return out
    }

    static func plain(_ text: String) -> AttributedString { AttributedString(text) }
}

// MARK: Dialog parts

/// The accounts to choose in a dialog: a tick, an avatar, a name and the Terminal command (or why it is off).
struct AccountPicker: View {
    let ctx: LibraryContext
    @Binding var selection: Set<String>
    /// A reason an account cannot be chosen, shown in place of its command.
    var disabled: (String) -> String? = { _ in nil }

    var body: some View {
        VStack(spacing: 2) {
            ForEach(ctx.accounts.map(\.id), id: \.self) { id in
                let reason = disabled(id)
                let on = reason == nil && selection.contains(id)
                Button {
                    guard reason == nil else { return }
                    if on { selection.remove(id) } else { selection.insert(id) }
                } label: {
                    HStack(spacing: 12) {
                        TickBox(on: on)
                        ctx.avatar(id, 26)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(ctx.name(id)).font(.system(size: 13.5, weight: .semibold))
                            Text(reason ?? (ctx.command(id).isEmpty ? "No Terminal command" : ctx.command(id))).font(.system(size: 12.5)).foregroundStyle(Tone.faint)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .opacity(reason == nil ? 1 : 0.55)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// A 16 pt tick box.
struct TickBox: View {
    var on: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(on ? Tone.accent : Color.clear)
            .overlay { if !on { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Tone.lineStrong, lineWidth: 1.5) } }
            .overlay { if on { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Tone.accentInk) } }
            .frame(width: 16, height: 16)
    }
}

/// A label over a field in a dialog.
struct FormField<Content: View>: View {
    var label: String
    var hint: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 12.5)).foregroundStyle(Tone.soft)
            content
            if let hint { Text(hint).font(.system(size: 12.5)).foregroundStyle(Tone.faint).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

extension View {
    /// The look of a text field in a dialog: a 32 pt tone field.
    func dialogField(mono: Bool = false) -> some View {
        self.textFieldStyle(.plain)
            .font(mono ? .system(size: 13, design: .monospaced) : .system(size: 14))
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Tone.tile))
    }
}

// MARK: Buttons

/// A button label: a 13 pt symbol and a title.
struct IconLabel: View {
    var title: String
    var symbol: String?
    var trailing: String?

    init(_ title: String, symbol: String? = nil, trailing: String? = nil) {
        self.title = title
        self.symbol = symbol
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 12, weight: .medium)) }
            Text(title)
            if let trailing { Image(systemName: trailing).font(.system(size: 9, weight: .semibold)) }
        }
    }
}

/// A cell of a matrix that opens a menu: the marker, with a surface while hovered.
struct MarkerMenu<Items: View>: View {
    var state: Holding?
    var color: Color
    var label: String
    @ViewBuilder var items: Items
    @State private var hovering = false

    var body: some View {
        Menu {
            items
        } label: {
            HoldMarker(state: state, color: color, hovering: hovering)
                .frame(width: 40, height: 36)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovering ? Tone.chosen : .clear))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
    }
}

/// A segmented control that fills its width, with segments that can be off.
struct ChoiceRow<ID: Hashable>: View {
    struct Choice: Identifiable {
        var id: ID
        var title: String
        var disabled = false
        var help: String?
    }

    var choices: [Choice]
    var selection: ID
    var pick: (ID) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices) { choice in
                let on = choice.id == selection
                Button { pick(choice.id) } label: {
                    Text(choice.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(on ? Tone.text : Tone.soft)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(on ? Tone.thumb : .clear))
                        .opacity(choice.disabled ? 0.4 : 1)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(choice.help ?? "")
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Tone.tile))
    }
}

/// A three dot button that opens a menu.
struct EllipsisMenu<Items: View>: View {
    @ViewBuilder var items: Items
    @State private var hovering = false

    var body: some View {
        Menu {
            items
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .medium))
                .foregroundStyle(hovering ? Tone.text : Tone.soft)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Tone.hover : .clear))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .accessibilityLabel("More")
    }
}

/// The amber "Update to 2.4.1" button.
struct UpdateButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Inner(configuration: configuration)
    }

    private struct Inner: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tone.warn)
                .padding(.horizontal, 9).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Tone.warnWash))
                .brightness(hovering ? 0.1 : 0)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}
