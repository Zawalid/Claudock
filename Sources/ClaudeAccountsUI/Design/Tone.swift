import AppKit
import SwiftUI

/// One colour that follows the effective appearance. Both sides are plain sRGB values with an alpha.
struct Shade: Sendable {
    var hex: UInt32
    var alpha: Double = 1

    var nsColor: NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

extension Color {
    /// A colour with one value in dark appearance and another in light.
    init(dark: Shade, light: Shade) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? dark.nsColor : light.nsColor
        })
    }

    init(hex: UInt32, alpha: Double = 1) {
        self.init(nsColor: Shade(hex: hex, alpha: alpha).nsColor)
    }
}

/// The design tokens of the interface (BUILD-BRIEF section 2). Surfaces are told apart by tone, not by strokes.
/// Primary accent is the only action colour; colour otherwise belongs to accounts.
enum Tone {
    // Accent: Claude's clay orange.
    static let accent = Color(hex: 0xD97757)
    static let accentInk = Color(hex: 0x1F0D05)
    static let accentLine = Color(dark: Shade(hex: 0xE88A6A), light: Shade(hex: 0xC0603F))
    static let accentWash = Color(dark: Shade(hex: 0xD97757, alpha: 0.15), light: Shade(hex: 0xD97757, alpha: 0.14))

    // Window: flat and opaque. Hierarchy comes from type, space and tone, never from glass or gradients.
    static let shell = Color(dark: Shade(hex: 0x1B1B1E), light: Shade(hex: 0xFBFBFC))
    static let sidebar = Color(dark: Shade(hex: 0x212124), light: Shade(hex: 0xF1F1F3))
    static let frost = Color(dark: Shade(hex: 0x27272B), light: Shade(hex: 0xFFFFFF))
    static let sheetTint = Color(dark: Shade(hex: 0x27272B), light: Shade(hex: 0xFFFFFF))
    static let solid = Color(dark: Shade(hex: 0x27272B), light: Shade(hex: 0xFFFFFF))
    static let sheen = Color.clear
    static let rimTop = Color(dark: Shade(hex: 0xFFFFFF, alpha: 0.10), light: Shade(hex: 0x000000, alpha: 0.08))
    static let rimBottom = Color(dark: Shade(hex: 0xFFFFFF, alpha: 0.10), light: Shade(hex: 0x000000, alpha: 0.08))
    static let shadow = Color(dark: Shade(hex: 0x000000, alpha: 0.30), light: Shade(hex: 0x000000, alpha: 0.12))

    // Surfaces that stand on the window.
    static let desk = Color(dark: Shade(hex: 0x000000, alpha: 0.18), light: Shade(hex: 0x000000, alpha: 0.03))
    /// A raised surface: a banner, a detail panel, a form.
    static let row = Color(dark: Shade(hex: 0x27272B), light: Shade(hex: 0xF0F0F2))
    static let rowHover = Color(dark: Shade(hex: 0x2E2E33), light: Shade(hex: 0xE7E7EB))
    /// Tiles at rest, icon tiles, field backgrounds, track of a segmented control.
    static let tile = Color(dark: Shade(hex: 0xFFFFFF, alpha: 0.055), light: Shade(hex: 0x000000, alpha: 0.045))
    static let hover = Color(dark: Shade(hex: 0xFFFFFF, alpha: 0.04), light: Shade(hex: 0x000000, alpha: 0.035))
    static let chosen = Color(dark: Shade(hex: 0xFFFFFF, alpha: 0.09), light: Shade(hex: 0x000000, alpha: 0.07))
    static let line = Color(dark: Shade(hex: 0xFFFFFF, alpha: 0.07), light: Shade(hex: 0x000000, alpha: 0.075))
    static let lineStrong = Color(dark: Shade(hex: 0xFFFFFF, alpha: 0.13), light: Shade(hex: 0x000000, alpha: 0.13))
    /// A raised segment and a hovered capsule.
    static let thumb = Color(dark: Shade(hex: 0x2E2E33), light: Shade(hex: 0xFFFFFF))
    static let capsuleHover = Color(dark: Shade(hex: 0xFFFFFF, alpha: 0.12), light: Shade(hex: 0x000000, alpha: 0.10))

    // Text.
    static let text = Color(dark: Shade(hex: 0xEDEDF0), light: Shade(hex: 0x1C1C1F))
    static let soft = Color(dark: Shade(hex: 0x9D9DA7), light: Shade(hex: 0x5F5F69))
    static let faint = Color(dark: Shade(hex: 0x6E6E78), light: Shade(hex: 0x8E8E98))

    // State.
    static let fine = Color(dark: Shade(hex: 0x56D1A7), light: Shade(hex: 0x12835D))
    /// Behind the words a search found.
    static let mark = Color(dark: Shade(hex: 0xF0B25A, alpha: 0.30), light: Shade(hex: 0xF0B25A, alpha: 0.40))
    static let warn = Color(dark: Shade(hex: 0xF0B25A), light: Shade(hex: 0xB8700F))
    static let danger = Color(dark: Shade(hex: 0xFF6B5E), light: Shade(hex: 0xD9402F))
    static let info = Color(dark: Shade(hex: 0x7FA8FF), light: Shade(hex: 0x2F63D8))
    /// Fill of the danger key (white text on it).
    static let dangerFill = Color(dark: Shade(hex: 0xFF6B5E), light: Shade(hex: 0xC2382B))
    static let warnWash = Color(dark: Shade(hex: 0xF0B25A, alpha: 0.10), light: Shade(hex: 0xB8700F, alpha: 0.09))
    static let dangerWash = Color(dark: Shade(hex: 0xFF6B5E, alpha: 0.11), light: Shade(hex: 0xD9402F, alpha: 0.08))
    static let fineWash = Color(dark: Shade(hex: 0x56D1A7, alpha: 0.11), light: Shade(hex: 0x12835D, alpha: 0.09))

    // Account colours, circle fill. Colour identifies an account and nothing else.
    static let cobalt = Color(dark: Shade(hex: 0x6F94EE), light: Shade(hex: 0x3D6CE6))
    static let jade = Color(dark: Shade(hex: 0x46C0AA), light: Shade(hex: 0x1C8F7A))
    static let violet = Color(dark: Shade(hex: 0xA58DF2), light: Shade(hex: 0x7A5AD8))
    static let rose = Color(dark: Shade(hex: 0xEA7FA6), light: Shade(hex: 0xCC4F7E))
    static let graphite = Color(dark: Shade(hex: 0x7F8796), light: Shade(hex: 0x646B78))
}

/// Radii and sizes of the shape language.
enum Metrics {
    static let sidebarWidth: CGFloat = 232
    static let pageWidth: CGFloat = 1000
    static let stageRadius: CGFloat = 12
    static let rowRadius: CGFloat = 8
    static let sheetRadius: CGFloat = 14
}

/// The motion of the interface: short, ease-out, and none when Reduce Motion is on.
enum Motion {
    static let quick = Animation.easeOut(duration: 0.12)
    static let standard = Animation.easeOut(duration: 0.16)
    static let sheet = Animation.easeOut(duration: 0.22)
}

private struct SolidSurfacesKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Opaque cards instead of frosted ones: the Settings switch, or Reduce Transparency.
    var solidSurfaces: Bool {
        get { self[SolidSurfacesKey.self] }
        set { self[SolidSurfacesKey.self] = newValue }
    }
}

private struct ModalBackdropKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The window behind an open dialog. Its controls are switched off so keys and Tab cannot reach them, but they keep
    /// their normal look under the veil.
    var modalBackdrop: Bool {
        get { self[ModalBackdropKey.self] }
        set { self[ModalBackdropKey.self] = newValue }
    }
}

/// Dims a control that is switched off, except behind a dialog.
struct DisabledLook: ViewModifier {
    var amount: Double
    @Environment(\.isEnabled) private var enabled
    @Environment(\.modalBackdrop) private var backdrop

    func body(content: Content) -> some View {
        content.opacity(enabled || backdrop ? 1 : amount)
    }
}

extension View {
    func disabledLook(_ amount: Double = 0.4) -> some View {
        modifier(DisabledLook(amount: amount))
    }
}
