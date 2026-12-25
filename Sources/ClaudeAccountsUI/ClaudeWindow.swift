import AppKit
import ApplicationServices
import ClaudeAccountsCore

/// The message box of the desktop app, reached the way a screen reader reaches it: read, filled, and its own Send
/// button pressed. No keystrokes and no clipboard. Tests pass a made-up one; only the real app passes `.system`.
public struct ClaudeWindow: Sendable {
    /// Whether macOS lets this app use it. When not, macOS's own question is shown.
    public var allowed: @MainActor @Sendable () -> Bool
    /// What the copy with this process id shows, as far as these desktop sessions go. Nil when it cannot be read.
    public var look: @Sendable (_ pid: Int32, _ records: Set<String>) async -> ReplyScreen?
    public var write: @Sendable (_ text: String, _ pid: Int32, _ records: Set<String>) async -> Void
    public var press: @Sendable (_ pid: Int32, _ records: Set<String>) async -> Void
    /// The app in front.
    public var front: @MainActor @Sendable () -> Int32?
    public var bringForward: @MainActor @Sendable (_ pid: Int32) -> Void

    public init(
        allowed: @escaping @MainActor @Sendable () -> Bool,
        look: @escaping @Sendable (Int32, Set<String>) async -> ReplyScreen?,
        write: @escaping @Sendable (String, Int32, Set<String>) async -> Void,
        press: @escaping @Sendable (Int32, Set<String>) async -> Void,
        front: @escaping @MainActor @Sendable () -> Int32?,
        bringForward: @escaping @MainActor @Sendable (Int32) -> Void
    ) {
        self.allowed = allowed; self.look = look; self.write = write; self.press = press
        self.front = front; self.bringForward = bringForward
    }

    /// Nothing is read and nothing is ever sent.
    public static let none = ClaudeWindow(
        allowed: { false }, look: { _, _ in nil }, write: { _, _, _ in }, press: { _, _ in }, front: { nil }, bringForward: { _ in }
    )

    public static let system = ClaudeWindow(
        allowed: { AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) },
        look: { pid, records in await ClaudeElements.look(pid, records) },
        write: { text, pid, records in await ClaudeElements.write(text, pid, records) },
        press: { pid, records in await ClaudeElements.press(pid, records) },
        front: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        bringForward: { pid in
            _ = AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXFrontmost" as CFString, true as CFBoolean)
        }
    )
}

/// The app's accessibility tree. The labels looked for are the ones the desktop app writes: "Prompt" on its
/// message box and "Send" on the button beside it. Each call reads the window again, away from the main actor.
private enum ClaudeElements {
    private struct Window {
        /// The message boxes of the window showing one of the sessions, each with the elements above it.
        var boxes: [(box: AXUIElement, above: [AXUIElement])]
    }

    @concurrent
    static func look(_ pid: Int32, _ records: Set<String>) async -> ReplyScreen? {
        let app = application(pid)
        // The app builds its tree for other apps only once asked, which takes a moment the first time.
        for attempt in 0..<8 {
            guard let windows = value(app, "AXWindows") as? [AXUIElement] else { return nil }
            var addresses = 0
            for window in windows {
                let seen = read(window, records, addresses: &addresses)
                guard let seen else { continue }
                guard seen.boxes.count == 1, let only = seen.boxes.first else {
                    return ReplyScreen(shows: true, boxes: seen.boxes.count)
                }
                return ReplyScreen(shows: true, boxes: 1, text: held(only.box), canSend: send(beside: only.above) != nil)
            }
            if addresses > 0 || windows.isEmpty || attempt == 7 { break }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return ReplyScreen(shows: false)
    }

    @concurrent
    static func write(_ text: String, _ pid: Int32, _ records: Set<String>) async {
        guard let only = box(pid, records) else { return }
        // Emptied first, then written: the order the send was tried with.
        _ = AXUIElementSetAttributeValue(only.box, "AXValue" as CFString, "" as CFString)
        if !text.isEmpty { _ = AXUIElementSetAttributeValue(only.box, "AXValue" as CFString, text as CFString) }
    }

    @concurrent
    static func press(_ pid: Int32, _ records: Set<String>) async {
        guard let only = box(pid, records), let button = send(beside: only.above) else { return }
        _ = AXUIElementPerformAction(button, "AXPress" as CFString)
    }

    private static func application(_ pid: Int32) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 3)
        _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, true as CFBoolean)
        return app
    }

    /// The only message box of the window showing one of the sessions.
    private static func box(_ pid: Int32, _ records: Set<String>) -> (box: AXUIElement, above: [AXUIElement])? {
        var addresses = 0
        for window in value(application(pid), "AXWindows") as? [AXUIElement] ?? [] {
            guard let seen = read(window, records, addresses: &addresses) else { continue }
            return seen.boxes.count == 1 ? seen.boxes.first : nil
        }
        return nil
    }

    /// Nil when the window does not show one of the sessions. `addresses` counts the pages seen, so an app whose
    /// tree is not there yet can be told from one showing something else.
    private static func read(_ window: AXUIElement, _ records: Set<String>, addresses: inout Int) -> Window? {
        var shows = false
        var boxes: [(AXUIElement, [AXUIElement])] = []
        walk(window) { element, above in
            switch value(element, "AXRole") as? String {
            case "AXWebArea":
                guard let url = value(element, "AXURL") as? URL else { return }
                addresses += 1
                if showsSession(url, among: records) { shows = true }
            case "AXTextArea":
                if value(element, "AXDescription") as? String == "Prompt" { boxes.append((element, above)) }
            default:
                break
            }
        }
        return shows ? Window(boxes: boxes) : nil
    }

    /// What the box holds; empty when that is only its hint.
    private static func held(_ box: AXUIElement) -> String {
        let text = (value(box, "AXValue") as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hint = (value(box, "AXPlaceholderValue") as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text == hint ? "" : text
    }

    /// The Send button of the box's own toolbar, when it can be pressed.
    private static func send(beside above: [AXUIElement]) -> AXUIElement? {
        for ancestor in above.reversed() {
            var buttons: [AXUIElement] = []
            walk(ancestor) { element, _ in
                let role = value(element, "AXRole") as? String
                if role == "AXButton" || role == "AXPopUpButton" { buttons.append(element) }
            }
            // The nearest group with a few buttons is the toolbar. Further out are other parts of the window.
            guard buttons.count >= 3 else { continue }
            return buttons.first {
                value($0, "AXDescription") as? String == "Send" && value($0, "AXEnabled") as? Bool == true
            }
        }
        return nil
    }

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var found: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &found) == .success ? found : nil
    }

    /// Every element under `root` with the ones above it, up to a size no real window reaches.
    private static func walk(_ root: AXUIElement, _ visit: (AXUIElement, [AXUIElement]) -> Void) {
        var stack: [(AXUIElement, [AXUIElement])] = [(root, [])]
        var seen = 0
        while let (element, above) = stack.popLast(), seen < 40_000 {
            seen += 1
            visit(element, above)
            guard above.count < 80, let children = value(element, "AXChildren") as? [AXUIElement] else { continue }
            for child in children { stack.append((child, above + [element])) }
        }
    }
}
