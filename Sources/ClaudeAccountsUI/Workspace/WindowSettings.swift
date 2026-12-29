import AppKit
import Foundation
import Observation

/// The settings of the window, all of them read by something. Theme and sidebar counts live in the user defaults;
/// the rest is in `window-settings.json` in the app's own folder, so a test with its own folder has its own.
@MainActor
@Observable
final class WindowSettings {
    enum Theme: String, CaseIterable, Sendable { case light, dark, system }
    /// Where a conversation is carried on.
    enum SessionHome: String, CaseIterable, Sendable { case app, terminal }

    struct Saved: Codable, Equatable {
        var openAt: String = "home"
        var defaultAccount: String = ""
        var readOnly: Bool = false
        /// Absent means the Claude app; optional so that a file written before this setting still reads.
        var sessionsIn: String?
        /// Absent means the account in use; "off" means none; otherwise an account id.
        var menuBarNumbers: String?
        /// Absent means everything as it comes.
        var menuBar: MenuBarLook?
        /// Absent means the number is shown.
        var hideWaiting: Bool?
        /// Absent means the session panel lists by project.
        var panelByStatus: Bool?
    }

    var theme: Theme = Theme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .system {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "theme"); applyTheme() }
    }
    var showCounts: Bool = UserDefaults.standard.object(forKey: "showCounts") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showCounts, forKey: "showCounts") }
    }

    /// Menu bar, Dock, or both.
    var presence = AppPresence.current {
        didSet {
            UserDefaults.standard.set(presence.rawValue, forKey: AppPresence.key)
            presenceChanged?()
        }
    }
    /// The menu bar item alone, for the places that only turn it on or off.
    var showMenuBar: Bool {
        get { presence.hasMenuBarItem }
        set {
            if !newValue { presence = .dock } else if presence == .dock { presence = .both }
        }
    }
    @ObservationIgnored var presenceChanged: (() -> Void)?
    /// The keys that open the session panel from anywhere.
    var panelShortcut = PanelShortcut.current {
        didSet {
            UserDefaults.standard.set(panelShortcut.stored, forKey: PanelShortcut.key)
            shortcutChanged?(panelShortcut)
        }
    }
    /// New keys are being chosen: the shortcut is let go meanwhile, so that pressing it records it.
    var recordingShortcut = false {
        didSet {
            if recordingShortcut != oldValue { shortcutChanged?(recordingShortcut ? .off : panelShortcut) }
        }
    }
    /// The number of sessions waiting for you, beside the menu bar icon.
    var showsWaiting = true { didSet { save() } }
    /// The session panel lists sessions under their projects, not by what they need.
    var panelByProject = true { didSet { save() } }
    /// Why the shortcut could not be set up.
    var shortcutProblem: String?
    @ObservationIgnored var shortcutChanged: ((PanelShortcut) -> Void)?
    /// A notification when an account is nearly full, when it runs out and when it has room again. Off until the user allows it.
    var limitAlerts: Bool = LimitAlertPreference.isOn {
        didSet { UserDefaults.standard.set(limitAlerts, forKey: LimitAlertPreference.key) }
    }

    /// The percent from which an account counts as nearly full.
    var limitWarnAt: Int = LimitAlertLevel.current {
        didSet { UserDefaults.standard.set(limitWarnAt, forKey: LimitAlertLevel.key) }
    }

    /// A notification when a session needs you, or finishes too. Off until it is chosen.
    var sessionAlerts: SessionAlertChoice = SessionAlertPreference.choice {
        didSet { UserDefaults.standard.set(sessionAlerts.rawValue, forKey: SessionAlertPreference.key) }
    }

    /// The page the window opens on: "home", "sessions", "projects" or "last".
    var openAt = "home" { didSet { save() } }
    /// The account a project with no sessions yet opens with; empty means the main account.
    var defaultAccount = "" { didSet { save(); changed?() } }
    /// Nothing is written from the window while this is on.
    var readOnly = false { didSet { save(); changed?() } }
    /// Where conversations open: the Claude app unless Terminal is chosen.
    var sessionsIn = SessionHome.app { didSet { save() } }
    /// Whose limit percentages are written next to the menu bar icon: empty for the account in use, "off" for none.
    var menuBarNumbers = "" { didSet { save() } }
    /// What the menu bar item and its panel show.
    var menuBar = MenuBarLook() { didSet { save() } }

    /// Why the settings file could not be read or written.
    private(set) var problem: String?

    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var isLoading = false
    /// Told when a setting the rest of the app depends on changes.
    @ObservationIgnored var changed: (() -> Void)?

    var saved: Saved {
        Saved(
            openAt: openAt, defaultAccount: defaultAccount, readOnly: readOnly, sessionsIn: sessionsIn == .app ? nil : sessionsIn.rawValue,
            menuBarNumbers: menuBarNumbers.isEmpty ? nil : menuBarNumbers, menuBar: menuBar == MenuBarLook() ? nil : menuBar,
            hideWaiting: showsWaiting ? nil : true, panelByStatus: panelByProject ? nil : true
        )
    }

    func load(from url: URL) {
        self.url = url
        problem = nil
        // No file yet is a first run. A file that is there but cannot be read may have said "read only": stay safe.
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(Saved.self, from: data) else {
            isLoading = true
            readOnly = true
            isLoading = false
            problem = "\(url.lastPathComponent) could not be read, so read only is on. Turning it off writes the file afresh."
            changed?()
            return
        }
        isLoading = true
        openAt = saved.openAt
        defaultAccount = saved.defaultAccount
        readOnly = saved.readOnly
        sessionsIn = saved.sessionsIn.flatMap(SessionHome.init(rawValue:)) ?? .app
        menuBarNumbers = saved.menuBarNumbers ?? ""
        menuBar = saved.menuBar ?? MenuBarLook()
        showsWaiting = saved.hideWaiting != true
        panelByProject = saved.panelByStatus != true
        isLoading = false
        changed?()
    }

    private func save() {
        guard !isLoading, let url else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: url, options: .atomic)
            problem = nil
        } catch {
            problem = "The settings could not be saved, so they last until you quit: \(error.localizedDescription)"
        }
    }

    func applyTheme() {
        switch theme {
        case .light: NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
        case .system: NSApp?.appearance = nil
        }
    }

    func resetAll() {
        theme = .system
        showCounts = true
        presence = .both
        limitAlerts = false
        limitWarnAt = LimitAlertLevel.standard
        sessionAlerts = .off
        openAt = "home"
        defaultAccount = ""
        readOnly = false
        sessionsIn = .app
        menuBarNumbers = ""
        menuBar = MenuBarLook()
        panelShortcut = .standard
        showsWaiting = true
        panelByProject = true
    }
}
