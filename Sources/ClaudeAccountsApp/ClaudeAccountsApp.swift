import AppKit
import SwiftUI
import ClaudeAccountsUI

@main
struct ClaudeAccountsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel
    /// Decided once, at launch: changing the setting counts from the next one.
    private let quiet = QuietStartPreference.isOn

    init() {
        let model = AppModel(dependencies: .live(updates: AppUpdater.shared.updates))
        _model = State(initialValue: model)
        // With no window nothing else would start the reading and the watch.
        if QuietStartPreference.isOn { Task { await model.startWithoutWindow() } }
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

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before the Dock would show an icon for it.
        if QuietStartPreference.isOn { NSApplication.shared.setActivationPolicy(.accessory) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let centre = NotificationCenter.default
        centre.addObserver(self, selector: #selector(windowCameForward), name: NSWindow.didBecomeKeyNotification, object: nil)
        centre.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: nil)
        guard !QuietStartPreference.isOn else { return }
        // Also correct when started as a bare executable during development, which has no bundle to say so.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    /// Opened again from Finder or Spotlight. A window that was never shown is not brought up by itself.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows else { return true }
        MainWindow.open()
        return false
    }

    /// A window to work in, not the menu bar panel.
    private func isWindow(_ object: Any?) -> Bool {
        (object as? NSWindow)?.styleMask.contains(.titled) ?? false
    }

    /// Opened from the menu bar while there was no Dock icon: now there is something for one to stand for.
    @objc private func windowCameForward(_ notification: Notification) {
        guard isWindow(notification.object), NSApplication.shared.activationPolicy() != .regular else { return }
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard QuietStartPreference.isOn, isWindow(notification.object), let closing = notification.object as? NSWindow else { return }
        let others = NSApplication.shared.windows.contains { $0 !== closing && isWindow($0) && ($0.isVisible || $0.isMiniaturized) }
        if !others { NSApplication.shared.setActivationPolicy(.accessory) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(MenuBarPreference.isOn || LimitAlertPreference.isOn || AutomaticBackupPreference.isOn)
    }
}
