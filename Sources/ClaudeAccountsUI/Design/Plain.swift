import SwiftUI

// The building blocks of every page: a centred scrolling column, titled blocks of rows, and a row that is a plain
// sentence with its control at the right. Only controls look like controls.

/// The page's place in the window: one scrolling column, never wider than reads comfortably.
struct PageColumn<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                content
            }
            .frame(maxWidth: Metrics.pageWidth, alignment: .leading)
            .padding(.top, 42)
            .padding(.horizontal, 28)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// The title of a page and one sentence on what the page is for.
struct PageTitle: View {
    var title: String
    var text: String?

    init(_ title: String, _ text: String? = nil) {
        self.title = title
        self.text = text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Tone.text)
                .accessibilityAddTraits(.isHeader)
            if let text {
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(Tone.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A titled group of rows on one surface, with a faint rule between rows.
struct Block<Content: View>: View {
    var title: String?
    var note: String?
    var symbol: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, symbol: String? = nil, note: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.note = note
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if title != nil || note != nil {
                VStack(alignment: .leading, spacing: 2) {
                    if let title {
                        HStack(spacing: 7) {
                            if let symbol { Symbol(symbol, size: 13).foregroundStyle(Tone.soft) }
                            Text(title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Tone.text)
                                .accessibilityAddTraits(.isHeader)
                        }
                    }
                    if let note {
                        Text(note)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Tone.soft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 2)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id { FaintDivider().padding(.horizontal, 14) }
                        row
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Tone.row))
        }
    }
}

/// One row: a sentence, a second line when it needs one, and its control at the right.
struct Line<Control: View>: View {
    var title: String
    var detail: String?
    @ViewBuilder var control: Control

    init(_ title: String, detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Tone.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Tone.soft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 48)
    }
}

extension Line where Control == EmptyView {
    init(_ title: String, detail: String? = nil) {
        self.init(title, detail: detail) { EmptyView() }
    }
}
