import SwiftUI
import ClaudeAccountsCore

/// The frame every dialog shares: a header (symbol tile, title, one line of explanation, step), the content aligned
/// with the title, and a footer of buttons at the right.
struct SheetFrame<Content: View, Footer: View>: View {
    var symbol: String
    var danger = false
    var title: String
    var sub: String?
    var step: String?
    var narrow = false
    /// What to bring into view once it is there.
    var scrollTo: AnyHashable?
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    @State private var contentHeight: CGFloat = 0
    private let maxContentHeight: CGFloat = 400

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                IconTile(
                    symbol: symbol, size: 38, tint: danger ? Tone.danger : Tone.soft,
                    background: danger ? Tone.dangerFill.opacity(0.18) : Tone.chosen
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Tone.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if let sub {
                        Text(sub)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Tone.soft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if let step {
                    Text(step)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Tone.faint)
                        .padding(.top, 3)
                        .fixedSize()
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 10) {
                        content
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .task(id: scrollTo) {
                    guard let scrollTo else { return }
                    // Once the new content has been laid out.
                    try? await Task.sleep(for: .milliseconds(80))
                    proxy.scrollTo(scrollTo, anchor: .center)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: contentHeight > 0 ? min(contentHeight, maxContentHeight) : nil)
            .padding(.leading, 54)
            .padding(.top, 14)
            HStack(spacing: 8) {
                footer
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.top, 18)
        }
        .padding(20)
        .frame(width: narrow ? 370 : 560)
        .sheetSurface()
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

/// A line of a dialog that says what is made or changed: an icon tile, a title, a path in mono, and a sentence.
struct SheetItem: View {
    var symbol: String
    var title: String
    var mono: String?
    var text: String?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(symbol: symbol, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tone.text)
                if let mono {
                    Text(abbreviated(mono))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Tone.soft)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(mono)
                }
                if let text {
                    Text(text)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Tone.soft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A label with its value at the right, for the numbers of a dialog.
struct SheetFact: View {
    var label: String
    var value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(.system(size: 12.5)).foregroundStyle(Tone.soft)
            Spacer(minLength: 8)
            Text(value).font(.system(size: 12.5)).foregroundStyle(Tone.text).monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A short notice inside a dialog: why something is off, or what to know first.
struct SheetNote: View {
    enum Tone_ { case plain, warn, danger }

    var text: String
    var kind: Tone_ = .plain

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Symbol(kind == .plain ? "info.circle.fill" : Glyph.warn, size: 12)
                .foregroundStyle(tint)
                .padding(.top, 2)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(Tone.text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Tone.row))
        .accessibilityElement(children: .combine)
    }

    private var tint: Color {
        switch kind {
        case .plain: return Tone.soft
        case .warn: return Tone.warn
        case .danger: return Tone.danger
        }
    }
}

/// Lines of a file change in a quiet box: added lines in the good colour, removed lines in the danger colour.
struct DiffBox: View {
    var lines: [DiffLine]

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if lines.isEmpty {
                Text("No change").font(.system(size: 11.5)).foregroundStyle(Tone.soft)
            }
            ForEach(lines) { line in
                Text(line.marked)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(color(line.kind))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Tone.desk))
        .textSelection(.enabled)
        .accessibilityElement(children: .combine)
    }

    private func color(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: return Tone.fine
        case .removed: return Tone.danger
        case .same: return Tone.soft
        }
    }
}

/// Plain mono lines in a quiet box, with "and n more" when the list was cut.
struct MonoBox: View {
    var lines: [String]
    var more = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Tone.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if more > 0 {
                Text("and \(more) more").font(.system(size: 11, design: .monospaced)).foregroundStyle(Tone.soft)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Tone.desk))
        .textSelection(.enabled)
    }
}

/// A working line: a small spinner and words, with an optional determinate bar.
struct SheetProgress: View {
    var text: String
    var fraction: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(text).font(.system(size: 12.5)).foregroundStyle(Tone.soft)
            }
            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1)).tint(Tone.accent)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The dialog the window shows over a veil.
struct SheetRouter: View {
    @Bindable var model: AppModel
    let sheet: AppModel.ActiveSheet

    var body: some View {
        switch sheet {
        case .add:
            if let add = model.addAccount { AddAccountSheet(model: add, app: model) }
        case .remove:
            if let removal = model.removal { RemoveSheet(model: removal, app: model) }
        case .importSetup:
            ImportSheet(model: model)
        case .rebuild:
            RebuildSheet(model: model)
        case .share:
            ShareSheet(model: model)
        case .bringIn:
            BringInSheet(model: model)
        case .undo:
            UndoSheet(model: model)
        case .backup:
            BackupSheet(backups: model.backups)
        case .restore:
            RestoreSheet(backups: model.backups)
        case .restoreText:
            RestoreTextSheet(backups: model.backups)
        case .rename:
            RenameSheet(model: model)
        case .tools:
            ToolsSheet(tools: model.tools)
        case .custom:
            if let custom = model.custom { custom.view }
        }
    }
}
