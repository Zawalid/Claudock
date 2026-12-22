import SwiftUI

extension AppModel {
    /// A question before something is changed or undone: a title, what happens, and one button to go ahead.
    func presentSafetyConfirm(
        symbol: String = "questionmark.circle", title: String, body: String, ok: String, danger: Bool = false,
        onOk: @escaping @MainActor () -> Void
    ) {
        present {
            SheetFrame(symbol: symbol, danger: danger, title: title) {
                Text(body)
                    .font(.system(size: 13))
                    .foregroundStyle(Tone.soft)
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                Button("Cancel") { self.dismissCustom() }.buttonStyle(.capsule)
                Button(ok) {
                    self.dismissCustom()
                    onOk()
                }
                .buttonStyle(danger ? .keyDanger : .keySmall)
            }
        }
    }
}

/// Lays its children out in rows that wrap, like a row of chips.
struct WatchFlow: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(bounds.width, subviews)
        for (index, origin) in result.origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + rowHeight), origins)
    }
}

/// A filter chip with an optional account dot and count.
struct WatchChip: View {
    var title: String
    var dot: Color?
    var count: Int?
    var selected: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let dot { WatchDot(color: dot) }
                Text(title)
                if let count { Text("\(count)").font(.system(size: 11.5)).foregroundStyle(Tone.faint).monospacedDigit() }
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
