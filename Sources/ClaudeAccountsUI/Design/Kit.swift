import SwiftUI

// The shared pieces of the pages: a page with its head, stat strip,
// tabs, segmented control, chips, tags, meters, section heads, group labels and the extra button styles.

/// A page: one scrolling column that fills the window, with the prototype's side padding.
struct Page<Content: View>: View {
    var maxWidth: CGFloat = .infinity
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .frame(maxWidth: maxWidth, alignment: .leading)
            .padding(.top, 44)
            .padding(.horizontal, 56)
            .padding(.bottom, 56)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Tone.shell)
    }
}

/// A main column with a side column of a fixed width beside it, or under it when both do not fit.
/// It takes exactly two views.
struct SideBySide: Layout {
    var side: CGFloat
    /// The narrowest the main column gets before the side column moves under it.
    var main: CGFloat
    var spacing: CGFloat
    var stackedSpacing: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let width = width(proposal)
        return CGSize(width: width, height: frames(width, subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        for (view, frame) in zip(subviews, frames(bounds.width, subviews)) {
            view.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func width(_ proposal: ProposedViewSize) -> CGFloat {
        let wanted = proposal.width ?? main + spacing + side
        return wanted.isFinite ? wanted : main + spacing + side
    }

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        guard subviews.count == 2 else { return [] }
        func height(_ index: Int, _ width: CGFloat) -> CGFloat {
            subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
        if width >= main + spacing + side {
            let first = width - spacing - side
            return [
                CGRect(x: 0, y: 0, width: first, height: height(0, first)),
                CGRect(x: width - side, y: 0, width: side, height: height(1, side)),
            ]
        }
        let first = height(0, width)
        return [
            CGRect(x: 0, y: 0, width: width, height: first),
            CGRect(x: 0, y: first + stackedSpacing, width: width, height: height(1, width)),
        ]
    }
}

/// The head of a page: a 28 pt bold title, one grey line with real numbers, buttons at the right.
struct PageHead<Actions: View>: View {
    var title: String
    var subtitle: String?
    var size: CGFloat = 28
    @ViewBuilder var actions: Actions

    init(_ title: String, subtitle: String? = nil, size: CGFloat = 28, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.subtitle = subtitle
        self.size = size
        self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: size, weight: .bold))
                    .tracking(-0.4)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Tone.text)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 14))
                        .foregroundStyle(Tone.soft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            // The buttons keep their words; a narrow window wraps the subtitle instead.
            HStack(spacing: 8) { actions }.fixedSize().padding(.top, 2)
        }
    }
}

extension PageHead where Actions == EmptyView {
    init(_ title: String, subtitle: String? = nil) {
        self.init(title, subtitle: subtitle) { EmptyView() }
    }
}

/// A back link above a page head: "‹ All accounts".
struct Crumb: View {
    var title: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                Text(title).font(.system(size: 13))
            }
            .foregroundStyle(hovering ? Tone.text : Tone.soft)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.bottom, 14)
    }
}

/// One figure of a stat strip: a 22 pt number and a grey label.
struct Stat: Identifiable {
    var id: String { label }
    var value: String
    var label: String
    var tone: Color?
}

struct StatStrip: View {
    var stats: [Stat]

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(stats.enumerated()), id: \.element.id) { index, stat in
                VStack(alignment: .leading, spacing: 1) {
                    Text(stat.value)
                        .font(.system(size: 22, weight: .bold).monospacedDigit())
                        .foregroundStyle(stat.tone ?? Tone.text)
                    Text(stat.label).font(.system(size: 12.5)).foregroundStyle(Tone.faint)
                }
                .padding(.trailing, 36)
                if index < stats.count - 1 {
                    Rectangle().fill(Tone.line).frame(width: 1).padding(.trailing, 36)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 22)
    }
}

/// Tabs under a page head: grey counts, a 2 pt accent underline on the chosen one.
struct TabBar<ID: Hashable>: View {
    struct Item: Identifiable {
        var id: ID
        var title: String
        var count: String?
        var warn = false
    }

    var items: [Item]
    @Binding var selection: ID

    var body: some View {
        HStack(spacing: 26) {
            ForEach(items) { item in
                let on = item.id == selection
                Button {
                    selection = item.id
                } label: {
                    HStack(spacing: 7) {
                        Text(item.title).font(.system(size: 13.5, weight: on ? .bold : .medium))
                        if let count = item.count {
                            Text(count)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(item.warn ? Tone.warn : Tone.faint)
                        }
                    }
                    .foregroundStyle(on ? Tone.text : Tone.soft)
                    .padding(.top, 10)
                    .padding(.bottom, 11)
                    .overlay(alignment: .bottom) {
                        if on { Rectangle().fill(Tone.accent).frame(height: 2).clipShape(Capsule()) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
        .padding(.top, 20)
    }
}

/// A segmented control: a quiet track with a raised chosen segment.
struct Seg<ID: Hashable>: View {
    struct Item: Identifiable {
        var id: ID
        var title: String
    }

    var items: [Item]
    @Binding var selection: ID

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let on = item.id == selection
                Button {
                    selection = item.id
                } label: {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(on ? Tone.text : Tone.soft)
                        .padding(.horizontal, 11)
                        .frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(on ? Tone.thumb : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Tone.tile))
        .fixedSize()
    }
}

/// A filter chip.
struct Chip: View {
    var title: String
    var count: Int?
    var selected = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                if let count { Text("\(count)").foregroundStyle(Tone.faint) }
            }
            .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? Tone.text : Tone.soft)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? Tone.chosen : (hovering ? Tone.chosen : Tone.tile)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

enum Mood { case plain, amber, red, green, accent, blue }

extension Mood {
    var ink: Color {
        switch self {
        case .plain: return Tone.soft
        case .amber: return Tone.warn
        case .red: return Tone.danger
        case .green: return Tone.fine
        case .accent: return Tone.accentLine
        case .blue: return Tone.info
        }
    }

    var wash: Color {
        switch self {
        case .plain: return Tone.tile
        case .amber: return Tone.warnWash
        case .red: return Tone.dangerWash
        case .green: return Tone.fineWash
        case .accent: return Tone.accentWash
        case .blue: return Tone.info.opacity(0.12)
        }
    }
}

/// A small label: a status or a kind.
struct Tag: View {
    var text: String
    var mood: Mood = .plain

    init(_ text: String, mood: Mood = .plain) {
        self.text = text
        self.mood = mood
    }

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(mood.ink)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(mood.wash))
            .fixedSize()
    }
}

/// A dot and a word: "Open now", "Working", "Failed".
struct StatusLabel: View {
    var text: String
    var mood: Mood = .plain

    init(_ text: String, mood: Mood = .plain) {
        self.text = text
        self.mood = mood
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(mood == .plain ? Tone.faint : mood.ink).frame(width: 7, height: 7)
            Text(text).font(.system(size: 12.5)).foregroundStyle(mood == .green ? Tone.text : Tone.soft)
        }
    }
}

/// A section title: 15 pt semibold, a grey count, a quiet link at the right.
struct SectionHead<Trailing: View>: View {
    var title: String
    var count: String?
    @ViewBuilder var trailing: Trailing

    init(_ title: String, count: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.count = count
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Tone.text)
                .accessibilityAddTraits(.isHeader)
            if let count { Text(count).font(.system(size: 13)).foregroundStyle(Tone.faint) }
            Spacer(minLength: 8)
            trailing
        }
    }
}

extension SectionHead where Trailing == EmptyView {
    init(_ title: String, count: String? = nil) {
        self.init(title, count: count) { EmptyView() }
    }
}

/// A quiet text link.
struct LinkButton: View {
    var title: String
    var action: () -> Void
    @State private var hovering = false

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering ? Tone.text : Tone.soft)
                .underline(hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A group label over a list: "TODAY  5".
struct GroupLabel: View {
    var title: String
    var count: Int?

    init(_ title: String, count: Int? = nil) {
        self.title = title
        self.count = count
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title.uppercased()).tracking(0.5)
            if let count { Text("\(count)").tracking(0) }
        }
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(Tone.faint)
        .padding(.horizontal, 10)
        .padding(.top, 22)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A day heading over a list of conversations: "Yesterday  5", in sentence case.
struct DayHeading: View {
    var title: String
    var count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tone.soft)
            Text("\(count)").font(.system(size: 12.5).monospacedDigit()).foregroundStyle(Tone.faint)
        }
        .padding(.horizontal, 10)
        .padding(.top, 20)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A banner on a tinted surface with an icon, a bold line, a grey line and an action.
struct Banner<Action: View>: View {
    var symbol: String
    var title: String
    var text: String?
    var mood: Mood = .plain
    @ViewBuilder var action: Action

    init(symbol: String, title: String, text: String? = nil, mood: Mood = .plain, @ViewBuilder action: () -> Action) {
        self.symbol = symbol
        self.title = title
        self.text = text
        self.mood = mood
        self.action = action()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Symbol(symbol, size: 15).foregroundStyle(mood == .plain ? Tone.soft : mood.ink)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Tone.text)
                if let text {
                    Text(text).font(.system(size: 13)).foregroundStyle(Tone.soft).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            action
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(mood == .plain ? Tone.row : mood.wash))
    }
}

extension Banner where Action == EmptyView {
    init(symbol: String, title: String, text: String? = nil, mood: Mood = .plain) {
        self.init(symbol: symbol, title: title, text: text, mood: mood) { EmptyView() }
    }
}

/// A letter tile in a colour: the icon of a project.
struct LetterTile: View {
    var letter: String
    var color: Color
    var size: CGFloat = 28

    var body: some View {
        Text(letter)
            .font(.system(size: size * 0.46, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size >= 36 ? 9 : 7, style: .continuous).fill(color))
            .accessibilityHidden(true)
    }
}

/// The colour a project name always gets.
enum ProjectHue {
    static let palette: [UInt32] = [0xB7791F, 0x2F6FDB, 0x1C7A6B, 0x6B4FD8, 0x3547A8, 0xC2661D, 0x3C6E57, 0xA8456B, 0x8A5A3B, 0x4F6272]

    static func color(for name: String) -> Color {
        Color(hex: palette[hash(name) % palette.count])
    }

    /// The same number for a name every time, for picking its colour.
    static func hash(_ name: String) -> Int {
        var h: UInt32 = 0
        for scalar in name.unicodeScalars { h = h &* 31 &+ scalar.value }
        return Int(h)
    }
}

struct ProjectTile: View {
    var name: String
    var size: CGFloat = 28

    var body: some View {
        if name.isEmpty {
            Image(systemName: "bubble.left")
                .font(.system(size: size * 0.4, weight: .medium))
                .foregroundStyle(Tone.faint)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: size >= 36 ? 9 : 7, style: .continuous).fill(Tone.chosen))
        } else {
            LetterTile(letter: String(name.prefix(1)).uppercased(), color: ProjectHue.color(for: name), size: size)
        }
    }
}

/// A button styled as a hairline outline.
struct LineButtonStyle: ButtonStyle {
    var small = false
    func makeBody(configuration: Configuration) -> some View {
        Inner(configuration: configuration, small: small)
    }

    private struct Inner: View {
        let configuration: ButtonStyleConfiguration
        let small: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: small ? 12.5 : 13, weight: .semibold))
                .foregroundStyle(Tone.text)
                .padding(.horizontal, small ? 9 : 12)
                .frame(height: small ? 24 : 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering && enabled ? Tone.hover : .clear))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Tone.lineStrong, lineWidth: 1))
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .disabledLook(0.4)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// A button with no surface until hovered.
struct PlainButtonStyle2: ButtonStyle {
    var small = false
    func makeBody(configuration: Configuration) -> some View {
        Inner(configuration: configuration, small: small)
    }

    private struct Inner: View {
        let configuration: ButtonStyleConfiguration
        let small: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: small ? 12.5 : 13, weight: .semibold))
                .foregroundStyle(hovering ? Tone.text : Tone.soft)
                .padding(.horizontal, small ? 8 : 10)
                .frame(height: small ? 24 : 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering && enabled ? Tone.hover : .clear))
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .disabledLook(0.4)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

extension ButtonStyle where Self == LineButtonStyle {
    static var line: LineButtonStyle { LineButtonStyle() }
    static var lineSmall: LineButtonStyle { LineButtonStyle(small: true) }
}

extension ButtonStyle where Self == PlainButtonStyle2 {
    static var quiet: PlainButtonStyle2 { PlainButtonStyle2() }
    static var quietSmall: PlainButtonStyle2 { PlainButtonStyle2(small: true) }
}

/// A row of a list: hover and selected surfaces, a hairline between rows (drawn by the caller with `RowRule`).
struct RowSurface: ViewModifier {
    var selected = false
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous).fill(selected ? Tone.chosen : (hovering ? Tone.hover : .clear)))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

extension View {
    func rowSurface(selected: Bool = false) -> some View { modifier(RowSurface(selected: selected)) }
}

/// A thin rule between rows.
struct RowRule: View {
    var body: some View { Rectangle().fill(Tone.line).frame(height: 1).padding(.horizontal, 10) }
}

/// A search field in the prototype's style.
struct SearchField: View {
    var prompt: String
    @Binding var text: String
    /// A fixed width, or nil to fill the space it is given.
    var width: CGFloat? = 260

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(Tone.faint)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.system(size: 13.5))
        }
        .padding(.horizontal, 10)
        .frame(width: width, height: 30)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Tone.tile))
    }
}

/// A key and value on one line.
struct KeyValue: View {
    var key: String
    var value: String
    var mono = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(key).foregroundStyle(Tone.soft)
            Spacer(minLength: 8)
            Text(value).font(mono ? .system(size: 12.5, design: .monospaced) : .system(size: 13.5)).multilineTextAlignment(.trailing)
        }
        .font(.system(size: 13.5))
        .padding(.vertical, 5)
    }
}

/// The 11.5 pt uppercase title of a detail panel part, with a hairline under it.
struct PanelTitle: View {
    var title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).tracking(0.5).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tone.faint)
            Rectangle().fill(Tone.line).frame(height: 1)
        }
        .padding(.top, 18)
        .padding(.bottom, 4)
    }
}

/// An empty list: a symbol, a title, a line, an optional action.
struct EmptyNote<Action: View>: View {
    var symbol: String
    var title: String
    var text: String
    @ViewBuilder var action: Action

    init(symbol: String, title: String, text: String, @ViewBuilder action: () -> Action) {
        self.symbol = symbol
        self.title = title
        self.text = text
        self.action = action()
    }

    var body: some View {
        VStack(spacing: 6) {
            Symbol(symbol, size: 26).foregroundStyle(Tone.faint).padding(.bottom, 6)
            Text(title).font(.system(size: 17, weight: .semibold))
            Text(text).font(.system(size: 13.5)).foregroundStyle(Tone.soft).multilineTextAlignment(.center)
            action.padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
        .padding(.horizontal, 20)
    }
}

extension EmptyNote where Action == EmptyView {
    init(symbol: String, title: String, text: String) {
        self.init(symbol: symbol, title: title, text: text) { EmptyView() }
    }
}

/// Lays children out in a row and wraps to the next line when they do not fit.
struct FlowLayout: Layout {
    var spacing: CGFloat = 14
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(rows.count - 1, 0)) * lineSpacing
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width.map { min($0, max(width, 0)) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for item in row.items {
                let size = subviews[item].sizeThatFits(.unspecified)
                subviews[item].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var items: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let extra = rows[rows.count - 1].items.isEmpty ? 0 : spacing
            if rows[rows.count - 1].width + extra + size.width > width, !rows[rows.count - 1].items.isEmpty {
                rows.append(Row())
            }
            let gap = rows[rows.count - 1].items.isEmpty ? 0 : spacing
            rows[rows.count - 1].items.append(index)
            rows[rows.count - 1].width += gap + size.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }
}
