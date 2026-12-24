import SwiftUI
import ClaudeAccountsCore

/// The colours of the session panel, as the approved mock-up gives them.
enum PanelInk {
    private static func both(_ dark: UInt32, _ darkAlpha: Double, _ light: UInt32, _ lightAlpha: Double) -> Color {
        Color(dark: Shade(hex: dark, alpha: darkAlpha), light: Shade(hex: light, alpha: lightAlpha))
    }

    static let text = both(0xF4F4F5, 1, 0x161618, 1)
    static let dim = both(0xFFFFFF, 0.56, 0x000000, 0.56)
    static let faint = both(0xFFFFFF, 0.39, 0x000000, 0.42)
    static let hair = both(0xFFFFFF, 0.075, 0x000000, 0.09)
    static let sel = both(0xFFFFFF, 0.095, 0x000000, 0.075)
    static let hover = both(0xFFFFFF, 0.045, 0x000000, 0.035)
    static let card = both(0xFFFFFF, 0.045, 0x000000, 0.032)
    static let cardLine = both(0xFFFFFF, 0.075, 0x000000, 0.075)
    /// Laid over the blur of what is behind the window.
    static let glass = both(0x17171A, 0.78, 0xF6F6F8, 0.80)
    static let float = both(0x27272A, 0.94, 0xFFFFFF, 0.95)
    static let menu = both(0x212124, 0.97, 0xFAFAFB, 0.98)
    static let rimTop = both(0xFFFFFF, 0.26, 0xFFFFFF, 0.95)
    static let rimLow = both(0xFFFFFF, 0.085, 0x000000, 0.09)
    static let cap = both(0xFFFFFF, 0.16, 0x000000, 0.13)
    static let capFill = both(0xFFFFFF, 0.035, 0x000000, 0.02)
    static let orange = both(0xFFA04D, 1, 0xB35700, 1)
    static let green = both(0x3FD37A, 1, 0x1C8A43, 1)
    /// On top of the orange disc.
    static let onOrange = both(0x241303, 1, 0xFFFFFF, 1)

    private static let hues: [(UInt32, UInt32)] = [
        (0x2EC4B6, 0x0D6F66), (0xF2B84B, 0x8A5D06), (0xEC6FA9, 0xA82A66), (0x55B6F2, 0x17679C),
        (0xA78BFA, 0x6341C4), (0xA8CC5A, 0x56730F), (0xFF7A6B, 0xBB3626), (0xD483E0, 0x8C3A9A),
    ]

    /// Each project's colour, from the menu bar's, darker on a light panel.
    static func projects(_ names: [String]) -> [String: Color] {
        MenuBarHue.indices(names).mapValues { both(hues[$0 % hues.count].0, 1, hues[$0 % hues.count].1, 1) }
    }
}

struct PanelKeycaps: View {
    var keys: [String]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(keys, id: \.self) { key in
                Text(key)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(PanelInk.dim)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 20, minHeight: 20, maxHeight: 20)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(PanelInk.capFill))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(PanelInk.cap, lineWidth: 1))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The sign of a session's state.
struct PanelMark: View {
    var state: PanelState
    var size: CGFloat = 18
    /// How far along its plan is; without one, a working session just turns.
    var progress: Double?
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        mark
            .frame(width: 18, height: 18)
            .scaleEffect(size / 18)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var mark: some View {
        switch state {
        case .permission, .question:
            ZStack {
                Circle().fill(PanelInk.orange).frame(width: 16, height: 16)
                Image(systemName: state == .question ? "questionmark" : "exclamationmark")
                    .font(.system(size: 9.5, weight: .heavy))
                    .foregroundStyle(PanelInk.onOrange)
            }
        case .working:
            ZStack {
                Circle().stroke(PanelInk.cap, lineWidth: 2)
                if let progress {
                    Circle().trim(from: 0, to: progress).stroke(PanelInk.text, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                } else {
                    turning(every: 0.95) {
                        Circle().trim(from: 0, to: 0.25).stroke(PanelInk.text, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    }
                }
            }
            .frame(width: 13.2, height: 13.2)
        case .background:
            turning(every: 5) {
                Circle().stroke(PanelInk.dim, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: [3.2, 3.7]))
            }
            .frame(width: 13.2, height: 13.2)
        case .finished:
            ZStack {
                Circle().fill(PanelInk.green.opacity(0.17)).frame(width: 16, height: 16)
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(PanelInk.green)
            }
        case .idle, .closed:
            Circle().stroke(PanelInk.faint, lineWidth: 1.6).frame(width: 8.8, height: 8.8)
        }
    }

    private func turning<Content: View>(every seconds: Double, @ViewBuilder _ content: () -> Content) -> some View {
        let shape = content()
        return TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still)) { timeline in
            let turn = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: seconds) / seconds
            shape.rotationEffect(.degrees(still ? 0 : turn * 360 - 90))
        }
    }
}
