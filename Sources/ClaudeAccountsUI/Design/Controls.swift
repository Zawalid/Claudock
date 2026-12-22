import SwiftUI

// The buttons and controls of the interface. Each has hover, pressed, disabled and keyboard focus.

/// The focus ring of every control: the accent line colour, 2 pt, outside the shape.
private struct FocusRing<S: InsettableShape>: ViewModifier {
    var shape: S
    var active: Bool

    func body(content: Content) -> some View {
        content.overlay {
            if active {
                shape.inset(by: -2).stroke(Tone.accentLine, lineWidth: 2)
            }
        }
    }
}

extension View {
    fileprivate func focusRing<S: InsettableShape>(_ shape: S, active: Bool) -> some View {
        modifier(FocusRing(shape: shape, active: active))
    }
}

/// The one primary action of a screen: a flat capsule in the accent colour with dark ink. Pressed scales to 0.97 and
/// darkens. `small` is the 32 pt key of dialogs; `danger` uses the danger colour with white text.
struct KeyButtonStyle: ButtonStyle {
    var small = false
    var danger = false

    func makeBody(configuration: Configuration) -> some View {
        KeyBody(configuration: configuration, small: small, danger: danger)
    }

    private struct KeyBody: View {
        let configuration: ButtonStyleConfiguration
        let small: Bool
        let danger: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: small ? 13 : 13.5, weight: .semibold))
                .foregroundStyle(danger ? Color.white : Tone.accentInk)
                .padding(.horizontal, small ? 13 : 18)
                .frame(height: small ? 28 : 34)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(danger ? Tone.dangerFill : Tone.accent))
                .brightness(configuration.isPressed ? -0.06 : (hovering && enabled ? 0.07 : 0))
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                  .disabledLook(0.4)
                .focusRing(RoundedRectangle(cornerRadius: 7, style: .continuous), active: focused)
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : Motion.quick, value: configuration.isPressed)
        }
    }
}

/// The secondary button: a chosen-tone capsule, 30 pt high (26 pt small).
struct CapsuleButtonStyle: ButtonStyle {
    var small = false
    var danger = false

    func makeBody(configuration: Configuration) -> some View {
        CapsuleBody(configuration: configuration, small: small, danger: danger)
    }

    private struct CapsuleBody: View {
        let configuration: ButtonStyleConfiguration
        let small: Bool
        let danger: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: small ? 12 : 13, weight: .semibold))
                .foregroundStyle(danger ? Tone.danger : Tone.text)
                .padding(.horizontal, small ? 10 : 12)
                .frame(height: small ? 24 : 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering && enabled ? Tone.capsuleHover : Tone.tile))
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .disabledLook(0.38)
                .focusRing(RoundedRectangle(cornerRadius: 7, style: .continuous), active: focused)
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : Motion.quick, value: configuration.isPressed)
        }
    }
}

extension ButtonStyle where Self == KeyButtonStyle {
    static var key: KeyButtonStyle { KeyButtonStyle() }
    static var keySmall: KeyButtonStyle { KeyButtonStyle(small: true) }
    static var keyDanger: KeyButtonStyle { KeyButtonStyle(small: true, danger: true) }
}

extension ButtonStyle where Self == CapsuleButtonStyle {
    static var capsule: CapsuleButtonStyle { CapsuleButtonStyle() }
    static var capsuleSmall: CapsuleButtonStyle { CapsuleButtonStyle(small: true) }
    static var capsuleDanger: CapsuleButtonStyle { CapsuleButtonStyle(small: true, danger: true) }
}

/// Why a control is off: shown as its help text and read by VoiceOver.
extension View {
    func reason(_ text: String?) -> some View {
        help(text ?? "")
            .accessibilityHint(text ?? "")
    }
}

/// The 34 by 20 switch, accent when on.
struct AccentSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        SwitchBody(configuration: configuration)
    }

    private struct SwitchBody: View {
        let configuration: ToggleStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Button {
                configuration.isOn.toggle()
            } label: {
                Capsule()
                    .fill(configuration.isOn ? Tone.accent : Tone.chosen)
                    .frame(width: 34, height: 20)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 16, height: 16)
                            .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                            .padding(2)
                    }
                    .focusRing(Capsule(), active: focused)
                    .animation(reduceMotion ? nil : Motion.standard, value: configuration.isOn)
                    .disabledLook(0.4)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
            }
        }
    }
}

/// A 16 pt checkbox with a label, accent when on.
struct CheckStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        CheckBody(configuration: configuration)
    }

    private struct CheckBody: View {
        let configuration: ToggleStyleConfiguration
        @Environment(\.isFocused) private var focused

        var body: some View {
            Button {
                configuration.isOn.toggle()
            } label: {
                HStack(alignment: .top, spacing: 9) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(configuration.isOn ? Tone.accent : Tone.chosen)
                        .frame(width: 16, height: 16)
                        .overlay {
                            if configuration.isOn {
                                Symbol(Glyph.check, size: 9).foregroundStyle(Tone.accentInk)
                            }
                        }
                        .focusRing(RoundedRectangle(cornerRadius: 5, style: .continuous), active: focused)
                        .padding(.top, 1)
                    configuration.label
                        .font(.system(size: 12.5))
                        .foregroundStyle(Tone.text)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
            }
        }
    }
}

extension ToggleStyle where Self == AccentSwitchStyle {
    static var accentSwitch: AccentSwitchStyle { AccentSwitchStyle() }
}

extension ToggleStyle where Self == CheckStyle {
    static var check: CheckStyle { CheckStyle() }
}

/// Pressed scales to 0.97 and nothing else.
struct PressScale: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : Motion.quick, value: configuration.isPressed)
    }
}

/// An inset field: a tone fill with no stroke, an accent ring while focused.
struct InsetField: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Tone.desk))
            .focused($focused)
            .focusRing(RoundedRectangle(cornerRadius: 9, style: .continuous), active: focused)
    }
}

extension View {
    func insetField() -> some View {
        modifier(InsetField())
    }
}

/// A command shown in mono that copies itself when pressed.
struct CommandChip: View {
    var text: String
    var onCopy: (() -> Void)?
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            onCopy?()
            Task {
                try? await Task.sleep(for: .seconds(1.4))
                copied = false
            }
        } label: {
            HStack(spacing: 7) {
                Text(text)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Tone.text)
                    .lineLimit(1)
                    .fixedSize()
                Symbol(copied ? Glyph.check : Glyph.copy, size: 11)
                    .foregroundStyle(Tone.soft)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Tone.capsuleHover : Tone.chosen))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Copy \(text)")
        .accessibilityLabel("Copy \(text)")
    }
}
