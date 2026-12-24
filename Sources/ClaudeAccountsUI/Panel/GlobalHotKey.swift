import AppKit
import Carbon.HIToolbox

/// The key combination that opens the session panel from any app.
public enum PanelShortcut: String, CaseIterable, Sendable {
    case optionCommandK, controlCommandK, controlOptionSpace, off

    static let key = "panelShortcut"

    public static var current: PanelShortcut {
        UserDefaults.standard.string(forKey: key).flatMap(PanelShortcut.init(rawValue:)) ?? .optionCommandK
    }

    var title: String {
        switch self {
        case .optionCommandK: return "⌥⌘K"
        case .controlCommandK: return "⌃⌘K"
        case .controlOptionSpace: return "⌃⌥Space"
        case .off: return "Off"
        }
    }

    var combination: (keyCode: UInt32, modifiers: UInt32)? {
        switch self {
        case .optionCommandK: return (UInt32(kVK_ANSI_K), UInt32(optionKey | cmdKey))
        case .controlCommandK: return (UInt32(kVK_ANSI_K), UInt32(controlKey | cmdKey))
        case .controlOptionSpace: return (UInt32(kVK_Space), UInt32(controlKey | optionKey))
        case .off: return nil
        }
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
