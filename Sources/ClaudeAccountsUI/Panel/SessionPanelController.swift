import AppKit
import SwiftUI

/// The panel's window: a borderless glass panel that takes the keyboard without bringing the app forward, and closes
/// when something else is clicked. While it is open the running sessions are read every second.
@MainActor
final class SessionPanelController: NSObject, NSWindowDelegate {
    private final class Window: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    private let app: AppModel
    private let state: SessionPanelModel
    private var window: Window?
    private var monitor: Any?
    private var watch: Task<Void, Never>?
    private var count: Task<Void, Never>?
    private var numbers: Task<Void, Never>?
    private let hotKey = GlobalHotKey()
    private let hud = PanelHUD()

    init(app: AppModel) {
        self.app = app
        state = SessionPanelModel(app: app)
        super.init()
        state.dismiss = { [weak self] in self?.close() }
        state.acted = { [weak self] in self?.speak(since: self?.app.toast) }
        state.announce = { [weak self] text in self?.hud.show(text) }
        // Not into the box: it can come back while something else is being typed, and a Return there would send.
        state.reopen = { [weak self] id in self?.show(on: id) }
    }

    /// Puts the shortcut in place and starts counting the sessions that wait, for the menu bar.
    func start() {
        hotKey.pressed = { [weak self] in self?.toggle() }
        useShortcut(app.workspace.settings.panelShortcut)
        app.workspace.settings.shortcutChanged = { [weak self] shortcut in self?.useShortcut(shortcut) }
        count?.cancel()
        count = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                // The panel reads for itself while it is open.
                let counted = app.showsMenuBarItem && app.workspace.settings.showsWaiting
                if counted || app.workspace.settings.sessionAlerts != .off, !isOpen { await app.live.read() }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
        }
    }

    private func useShortcut(_ shortcut: PanelShortcut) {
        hotKey.unregister()
        app.workspace.settings.shortcutProblem = nil
        guard let combination = shortcut.combination else { return }
        if !hotKey.register(keyCode: combination.keyCode, modifiers: combination.modifiers) {
            app.workspace.settings.shortcutProblem = "\(shortcut.title) is taken by another app. Choose another."
        }
    }

    var isOpen: Bool { window != nil }

    func toggle() {
        if isOpen { close() } else { show() }
    }

    /// Opens the panel with one conversation chosen.
    func show(on conversation: String) {
        show()
        state.reveal(conversation)
    }

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = make()
        hud.hide()
        state.opened()
        place(window)
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        window.invalidateShadow()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.11
            window.animator().alphaValue = 1
        }
        listen()
        watch?.cancel()
        watch = Task { [weak self] in
            // What runs comes first; limits and older conversations can follow.
            await self?.app.live.read()
            self?.state.refreshed()
            Task { [weak self] in
                await self?.app.refreshForPanel()
                self?.state.listed()
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                await app.live.read()
                state.refreshed()
            }
        }
    }

    func close() {
        watch?.cancel()
        watch = nil
        numbers?.cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard let closing = window else { return }
        // A new window each time: nothing of the panel keeps drawing while it is away.
        window = nil
        closing.delegate = nil
        closing.orderOut(nil)
        Task { closing.contentView = nil }
    }

    func windowDidResignKey(_ notification: Notification) {
        close()
    }

    private func make() -> Window {
        let size = SessionPanelView.size
        let window = Window(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.isFloatingPanel = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.delegate = self

        window.contentView = Self.content(state)
        self.window = window
        return window
    }

    /// The blur with the panel drawn on it.
    static func content(_ state: SessionPanelModel) -> NSView {
        let size = SessionPanelView.size
        let glass = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        glass.material = .popover
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.maskImage = mask(radius: SessionPanelView.radius)
        let host = NSHostingView(rootView: SessionPanelView(state: state))
        host.frame = glass.bounds
        host.autoresizingMask = [.width, .height]
        glass.addSubview(host)
        return glass
    }

    /// A stretchable rounded shape, so the blur behind the window has the panel's corners.
    private static func mask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    /// On the screen the pointer is on, in the upper part of it.
    private func place(_ window: NSWindow) {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let size = SessionPanelView.size
        let spare = max(0, area.height - size.height)
        window.setFrame(
            NSRect(x: (area.midX - size.width / 2).rounded(), y: (area.maxY - spare * 0.4 - size.height).rounded(), width: size.width, height: size.height),
            display: true
        )
    }

    // MARK: Keys

    private func listen() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            let taken = MainActor.assumeIsolated { self?.take(event) ?? false }
            return taken ? nil : event
        }
    }

    private func take(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.type == .flagsChanged {
            holding(flags.contains(.command))
            return false
        }
        numbers?.cancel()
        // Letters still being composed belong to the input method.
        if (window.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        if state.composer != nil { return takeWhileComposing(event, flags) }
        if state.replying { return takeWhileReplying(event, flags) }
        if state.answering, !flags.contains(.command) { return takeWhileAnswering(event) }
        guard !flags.contains(.control), !flags.contains(.option),
              let key = PanelKey.from(
                  keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                  command: flags.contains(.command), shift: flags.contains(.shift)
              )
        else { return false }
        return state.handle(key)
    }

    /// Writing a new session: Return starts it, the arrows choose the folder, the rest is typing.
    private func takeWhileComposing(_ event: NSEvent, _ flags: NSEvent.ModifierFlags) -> Bool {
        switch event.keyCode {
        case 36, 76:
            if flags.contains(.shift) || flags.contains(.option) {
                (window?.firstResponder as? NSTextView)?.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            return state.handle(.run)
        case 53: return state.handle(.back)
        case 126, 125:
            // In words of more than one line the arrows move through them.
            if state.menu == nil, state.task.contains("\n") { return false }
            return state.handle(event.keyCode == 126 ? .up : .down)
        case 48: return true
        default:
            if flags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "p" { return state.handle(.accounts) }
            return editText(event, flags)
        }
    }

    /// The editing keys: the panel takes the keyboard without bringing the app forward, so no menu has them.
    private func editText(_ event: NSEvent, _ flags: NSEvent.ModifierFlags) -> Bool {
        guard flags.contains(.command), let letter = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let action: Selector
        switch letter {
        case "x": action = #selector(NSText.cut(_:))
        case "c": action = #selector(NSText.copy(_:))
        case "v": action = #selector(NSText.paste(_:))
        case "a": action = #selector(NSText.selectAll(_:))
        case "z": action = Selector((flags.contains(.shift) ? "redo:" : "undo:"))
        default: return false
        }
        return window?.firstResponder?.tryToPerform(action, with: nil) ?? false
    }

    /// On a question's choices: a number presses one, the arrows and Return do too, and no letter reaches the search.
    private func takeWhileAnswering(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 36, 76: return state.handle(.run)
        case 53: return state.handle(.back)
        case 48: return state.handle(.reply)
        case 126: return state.handle(.up)
        case 125: return state.handle(.down)
        default:
            // By the key's place, so it works where the top row types other signs. Holding it never answers twice.
            if !event.isARepeat,
               case .jump(let number)? = PanelKey.from(keyCode: event.keyCode, characters: nil, command: true, shift: false) {
                state.pick(number - 1)
            }
            return true
        }
    }

    /// The reply box takes every key but the ones that send it or leave it.
    private func takeWhileReplying(_ event: NSEvent, _ flags: NSEvent.ModifierFlags) -> Bool {
        switch event.keyCode {
        case 36, 76:
            if flags.contains(.shift) || flags.contains(.option) {
                (window?.firstResponder as? NSTextView)?.insertNewlineIgnoringFieldEditor(nil)
            } else {
                state.handle(.run)
            }
            return true
        case 53: return state.handle(.back)
        case 48: return state.handle(.reply)
        default:
            if flags.contains(.command),
               case .jump(let number)? = PanelKey.from(keyCode: event.keyCode, characters: nil, command: true, shift: false) {
                return state.handle(.jump(number))
            }
            return editText(event, flags)
        }
    }

    /// Numbers show only when Command is held on its own for a moment, not on the way to another shortcut.
    private func holding(_ command: Bool) {
        numbers?.cancel()
        guard command, !state.replying, state.composer == nil else {
            state.showsNumbers = false
            return
        }
        numbers = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard let self, !Task.isCancelled, state.menu == nil else { return }
            state.showsNumbers = true
        }
    }

    /// The window may be closed or behind Claude, so what an action has to say is shown on its own for a moment.
    func speak(since before: String?) {
        Task { [weak self] in
            var shown = before
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, !isOpen else { return }
                if let now = app.toast, now != shown {
                    shown = now
                    hud.show(now)
                }
            }
        }
    }
}

/// A line of text at the bottom of the screen that leaves by itself.
@MainActor
final class PanelHUD {
    private var window: NSPanel?
    private var leave: Task<Void, Never>?

    func show(_ text: String) {
        hide()
        let host = NSHostingView(rootView: Text(text)
            .font(.system(size: 13, weight: .semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(PanelInk.text)
            .padding(.horizontal, 18).padding(.vertical, 11)
            .frame(maxWidth: 520)
            .fixedSize(horizontal: false, vertical: true)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(PanelInk.menu))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(PanelInk.cardLine, lineWidth: 1)))
        let size = host.fittingSize
        let window = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.isReleasedWhenClosed = false
        window.contentView = host
        if let area = NSScreen.main?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: (area.midX - size.width / 2).rounded(), y: area.minY + 60))
        }
        window.orderFrontRegardless()
        self.window = window
        leave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func hide() {
        leave?.cancel()
        window?.orderOut(nil)
        window = nil
    }
}
