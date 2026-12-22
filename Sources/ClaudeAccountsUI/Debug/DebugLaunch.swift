#if DEBUG
import AppKit
import Foundation

/// Development aids driven by environment variables. Compiled into debug builds only.
///
/// - `CLAUDE_ACCOUNTS_DEBUG_OPEN`: opens a page, state or read-only preview (see `AppModel.applyDebugOpen`).
/// - `CLAUDE_ACCOUNTS_DEBUG_APPEARANCE`: `dark` or `light`.
/// - `CLAUDE_ACCOUNTS_DEBUG_SOLID`: `1` shows solid surfaces.
/// - `CLAUDE_ACCOUNTS_DEBUG_SIZE`: `1100x712`, the content size of the window.
@MainActor
enum DebugLaunch {
    static func apply(model: AppModel) async {
        let env = ProcessInfo.processInfo.environment
        switch env["CLAUDE_ACCOUNTS_DEBUG_APPEARANCE"] {
        case "dark": NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApplication.shared.appearance = NSAppearance(named: .aqua)
        default: break
        }
        if env["CLAUDE_ACCOUNTS_DEBUG_SOLID"] == "1" {
            UserDefaults.standard.set(true, forKey: "solidSurfaces")
        } else if env["CLAUDE_ACCOUNTS_DEBUG_SOLID"] == "0" {
            UserDefaults.standard.set(false, forKey: "solidSurfaces")
        }
        if let size = env["CLAUDE_ACCOUNTS_DEBUG_SIZE"] {
            let parts = size.split(separator: "x").compactMap { Double($0) }
            if parts.count == 2, let window = NSApplication.shared.windows.first {
                window.setContentSize(NSSize(width: parts[0], height: parts[1]))
                window.center()
            }
        }
        if let open = env[AppModel.debugOpenKey], !open.isEmpty {
            await model.applyDebugOpen(open)
        }
    }
}
#endif
