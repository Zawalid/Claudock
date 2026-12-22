import AppKit
import SwiftUI
import ClaudeAccountsUI

@main
struct ClaudeAccountsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel(dependencies: .live(updates: AppUpdater.shared.updates))

    var body: some Scene {
        Window(Brand.productName, id: "main") {
            RootView(model: model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 712)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.presented)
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

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Also correct when started as a bare executable during development, which has no bundle to say so.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(MenuBarPreference.isOn || LimitAlertPreference.isOn || AutomaticBackupPreference.isOn)
    }
}
