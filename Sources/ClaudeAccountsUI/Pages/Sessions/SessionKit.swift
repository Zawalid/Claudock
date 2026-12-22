import SwiftUI

// Small pieces the Sessions, Projects and Project pages and their dialogs share: a menu that opens under a button,
// a layout that wraps, a select, a tick, a tag with an icon and the title of a side panel part.

// MARK: Menu under a button

/// One line of a `PopMenuSpec`.
struct PopMenuEntry: Identifiable {
    enum Kind { case head, rule, item }

    let id = UUID()
    var kind: Kind
    var title = ""
    /// An account whose avatar leads the line.
    var avatar: String?
    var symbol: String?
    /// Mono text at the right, such as a Terminal command.
    var trailing: String?
    /// Grey text after the title, such as "open".
    var note: String?
    /// The current choice: a dot at the right.
    var on = false
    var action: () -> Void = {}

    static func head(_ title: String) -> PopMenuEntry { PopMenuEntry(kind: .head, title: title) }
    static var rule: PopMenuEntry { PopMenuEntry(kind: .rule) }
}

/// A menu that is open: which anchor it hangs from and what it lists.
struct PopMenuSpec {
    var anchor: String
    var entries: [PopMenuEntry]
    /// Line the menu's right edge up with the anchor's right edge instead of the left.
    var trailingEdge = false
    var minWidth: CGFloat = 220
}

private struct PopAnchorKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    /// Marks a view as the place a `PopMenuSpec` with this name hangs from.
    func popAnchor(_ name: String) -> some View {
        anchorPreference(key: PopAnchorKey.self, value: .bounds) { [name: $0] }
    }

    /// Draws the open menu over the whole view, with a clear layer behind it that closes it.
    func popMenuHost(_ spec: Binding<PopMenuSpec?>, model: AppModel) -> some View {
        modifier(PopMenuHost(spec: spec, model: model))
    }
}

private struct PopMenuHost: ViewModifier {
    @Binding var spec: PopMenuSpec?
    let model: AppModel

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(PopAnchorKey.self) { anchors in
            GeometryReader { proxy in
                if let open = spec, let anchor = anchors[open.anchor] {
                    let rect = proxy[anchor]
                    ZStack(alignment: open.trailingEdge ? .topTrailing : .topLeading) {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { spec = nil }
                        PopMenuPanel(model: model, spec: open) { entry in
                            spec = nil
                            entry.action()
                        }
                        .fixedSize()
                        .padding(.top, rect.maxY + 6)
                        .padding(open.trailingEdge ? .trailing : .leading, open.trailingEdge ? max(0, proxy.size.width - rect.maxX) : rect.minX)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                }
            }
        }
    }
}

struct PopMenuPanel: View {
    let model: AppModel
    let spec: PopMenuSpec
    var choose: (PopMenuEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(spec.entries) { entry in
                switch entry.kind {
                case .head:
                    Text(entry.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Tone.faint)
                        .padding(.horizontal, 10)
                        .padding(.top, 6)
                        .padding(.bottom, 3)
                case .rule:
                    Rectangle().fill(Tone.line).frame(height: 1).padding(.horizontal, 6).padding(.vertical, 4)
                case .item:
                    PopMenuLine(model: model, entry: entry) { choose(entry) }
                }
            }
        }
        .padding(5)
        .frame(minWidth: spec.minWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Tone.thumb))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tone.lineStrong, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

private struct PopMenuLine: View {
    let model: AppModel
    let entry: PopMenuEntry
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let avatar = entry.avatar { model.avatar(avatar, size: 16) }
                if let symbol = entry.symbol { Symbol(symbol, size: 13).frame(width: 16) }
                Text(entry.title).font(.system(size: 13.5)).lineLimit(1)
                if let note = entry.note {
                    Text(note).font(.system(size: 13.5)).foregroundStyle(hovering ? Tone.accentInk.opacity(0.7) : Tone.faint)
                }
                Spacer(minLength: 12)
                if let trailing = entry.trailing {
                    Text(trailing)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(hovering ? Tone.accentInk.opacity(0.7) : Tone.faint)
                }
                if entry.on { Circle().fill(hovering ? Tone.accentInk : Tone.accent).frame(width: 6, height: 6) }
            }
            .foregroundStyle(hovering ? Tone.accentInk : Tone.text)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Tone.accent : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(entry.title)
        .accessibilityAddTraits(entry.on ? .isSelected : [])
    }
}

// MARK: Layout

/// Lays views out in a row and starts a new row when the next one does not fit.
struct WrapLayout: Layout {
    var spacing: CGFloat = 8
    var rowSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(width: width, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let used = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width == nil ? used : min(used, width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        for row in rows {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
        var y: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        var y: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.indices.isEmpty {
                row.y = y
                rows.append(row)
                y += row.height + rowSpacing
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty {
            row.y = y
            rows.append(row)
        }
        return rows
    }
}

// MARK: Controls

struct FieldOption<Value: Hashable>: Identifiable {
    var value: Value
    var title: String
    var id: Value { value }
}

/// A select in the style of a field: the chosen title and a small chevron, a menu of the options.
struct FieldMenu<Value: Hashable>: View {
    var options: [FieldOption<Value>]
    @Binding var selection: Value
    var width: CGFloat
    var label: String

    var body: some View {
        Menu {
            Picker(label, selection: $selection) {
                ForEach(options) { option in Text(option.title).tag(option.value) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                Text(options.first { $0.value == selection }?.title ?? "")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Tone.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Tone.faint)
            }
            .padding(.horizontal, 10)
            .frame(width: width, height: 30)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Tone.tile))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(label)
    }
}

/// A tag with a small symbol before its words.
struct IconTag: View {
    var symbol: String?
    var text: String
    var mood: Mood = .plain

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)) }
            Text(text)
        }
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(mood.ink)
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(mood.wash))
        .fixedSize()
    }
}

/// The 11.5 pt uppercase title of a part of a side panel. The first one has no space above it.
struct SideTitle: View {
    var title: String
    var first = false

    init(_ title: String, first: Bool = false) {
        self.title = title
        self.first = first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).tracking(0.5).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tone.faint)
            Rectangle().fill(Tone.line).frame(height: 1)
        }
        .padding(.top, first ? 0 : 18)
        .padding(.bottom, 10)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A filter chip with a small symbol before its title.
struct IconChip: View {
    var symbol: String
    var title: String
    var selected = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .medium))
                Text(title)
            }
            .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? Tone.text : Tone.soft)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected || hovering ? Tone.chosen : Tone.tile))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
