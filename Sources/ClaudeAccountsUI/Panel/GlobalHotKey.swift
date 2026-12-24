import AppKit
import Carbon.HIToolbox

/// The keys that open the session panel from any app, or none.
public enum PanelShortcut: Equatable, Sendable {
    case off
    /// The key by its place on the keyboard, Carbon's modifier bits, and what is printed on the key.
    case keys(code: UInt32, modifiers: UInt32, name: String)

    static let key = "panelShortcut"
    static let standard = PanelShortcut.keys(code: UInt32(kVK_ANSI_K), modifiers: UInt32(optionKey | cmdKey), name: "K")

    public static var current: PanelShortcut {
        UserDefaults.standard.string(forKey: key).flatMap(PanelShortcut.init(stored:)) ?? standard
    }

    init?(stored: String) {
        switch stored {
        case "off": self = .off
        // How the first version kept its three choices.
        case "optionCommandK": self = .standard
        case "controlCommandK": self = .keys(code: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | cmdKey), name: "K")
        case "controlOptionSpace": self = .keys(code: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), name: "Space")
        default:
            let parts = stored.split(separator: " ", maxSplits: 2).map(String.init)
            guard parts.count == 3, let code = UInt32(parts[0]), let modifiers = UInt32(parts[1]) else { return nil }
            self = .keys(code: code, modifiers: modifiers, name: parts[2])
        }
    }

    var stored: String {
        guard case .keys(let code, let modifiers, let name) = self else { return "off" }
        return "\(code) \(modifiers) \(name)"
    }

    /// The order macOS writes them in.
    private static let marks: [(flag: NSEvent.ModifierFlags, bit: Int, mark: String)] = [
        (.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘"),
    ]

    var title: String {
        guard case .keys(_, let modifiers, let name) = self else { return "Off" }
        return Self.marks.filter { modifiers & UInt32($0.bit) != 0 }.map(\.mark).joined() + name
    }

    var combination: (keyCode: UInt32, modifiers: UInt32)? {
        guard case .keys(let code, let modifiers, _) = self else { return nil }
        return (code, modifiers)
    }

    // MARK: Recording

    /// What a key pressed while choosing the shortcut comes to.
    enum Recorded: Equatable {
        case set(PanelShortcut)
        /// Keep what was there.
        case cancel
        case refused(String)
    }

    private static let functionKeys: [UInt16: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19",
    ]

    /// Keys that type nothing to show, and the number keys, which type signs on some keyboards.
    private static let namedKeys: [UInt16: String] = [
        49: "Space", 36: "↩", 76: "⌅", 48: "⇥", 51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑",
        115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
        18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0",
    ]

    /// `character` is what the key types with nothing held, on the keyboard in use.
    static func record(keyCode: UInt16, flags: NSEvent.ModifierFlags, character: String?) -> Recorded {
        let held = flags.intersection([.control, .option, .shift, .command])
        if held.isEmpty {
            if keyCode == 53 { return .cancel }
            if keyCode == 51 || keyCode == 117 { return .set(.off) }
        }
        let function = functionKeys[keyCode]
        let name = (function ?? namedKeys[keyCode] ?? character?.uppercased() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Keys with no sign of their own type control codes or codes from Apple's private range.
        let shows = name.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) }
        guard !name.isEmpty, shows else { return .refused("That key cannot be used.") }
        if function == nil, held.isDisjoint(with: [.control, .option, .command]) { return .refused("Add ⌘, ⌥ or ⌃ to it.") }
        let modifiers = marks.filter { held.contains($0.flag) }.reduce(0) { $0 | UInt32($1.bit) }
        let shortcut = PanelShortcut.keys(code: UInt32(keyCode), modifiers: modifiers, name: name)
        // Command and one key belongs to the app in front. Command Space is the one launchers use.
        if held == .command, function == nil, keyCode != 49 {
            return .refused("\(shortcut.title) belongs to the app you are in. Add ⌥, ⌃ or ⇧.")
        }
        return .set(shortcut)
    }
}

/// One hot key registered with the system. It needs no permission: the system only tells the app when exactly these
/// keys are pressed, and nothing else that is typed.
@MainActor
final class GlobalHotKey {
    var pressed: () -> Void = {}
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func register(keyCode: UInt32, modifiers: UInt32) -> Bool {
        unregister()
        if handler == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let callback: EventHandlerUPP = { _, _, data in
                guard let data else { return noErr }
                let address = Int(bitPattern: data)
                // Carbon delivers this on the main thread.
                MainActor.assumeIsolated {
                    guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return }
                    Unmanaged<GlobalHotKey>.fromOpaque(pointer).takeUnretainedValue().pressed()
                }
                return noErr
            }
            InstallEventHandler(
                GetApplicationEventTarget(), callback, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler
            )
        }
        // "CLDK", so the event can be told from anyone else's.
        let id = EventHotKeyID(signature: 0x434C444B, id: 1)
        let status = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &reference)
        return status == noErr && reference != nil
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
    }
}
