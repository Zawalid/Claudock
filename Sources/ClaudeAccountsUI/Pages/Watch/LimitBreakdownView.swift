import SwiftUI

/// Which conversations filled each account's 5 hours or week.
struct LimitBreakdownSection: View {
    let model: AppModel
    @State private var window = BreakdownWindow.five
    /// The accounts whose smaller conversations are listed.
    @State private var opened: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHead("What used it") {
                Seg(items: BreakdownWindow.allCases.map { .init(id: $0, title: $0.title) }, selection: $window)
            }
            Text("Each share is an estimate: a rise in the percentage is split between the conversations writing at that time.")
                .font(.system(size: 12.5)).foregroundStyle(Tone.faint).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            ForEach(model.accounts, id: \.id) { account in
                block(account.id, card: model.breakdownCard(account.id, window: window))
            }
        }
    }

    private func block(_ id: String, card: BreakdownCard) -> some View {
        let tint = model.tint(id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                AccountDot(color: tint, size: 9)
                Text(model.accountLabel(id)).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(card.head).font(.system(size: 13.5)).foregroundStyle(Tone.soft)
            }
            if !card.rows.isEmpty {
                // The bar is the limit, so tokens get none: a full one would read as a limit used up.
                if !card.byTokens { bar(card, tint: tint).padding(.top, 12) }
                Color.clear.frame(height: 6)
                ForEach(Array(card.rows.enumerated()), id: \.element.id) { index, row in
                    let colour = colour(card.rows, index, tint: tint)
                    Group {
                        if row.kind == .smaller {
                            gathered(row, colour: colour, account: id)
                            if opened.contains(id) {
                                ForEach(card.smaller) { line($0, colour: colour).overlay(alignment: .top) { rule } }
                            }
                        } else {
                            line(row, colour: colour)
                        }
                    }
                    .overlay(alignment: .top) { if index > 0 { rule } }
                }
            }
            if let note = card.note {
                Text(note).font(.system(size: 12)).foregroundStyle(Tone.faint).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
        }
        .padding(.top, 22)
    }

    /// The account's colour, fainter down the list, and grey for what did not come from here.
    private func colour(_ rows: [BreakdownRow], _ index: Int, tint: Color) -> Color {
        switch rows[index].kind {
        case .conversation: tint.opacity([1, 0.78, 0.6, 0.45, 0.33][min(index, 4)])
        case .smaller: tint.opacity(0.2)
        case .elsewhere: Tone.faint.opacity(0.55)
        }
    }

    /// The whole width is the whole limit, so the empty part is what is left.
    private func bar(_ card: BreakdownCard, tint: Color) -> some View {
        GeometryReader { geometry in
            let room = geometry.size.width - CGFloat(max(0, card.rows.count - 1)) * 2
            HStack(spacing: 2) {
                ForEach(Array(card.rows.enumerated()), id: \.element.id) { index, row in
                    Rectangle().fill(colour(card.rows, index, tint: tint)).frame(width: max(2, room * CGFloat(row.percent) / 100))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 10)
        .background(Tone.tile)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }

    private var rule: some View { Rectangle().fill(Tone.line).frame(height: 1) }

    /// The row the smaller ones are folded into; a press lists them.
    private func gathered(_ row: BreakdownRow, colour: Color, account: String) -> some View {
        let open = opened.contains(account)
        return Button {
            if open { opened.remove(account) } else { opened.insert(account) }
        } label: {
            face(row, colour: colour, detail: open ? "Hide them" : "Show them")
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func line(_ row: BreakdownRow, colour: Color) -> some View {
        if let session = row.open {
            Button { model.openSession(session) } label: { face(row, colour: colour, detail: row.detail) }
                .buttonStyle(.plain).help("Open the conversation")
        } else {
            face(row, colour: colour, detail: row.detail)
        }
    }

    private func face(_ row: BreakdownRow, colour: Color, detail: String) -> some View {
        HStack(alignment: .center, spacing: 11) {
            RoundedRectangle(cornerRadius: 3).fill(colour).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(.system(size: 13.5)).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.system(size: 12)).foregroundStyle(Tone.faint).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(row.percent > 0 ? "about" : "under").font(.system(size: 11.5)).foregroundStyle(Tone.faint)
                Text("\(max(1, row.percent))%").font(.system(size: 13.5, weight: .semibold).monospacedDigit())
            }
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
