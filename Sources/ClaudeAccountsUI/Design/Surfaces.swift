import AppKit
import SwiftUI

// Window glass, the dialog surface and a few shared pieces.

/// A real behind-window blur.
struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blending
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
    }
}

/// The window background: flat and opaque.
struct WindowGlass: View {
    var body: some View {
        Tone.shell.ignoresSafeArea()
    }
}

/// Makes the window transparent enough for the blur, with a transparent title bar that traffic lights sit in.
struct WindowChrome: NSViewRepresentable {
    var solid: Bool

    func makeNSView(context: Context) -> NSView {
        ChromeView()
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? ChromeView)?.solid = solid
    }

    private final class ChromeView: NSView {
        var solid = false { didSet { apply() } }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        private func apply() {
            guard let window else { return }
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            window.isMovableByWindowBackground = true
            window.isOpaque = true
            window.backgroundColor = NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 0.106, green: 0.106, blue: 0.118, alpha: 1) : NSColor(srgbRed: 0.984, green: 0.984, blue: 0.988, alpha: 1)
            }
        }
    }
}

/// A dialog: a solid raised surface with a hairline and a soft shadow.
struct SheetSurface: ViewModifier {
    var radius: CGFloat = Metrics.sheetRadius

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                shape.fill(Tone.sheetTint)
                    .shadow(color: .black.opacity(0.45), radius: 28, y: 14)
            }
            .overlay { shape.strokeBorder(Tone.line, lineWidth: 1).allowsHitTesting(false) }
    }
}

extension View {
    func sheetSurface(radius: CGFloat = Metrics.sheetRadius) -> some View {
        modifier(SheetSurface(radius: radius))
    }
}

/// A rounded panel that holds rows inside a dialog.
struct RowPanel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .padding(3)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Tone.row))
    }
}

/// A faint divider between two rows.
struct FaintDivider: View {
    var body: some View {
        Rectangle().fill(Tone.line).frame(height: 1)
    }
}
