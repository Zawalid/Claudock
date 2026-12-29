import SwiftUI
import ClaudeAccountsCore

/// Settings: a list of sections at the left and one section's form at the right.
struct SettingsPage: View {
    @Bindable var model: AppModel
    @State private var section: Section = .general

    enum Section: String, CaseIterable, Identifiable {
        case general, appearance, notifications, safety, terminal, keyboard, advanced
        var id: String { rawValue }

        var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .appearance: return "sun.max"
            case .notifications: return "bell"
            case .safety: return "shield"
            case .terminal: return "terminal"
            case .keyboard: return "command"
            case .advanced: return "wrench.and.screwdriver"
            }
        }

        var lede: String {
            switch self {
            case .general: return "Start up, the account new projects use, and this version."
            case .appearance: return "How the app looks and what the sidebar shows."
            case .notifications: return "What \(Brand.productName) tells you about, and when."
            case .safety: return "How careful this app is with your files."
            case .terminal: return "The commands for each account, and how your shell finds them."
            case .keyboard: return "Choose the keys that open the session panel. The other shortcuts are fixed."
            case .advanced: return "Where things live, and ways to start over."
            }
        }
    }

    private var settings: WindowSettings { model.workspace.settings }

    var body: some View {
        Page {
            PageHead("Settings", subtitle: "These apply to this Mac and to all accounts.")
            HStack(alignment: .top, spacing: 52) {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Section.allCases) { item in
                        SectionLink(section: item, selected: item == section) { section = item }
                    }
                }
                .frame(width: 176)
                VStack(alignment: .leading, spacing: 0) {
                    Text(section.title).font(.system(size: 20, weight: .bold)).tracking(-0.2)
                    Text(section.lede).font(.system(size: 13.5)).foregroundStyle(Tone.soft).padding(.top, 4)
                    form
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 26)
        }
    }

    @ViewBuilder
    private var form: some View {
        switch section {
        case .general: GeneralForm(model: model, settings: settings)
        case .appearance: AppearanceForm(model: model, settings: settings)
        case .notifications: NotificationsForm(model: model, settings: settings)
        case .safety: SafetyForm(model: model, settings: settings)
        case .terminal: TerminalForm(model: model)
        case .keyboard: KeyboardForm(model: model)
        case .advanced: AdvancedForm(model: model, settings: settings)
        }
    }
}

private struct SectionLink: View {
    var section: SettingsPage.Section
    var selected: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: section.symbol).font(.system(size: 13.5)).foregroundStyle(selected ? Tone.accentLine : Tone.soft).frame(width: 18)
                Text(section.title).font(.system(size: 13.5, weight: selected ? .semibold : .regular)).foregroundStyle(Tone.text)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous).fill(selected ? Tone.chosen : (hovering ? Tone.hover : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: Shared pieces

/// A titled group of rows between two hairlines.
private struct Group<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tone.soft)
                .padding(.top, 30).padding(.bottom, 8)
            VStack(alignment: .leading, spacing: 0) { content }
                .overlay(alignment: .top) { Rectangle().fill(Tone.line).frame(height: 1) }
                .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
        }
    }
}

private struct SettingRow<Control: View>: View {
    var title: String
    var detail: String?
    var mono = false
    var divider = true
    @ViewBuilder var control: Control

    init(_ title: String, _ detail: String? = nil, mono: Bool = false, divider: Bool = true, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.mono = mono
        self.divider = divider
        self.control = control()
    }

    var body: some View {
        // A wide control goes under its words when the two do not fit side by side.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 24) {
                words.frame(minWidth: 180, idealWidth: 180, maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 10) { control }
            }
            VStack(alignment: .leading, spacing: 10) {
                words.frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 10) { control }
            }
        }
        .padding(.vertical, 14)
        .overlay(alignment: .top) { if divider { Rectangle().fill(Tone.line).frame(height: 1) } }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 14, weight: .medium))
            if let detail {
                Text(detail).font(mono ? .system(size: 12.5, design: .monospaced) : .system(size: 12.5)).foregroundStyle(Tone.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private func switchView(_ title: String, _ binding: Binding<Bool>) -> some View {
    Toggle(title, isOn: binding).labelsHidden().toggleStyle(AccentSwitchStyle())
}

private func choice<T: Hashable>(_ title: String, _ binding: Binding<T>, _ options: [(T, String)]) -> some View {
    Picker(title, selection: binding) {
        ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
    }
    .labelsHidden().pickerStyle(.menu).fixedSize()
}

// MARK: Forms

private struct GeneralForm: View {
    let model: AppModel
    @Bindable var settings: WindowSettings
    @State private var atLogin = false
    @State private var checksDaily = false

    private var whereItLives: String {
        switch settings.presence {
        case .menuBar: "No window and no Dock icon when it starts. The Dock icon shows only while a window is open."
        case .both: "An icon in the menu bar and one in the Dock."
        case .dock: "The Dock only. Nothing in the menu bar."
        }
    }

    var body: some View {
        Group("Start up") {
            SettingRow("Start at login", "Opens \(Brand.productName) when you log in to your Mac. Your Claude apps are not opened.", divider: false) {
                switchView("Start at login", Binding(get: { atLogin }, set: { model.setStartsAtLogin($0); atLogin = model.startsAtLogin }))
            }
            SettingRow("Show \(Brand.productName) in", whereItLives) {
                Seg(items: [.init(id: AppPresence.menuBar, title: "Menu bar"), .init(id: .both, title: "Menu bar and Dock"), .init(id: .dock, title: "Dock")], selection: $settings.presence)
            }
            SettingRow("Open at", "The page you see when the window opens.") {
                choice("Open at", $settings.openAt, [("home", "Home"), ("sessions", "Sessions"), ("projects", "Projects"), ("last", "The last page I used")])
            }
        }
        .onAppear { atLogin = model.startsAtLogin }
        Group("Sessions") {
            SettingRow("Open conversations in", "Where a conversation carries on when you press Resume or pick it in the menu bar.", divider: false) {
                choice("Open conversations in", $settings.sessionsIn, [(WindowSettings.SessionHome.app, "Claude app"), (.terminal, "Terminal")])
            }
            SettingRow("Account for new projects", "A project with no conversations yet, and none chosen on its page, opens with this account.") {
                choice("Account for new projects", $settings.defaultAccount, [("", "The main account")] + model.accounts.filter { !$0.isDefault }.map { ($0.id, $0.label) })
            }
        }
        Group("This version") {
            if model.updates.isAvailable {
                SettingRow("\(Brand.productName) \(Brand.version)", "Asks GitHub whether there is a newer one. Nothing is installed until you agree.", divider: false) {
                    Button("Check now") { model.updates.checkNow() }.buttonStyle(.line)
                }
                SettingRow("Check for updates every day", "Off until you turn it on. While it is off, \(Brand.productName) does not go on the network by itself.") {
                    switchView("Check for updates every day", Binding(get: { checksDaily }, set: { model.updates.setAutomaticallyChecks($0); checksDaily = model.updates.automaticallyChecks() }))
                }
            } else {
                SettingRow("\(Brand.productName) \(Brand.version)", "This build does not check for updates or install them.", divider: false) { EmptyView() }
            }
        }
        .onAppear { checksDaily = model.updates.automaticallyChecks() }
    }
}

/// The keys that open the session panel: press the button, then the keys.
private struct PanelShortcutRow: View {
    let settings: WindowSettings
    @State private var refused: String?
    @State private var monitor: Any?
    /// A click on the button itself is left to the button.
    @State private var overButton = false

    private var recording: Bool { settings.recordingShortcut }

    var body: some View {
        SettingRow("Shortcut", detail, divider: false) {
            Button(recording ? "Press the keys" : settings.panelShortcut == .off ? "Choose keys" : settings.panelShortcut.title) {
                if recording { stop() } else { start() }
            }
            .buttonStyle(.line)
            .onHover { overButton = $0 }
            .accessibilityLabel(recording ? "Press the keys, or Escape to keep the current ones" : "Change the shortcut, now \(settings.panelShortcut.title)")
            if !recording, settings.panelShortcut != .off {
                Button("Turn off") { settings.panelShortcut = .off }.buttonStyle(.line)
            }
            if !recording, settings.panelShortcut != .standard {
                Button("Use \(PanelShortcut.standard.title)") { settings.panelShortcut = .standard }.buttonStyle(.line)
            }
        }
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private var detail: String {
        if recording { return refused ?? "Press the keys you want. Escape keeps the current ones, Delete turns the shortcut off." }
        return settings.shortcutProblem
            ?? "Opens the panel from any app. While one is set, \(Brand.productName) keeps running when its window is closed."
    }

    private func start() {
        refused = nil
        settings.recordingShortcut = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { event in
            let taken = MainActor.assumeIsolated { take(event) }
            return taken ? nil : event
        }
    }

    /// True for a key, which is for choosing and goes no further.
    private func take(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else {
            if !overButton { stop() }
            return false
        }
        switch PanelShortcut.record(keyCode: event.keyCode, flags: event.modifierFlags, character: event.characters(byApplyingModifiers: [])) {
        case .set(let shortcut):
            stop()
            settings.panelShortcut = shortcut
        case .cancel: stop()
        case .refused(let why): refused = why
        }
        return true
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { settings.recordingShortcut = false }
    }
}

private struct AppearanceForm: View {
    let model: AppModel
    @Bindable var settings: WindowSettings

    var body: some View {
        Group("Window") {
            SettingRow("Theme", "System follows the appearance of macOS, including at night.", divider: false) {
                Seg(items: [.init(id: WindowSettings.Theme.light, title: "Light"), .init(id: .dark, title: "Dark"), .init(id: .system, title: "System")], selection: $settings.theme)
            }
        }
        if settings.showMenuBar {
            Group("Menu bar") {
                SettingRow("Numbers next to the icon", "The 5-hour and weekly percentages of one account. The account in use is the one whose Claude is open, the fuller one when several are. How they look is chosen from the gear in the menu bar panel.", divider: false) {
                    choice("Numbers next to the icon", $settings.menuBarNumbers, [("", "Account in use")] + model.accounts.map { ($0.id, $0.label) } + [("off", "None")])
                }
                SettingRow("Sessions waiting for you", "How many wait for your permission or an answer, in orange beside the icon.") {
                    switchView("Sessions waiting for you", $settings.showsWaiting)
                }
            }
        }
        Group("Sidebar") {
            SettingRow("Show counts", "The amber number next to an account for conversations that are waiting to be brought in, and the counts on Plugins, MCP servers and Health.", divider: false) {
                switchView("Show counts", $settings.showCounts)
            }
        }
    }
}

private struct NotificationsForm: View {
    let model: AppModel
    @Bindable var settings: WindowSettings

    var body: some View {
        Group("Sessions") {
            SettingRow("Session alerts", "A notification when a session wants your permission or asks a question, and if you like, when one finishes. Clicking it opens the session panel on it.", divider: false) {
                Seg(
                    items: [.init(id: SessionAlertChoice.off, title: "Off"), .init(id: .needs, title: "Needs you"), .init(id: .all, title: "And finished")],
                    selection: Binding(get: { settings.sessionAlerts }, set: { choice in Task { await model.setSessionAlerts(choice) } })
                )
            }
        }
        Group("Limits") {
            SettingRow("Limit alerts", "A notification when an account is nearly full, when it runs out (with a button to continue in another account) and when it has room again. They come while \(Brand.productName) is running, so closing the window then leaves it running.", divider: false) {
                Toggle("Limit alerts", isOn: Binding(
                    get: { settings.limitAlerts },
                    set: { on in Task { await model.setLimitAlerts(on) } }
                )).toggleStyle(AccentSwitchStyle()).labelsHidden()
            }
            if settings.limitAlerts {
                SettingRow("Warn me at", "When a 5-hour or weekly limit reaches this. While a limit is close to it, the numbers are read every 5 minutes instead of 15.") {
                    Seg(items: LimitAlertLevel.choices.map { .init(id: $0, title: "\($0)%") }, selection: $settings.limitWarnAt)
                }
            }
        }
        Group("Check") {
            SettingRow("Test notification", "See that notifications from \(Brand.productName) reach you.", divider: false) {
                Button("Send a test") { Task { await model.sendTestNotification() } }.buttonStyle(.line)
            }
        }
    }
}

private struct SafetyForm: View {
    let model: AppModel
    @Bindable var settings: WindowSettings

    var body: some View {
        if let problem = settings.problem {
            Banner(symbol: Glyph.warn, title: "The settings file has a problem", text: problem, mood: .red).padding(.top, 20)
        }
        if settings.readOnly {
            Banner(symbol: "eye", title: "Read only is on", text: "This window only looks. Nothing on your Mac is changed from here until you turn it off.", mood: .amber).padding(.top, 20)
        }
        Group("Backups") {
            SettingRow("Back up before changes", "Always on. Conversations brought in, library and instruction edits, plugin changes and restores are backed up first and can be undone from Activity. The Terminal lines keep their own copy of your shell file.", divider: false) {
                Image(systemName: "lock.fill").font(.system(size: 11)).foregroundStyle(Tone.faint)
                switchView("Back up before changes", .constant(true)).disabled(true)
            }
            SettingRow("Look at your backups", "Choose where full backups go, make one and restore it.") {
                Button("Open Backups") { model.selection = .backups }.buttonStyle(.line)
            }
        }
        Group("Care") {
            SettingRow("Read only mode", "The app shows everything and changes nothing. Good for looking around on a day you do not want surprises. Terminal commands and the apps of your accounts still work as before.", divider: false) {
                switchView("Read only mode", $settings.readOnly)
            }
        }
    }
}

private struct TerminalForm: View {
    let model: AppModel

    var body: some View {
        // Read again after a write.
        let _ = model.settingsRevision
        let profile = model.shellProfile()
        Group("Commands") {
            if model.summaries.isEmpty {
                SettingRow("No accounts yet", "Each account gets its own Terminal command.", divider: false) { EmptyView() }
            }
            ForEach(Array(model.summaries.enumerated()), id: \.element.id) { index, summary in
                if let command = summary.command {
                    let found = summary.isMain || profile.present.contains(command) || profile.handWritten.contains(command)
                    SettingRow(command, summary.label, divider: index > 0) {
                        if !found { StatusLabel("Not in your shell file", mood: .amber) }
                        Button("Copy") { model.copyToPasteboard(command) }.buttonStyle(.lineSmall)
                    }
                }
            }
        }
        if !profile.wanted.isEmpty {
            Group("Shell profile") {
                SettingRow(
                    profile.isComplete ? "Added to \(profile.path)" : profile.hasAny ? "Out of date in \(profile.path)" : "Not added to \(profile.path)",
                    profile.problem ?? (profile.isComplete
                        ? "New Terminal windows find \(profile.wanted.joined(separator: ", "))."
                        : "This app writes its own lines at the end of the file, between two markers, and backs the file up first."),
                    divider: false
                ) {
                    if profile.hasAny {
                        Button("Remove") { confirm(add: false, profile: profile) }.buttonStyle(.line)
                    }
                    if !profile.isComplete {
                        Button(profile.hasAny ? "Update the lines" : "Add to my shell profile") { confirm(add: true, profile: profile) }.buttonStyle(.key)
                            .disabled(profile.problem != nil || model.writeGate.isHeld)
                    }
                }
            }
            MonoBlock(lines: profile.preview.split(separator: "\n").map(String.init)).padding(.top, 12)
        }
        Group("Command line tool") {
            SettingRow(
                "The claude-accounts command",
                model.tools.installDisabledReason ?? "Runs this app's actions from Terminal. You do not need it to use the app.",
                divider: false
            ) {
                Button("Install") { Task { await model.tools.previewInstall() } }
                    .buttonStyle(.line).disabled(model.tools.installDisabledReason != nil || model.tools.isWorking)
            }
        }
    }

    private func confirm(add: Bool, profile: ShellProfileState) {
        let model = model
        let replaced = profile.handWritten.filter { profile.wanted.contains($0) }
        model.present {
            SheetFrame(
                symbol: "terminal", title: add ? "Add the commands to \(profile.path)?" : "Remove the commands from \(profile.path)?",
                sub: add
                    ? "A backup of the file is made first and nothing else in it is touched."
                    : "Only the lines this app added are removed, and the file is backed up first."
            ) {
                if add { MonoBlock(lines: profile.preview.split(separator: "\n").map(String.init)) }
                if add, !replaced.isEmpty {
                    SheetNote(text: "You wrote \(replaced.joined(separator: ", ")) by hand. These lines come after and take over.", kind: .warn)
                }
            } footer: {
                Button("Cancel") { model.dismissCustom() }.buttonStyle(.capsule)
                Button(add ? "Add the lines" : "Remove the lines") {
                    model.dismissCustom()
                    Task { await model.writeShellProfile(add: add) }
                }
                .buttonStyle(.keySmall)
            }
        }
    }
}

private struct MonoBlock: View {
    var lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).foregroundStyle(line.hasPrefix("#") ? Tone.faint : Tone.text)
            }
        }
        .font(.system(size: 12.5, design: .monospaced))
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Tone.tile))
        .textSelection(.enabled)
    }
}

private struct KeyboardForm: View {
    let model: AppModel

    private var groups: [(String, [(String, [String])])] {
        var accounts = model.accounts.prefix(9).enumerated().map { ("Open \($0.element.label)", ["⌥", "⌘", "\($0.offset + 1)"]) }
        accounts.append(("New account", ["⌘", "N"]))
        return [
            ("Navigate", [
                ("Search everything", ["⌘", "K"]), ("Home", ["⌘", "1"]), ("Sessions", ["⌘", "2"]), ("Projects", ["⌘", "3"]),
                ("All accounts", ["⌘", "4"]), ("Settings", ["⌘", ","]), ("Refresh", ["⌘", "R"]),
            ]),
            ("Accounts", accounts),
            ("Safety", [("Back up now", ["⇧", "⌘", "B"]), ("Activity", ["⇧", "⌘", "A"]), ("Run health checks", ["⇧", "⌘", "H"])]),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group("Session panel") { PanelShortcutRow(settings: model.workspace.settings) }
            ForEach(groups, id: \.0) { group, rows in
                Text(group).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tone.soft)
                    .padding(.top, 24).padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
                ForEach(rows, id: \.0) { label, keys in
                    HStack(spacing: 10) {
                        Text(label).font(.system(size: 13.5)).frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 4) { ForEach(Array(keys.enumerated()), id: \.offset) { KeyCap(text: $0.element) } }
                    }
                    .padding(.vertical, 9)
                    .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
                }
            }
        }
    }
}

struct KeyCap: View {
    var text: String
    var size: CGFloat = 12.5

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .medium, design: .rounded))
            .foregroundStyle(Tone.soft)
            .frame(minWidth: size * 1.9)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Tone.tile))
    }
}

private struct AdvancedForm: View {
    let model: AppModel
    @Bindable var settings: WindowSettings

    var body: some View {
        Group("Where things live") {
            place("Your account list", model.legacyImportPending ? "There is none until the app is set up." : "The file this app keeps your accounts in.", model.configPath, first: true)
            place("This app's folder", "Its settings, and the backups it takes before editing your accounts' files.", model.appFolderPath)
            place("Change backups", "One dated folder per change. Activity reads these.", model.changeBackupsPath)
            place("Command line tool", "What the Terminal commands and the apps of your accounts call.", model.enginePathText)
        }
        Group("Help") {
            SettingRow("Check that everything works", "The Health page runs the checks. It only reads.", divider: false) {
                Button("Open Health") { model.selection = .health }.buttonStyle(.line)
            }
        }
        Group("Start over") {
            SettingRow("Export settings", "Saves the settings of this app to a file. Accounts, conversations and sign-ins are not in it.", divider: false) {
                Button("Export settings") { model.exportSettings() }.buttonStyle(.line)
            }
            SettingRow("Reset all settings", "Puts every setting on this page back to how it was on the first day. Your accounts and conversations are not touched.") {
                Button("Reset all settings") { confirmReset() }.buttonStyle(.capsuleDanger)
            }
        }
        Text("\(Brand.aboutLine) The Claude app itself is never changed.")
            .font(.system(size: 11.5)).foregroundStyle(Tone.faint).padding(.top, 24)
    }

    private func place(_ title: String, _ detail: String, _ path: String, first: Bool = false) -> some View {
        SettingRow(title, (path as NSString).abbreviatingWithTildeInPath + "\n" + detail, mono: true, divider: !first) {
            Button("Show in Finder") { model.reveal(path: path) }.buttonStyle(.line)
                .disabled(!FileManager.default.fileExists(atPath: path))
        }
    }

    private func confirmReset() {
        let settings = settings
        model.present {
            SheetFrame(
                symbol: "arrow.counterclockwise", danger: true, title: "Reset all settings?",
                sub: "The theme, the sidebar counts, the start page, the account for new projects and read only mode go back to how they were on the first day, and the app no longer starts at login. Your accounts, conversations and backups are not touched.", narrow: true
            ) {
                EmptyView()
            } footer: {
                Button("Cancel") { model.dismissCustom() }.buttonStyle(.capsule)
                Button("Reset all settings") {
                    settings.resetAll()
                    if model.startsAtLogin { model.setStartsAtLogin(false) }
                    model.dismissCustom()
                    model.notify("All settings are back to the defaults")
                }
                .buttonStyle(.keyDanger)
            }
        }
    }
}
