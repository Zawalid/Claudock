import AppKit
import SwiftUI
import ClaudeAccountsUI

@main
struct ClaudeAccountsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel
    /// Decided once, at launch: changing the setting counts from the next one.
    private let quiet = !AppPresence.current.hasDockIcon

    init() {
        let model = AppModel(dependencies: .live(updates: AppUpdater.shared.updates))
        _model = State(initialValue: model)
        model.whenPresenceChanges { DockIcon.update() }
        // Now, not later: the click on a notification that started the app arrives as it finishes launching.
        model.listenForNotifications()
        Task { model.startSessionPanel() }
        // With no window nothing else would start the reading and the watch.
        if quiet { Task { await model.startWithoutWindow() } }
    }

    var body: some Scene {
        Window(Brand.productName, id: "main") {
            RootView(model: model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 712)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(quiet ? .suppressed : .presented)
        .restorationBehavior(quiet ? .disabled : .automatic)
        .commands {
            AccountCommands(model: model)
            RefreshCommands(model: model)
            NavigationCommands(model: model)
        }

        MenuBarExtra(isInserted: Binding(get: { model.showsMenuBarItem }, set: { model.showsMenuBarItem = $0 })) {
            MenuBarPanel(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The Dock icon is there when the choice calls for one, and while a window is open.
@MainActor
enum DockIcon {
    /// A window to work in. The menu bar panel is a titled one too on some systems, but it is a panel.
    static func isWindow(_ object: Any?) -> Bool {
        guard let window = object as? NSWindow, !(window is NSPanel) else { return false }
        return window.styleMask.contains(.titled)
    }

    static func update(closing: NSWindow? = nil) {
        let app = NSApplication.shared
        let open = app.windows.contains { $0 !== closing && isWindow($0) && ($0.isVisible || $0.isMiniaturized) }
        let wanted: NSApplication.ActivationPolicy = AppPresence.current.hasDockIcon || open ? .regular : .accessory
        if app.activationPolicy() != wanted { app.setActivationPolicy(wanted) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // The bundle starts with no Dock icon, so this decides before one could show. It is also right for a bare
        // executable during development, which has no bundle to say so.
        NSApplication.shared.setActivationPolicy(AppPresence.current.hasDockIcon ? .regular : .accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let centre = NotificationCenter.default
        centre.addObserver(self, selector: #selector(windowCameForward), name: NSWindow.didBecomeKeyNotification, object: nil)
        centre.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: nil)
        if AppPresence.current.hasDockIcon { NSApplication.shared.activate() }
    }

    /// Opened again from Finder or Spotlight. A window that was never shown is not brought up by itself.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, AppPresence.current.hasMenuBarItem else { return true }
        MainWindow.open()
        return false
    }

    /// Opened from the menu bar while there was no Dock icon: now there is something for one to stand for.
    @objc private func windowCameForward(_ notification: Notification) {
        guard DockIcon.isWindow(notification.object), NSApplication.shared.activationPolicy() != .regular else { return }
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard DockIcon.isWindow(notification.object) else { return }
        DockIcon.update(closing: notification.object as? NSWindow)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(AppPresence.current.hasMenuBarItem || LimitAlertPreference.isOn || AutomaticBackupPreference.isOn
            || SessionAlertPreference.isOn || PanelShortcut.current != .off)
    }
}
