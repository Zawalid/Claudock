import AppKit
import SwiftUI

/// The CLAUDE.md editor: mono text without wrapping, line numbers in a gutter, headings in bold, list markers and
/// inline code toned down. Read only when the account reads Main's file.
struct MarkdownEditor: NSViewRepresentable {
    @Binding var text: String
    var readOnly: Bool
    /// Changes when the owner asked for the cursor to go to the editor (after a snippet).
    var focusRequest = 0
    @Environment(\.colorScheme) private var scheme

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> EditorScrollView {
        let scroll = EditorScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.masksToBounds = true

        let textView = NSTextView(usingTextLayoutManager: false)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.textContainerInset = NSSize(width: 4, height: 14)
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = []
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: 10_000_000, height: 10_000_000)
        textView.textContainer?.lineFragmentPadding = 0
        textView.delegate = context.coordinator
        scroll.documentView = textView
        scroll.editor = textView

        let ruler = LineNumberRuler(scrollView: scroll, orientation: .verticalRuler)
        ruler.clientView = textView
        ruler.ruleThickness = 46
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true

        context.coordinator.textView = textView
        context.coordinator.ruler = ruler
        context.coordinator.sync(text: text, readOnly: readOnly, scheme: scheme, force: true)
        return scroll
    }

    func updateNSView(_ scroll: EditorScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.sync(text: text, readOnly: readOnly, scheme: scheme, force: false)
        if focusRequest != coordinator.lastFocus {
            coordinator.lastFocus = focusRequest
            if let textView = coordinator.textView {
                textView.window?.makeFirstResponder(textView)
                textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownEditor
        weak var textView: NSTextView?
        weak var ruler: LineNumberRuler?
        var lastFocus = 0
        private var appliedScheme: ColorScheme?
        private var appliedReadOnly: Bool?
        private var applying = false

        init(_ parent: MarkdownEditor) { self.parent = parent }

        static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        static let bold = NSFont.monospacedSystemFont(ofSize: 13, weight: .bold)

        private var paragraph: NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = max(0, 22 - NSLayoutManager().defaultLineHeight(for: Self.font))
            return style
        }

        func sync(text: String, readOnly: Bool, scheme: ColorScheme, force: Bool) {
            guard let textView else { return }
            textView.isEditable = !readOnly
            textView.isSelectable = true
            var changed = force || appliedScheme != scheme || appliedReadOnly != readOnly
            if textView.string != text {
                applying = true
                textView.string = text
                applying = false
                changed = true
            }
            if changed {
                appliedScheme = scheme
                appliedReadOnly = readOnly
                restyle(readOnly: readOnly)
            }
            ruler?.update(font: Self.font, color: NSColor(Tone.faint).withAlphaComponent(0.8), paragraph: paragraph)
        }

        func textDidChange(_ notification: Notification) {
            guard !applying, let textView else { return }
            parent.text = textView.string
            restyle(readOnly: parent.readOnly)
            ruler?.needsDisplay = true
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertTab(_:)), textView.isEditable {
                textView.insertText("  ", replacementRange: textView.selectedRange())
                return true
            }
            return false
        }

        /// Colours the whole text again. The string is not touched.
        func restyle(readOnly: Bool) {
            guard let textView, let storage = textView.textStorage else { return }
            let base = NSColor(readOnly ? Tone.soft : Tone.text)
            let faint = NSColor(Tone.faint)
            let tile = NSColor(Tone.tile)
            let whole = NSRange(location: 0, length: storage.length)
            textView.typingAttributes = [.font: Self.font, .foregroundColor: base, .paragraphStyle: paragraph]
            textView.insertionPointColor = NSColor(Tone.text)
            textView.selectedTextAttributes = [.backgroundColor: NSColor(Tone.accentWash)]
            storage.beginEditing()
            storage.setAttributes([.font: Self.font, .foregroundColor: base, .paragraphStyle: paragraph], range: whole)
            let text = storage.string as NSString
            text.enumerateSubstrings(in: whole, options: [.byLines, .substringNotRequired]) { _, range, _, _ in
                let line = text.substring(with: range)
                if let hash = line.firstIndex(where: { $0 != "#" }), hash > line.startIndex, hash != line.endIndex, line[hash] == " ", line.distance(from: line.startIndex, to: hash) <= 6 {
                    storage.addAttribute(.font, value: Self.bold, range: range)
                    return
                }
                let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
                if let first = trimmed.first, first == "-" || first == "*", trimmed.dropFirst().first == " " {
                    let offset = line.distance(from: line.startIndex, to: trimmed.startIndex)
                    storage.addAttribute(.foregroundColor, value: faint, range: NSRange(location: range.location + offset, length: 1))
                }
                var search = line.startIndex
                while let open = line[search...].firstIndex(of: "`"), let close = line[line.index(after: open)...].firstIndex(of: "`") {
                    let start = line.distance(from: line.startIndex, to: open)
                    let length = line.distance(from: open, to: close) + 1
                    storage.addAttribute(.backgroundColor, value: tile, range: NSRange(location: range.location + start, length: length))
                    search = line.index(after: close)
                }
            }
            storage.endEditing()
            ruler?.needsDisplay = true
        }
    }
}

/// A scroll view that keeps the text view at least as large as itself, so a click below the last line still lands.
final class EditorScrollView: NSScrollView {
    weak var editor: NSTextView?

    override func layout() {
        super.layout()
        editor?.minSize = NSSize(width: 0, height: contentSize.height)
    }
}

/// The line numbers at the left of the editor, in grey, with no surface of their own.
final class LineNumberRuler: NSRulerView {
    private var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private var color = NSColor.secondaryLabelColor
    private var paragraph = NSParagraphStyle.default

    override var isOpaque: Bool { false }

    func update(font: NSFont, color: NSColor, paragraph: NSParagraphStyle) {
        self.font = font
        self.color = color
        self.paragraph = paragraph
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView = clientView as? NSTextView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let origin = textView.textContainerOrigin
        let visible = textView.visibleRect
        let text = textView.string as NSString
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)

        var number = 1
        var index = 0
        while index < min(characters.location, text.length) {
            let line = text.lineRange(for: NSRange(location: index, length: 0))
            number += 1
            index = NSMaxRange(line)
        }
        func draw(_ n: Int, at fragment: NSRect) {
            let y = fragment.minY + origin.y - visible.minY
            let label = NSAttributedString(string: "\(n)", attributes: attributes)
            let size = label.size()
            label.draw(at: NSPoint(x: ruleThickness - 10 - size.width, y: y))
        }
        var cursor = characters.location
        while cursor < NSMaxRange(characters), cursor < text.length {
            let lineRange = text.lineRange(for: NSRange(location: cursor, length: 0))
            let glyph = layout.glyphIndexForCharacter(at: lineRange.location)
            let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            draw(number, at: fragment)
            number += 1
            cursor = NSMaxRange(lineRange)
        }
        if text.length == 0 || text.hasSuffix("\n") {
            draw(number, at: layout.extraLineFragmentRect)
        }
    }
}
