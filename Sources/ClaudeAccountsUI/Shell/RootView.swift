import AppKit
import SwiftUI
import ClaudeAccountsCore

/// The main window: glass, the sidebar, the page for the selection, and a dialog over a veil when one is open.
public struct RootView: View {
    @Bindable var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @State private var appActive = NSApplication.shared.isActive
    /// The sidebar item selected when the app last ran.
    @AppStorage("lastSelection") private var lastSelection = ""
    /// "Solid surfaces" in Settings.
    @AppStorage("solidSurfaces") private var solidSetting = false

    public init(model: AppModel) {
        self.model = model
    }

    private var solid: Bool { solidSetting || reduceTransparency }

    public var body: some View {
        // So the session panel can open this window too, when there is no menu bar item to remember how.
        let _ = MainWindow.opener = { [openWindow] in openWindow(id: "main") }
        let sheet = model.activeSheet
        ZStack {
            WindowGlass()
            if let flow = model.onboarding {
                OnboardingView(app: model, flow: flow)
                    .transition(.opacity)
            } else {
                HStack(spacing: 0) {
                    SidebarView(model: model)
                    PageRouter(model: model)
                }
                .ignoresSafeArea(.container, edges: .top)
                .environment(\.modalBackdrop, sheet != nil)
                .disabled(sheet != nil)
                .accessibilityHidden(sheet != nil)
            }

            if let toast = model.toast {
                ToastView(text: toast, actionLabel: model.toastAction?.label, act: { model.runToastAction() }, close: { model.dismissToast() })
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 10)
                    .transition(.opacity)
            }

            if model.showPalette, sheet == nil, model.onboarding == nil {
                Rectangle().fill(Color.black.opacity(0.35)).ignoresSafeArea()
                    .onTapGesture { model.showPalette = false }
                PaletteView(model: model)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 90)
                    .transition(.opacity)
            }

            if let sheet {
                Rectangle()
                    .fill(Color.black.opacity(0.5))
                    .ignoresSafeArea()
                    .transition(.opacity)
                SheetRouter(model: model, sheet: sheet)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
            }
        }
        .animation(reduceMotion ? nil : Motion.sheet, value: sheet)
        .animation(reduceMotion ? nil : Motion.standard, value: model.toast)
        .environment(\.solidSurfaces, solid)
        .foregroundStyle(Tone.text)
        .background(WindowChrome(solid: solid))
        .frame(minWidth: 960, minHeight: 640)
        .task {
            model.applyStoredTheme()
            model.startMenuBarWatch()
            await model.start()
            model.startOnboardingIfNeeded()
        }
        .onChange(of: scenePhase, initial: true) {
            // Restore before the first load; a remembered account that no longer exists is replaced by the
            // overview when the list loads.
            if model.loadState == .loading, model.selection == nil {
                model.selection = model.startPage(last: lastSelection)
            }
            updateActivity()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            appActive = true
            updateActivity()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            appActive = false
            updateActivity()
        }
        // A closed window must not keep the fast refresh going: the app stays in the menu bar.
        .onAppear { updateActivity() }
        .onDisappear { model.setActive(false) }
        .onChange(of: model.selection) { _, selection in
            if let selection { lastSelection = selection.storageValue }
        }
        .task {
            // A first look when the app starts in the background, where the loop does not run.
            if model.loadState == .loading, !model.isRefreshLoopRunning {
                await model.refresh()
            }
            #if DEBUG
            await DebugLaunch.apply(model: model)
            #endif
        }
        .task(id: PlanKey(model: model)) {
            // What the account on screen needs: its sync plan and its share switches.
            await model.syncPanel.show(destination: model.focusedAccount?.id, accounts: model.accounts)
            await model.share.show(account: model.focusedAccount?.id, accounts: model.accounts)
        }
        .onChange(of: model.launcherRebuildMessage) { _, message in if let message { model.notify(message) } }
        .onChange(of: model.legacyImportMessage) { _, message in if let message { model.notify(message) } }
        .onChange(of: model.syncPanel.undoMessage) { _, message in if let message { model.notify(message) } }
        .onChange(of: model.share.message) { _, message in
            guard let message else { return }
            if model.share.canUndoSwitch {
                let share = model.share
                model.notify(message, actionLabel: "Undo") {
                    Task { @MainActor in
                        let text = await share.undoLastSwitch()
                        model.notify(text)
                    }
                }
            } else {
                model.notify(message)
            }
        }
        .onChange(of: model.backups.message) { _, message in if let message { model.notify(message) } }
    }

    /// What the plans depend on: a change in any of these computes them again.
    private struct PlanKey: Equatable {
        var focused: AccountCopy?
        var accounts: [AccountCopy]
        var status: AccountStatus?
        var pass: Int

        @MainActor init(model: AppModel) {
            focused = model.focusedAccount
            accounts = model.accounts
            status = model.focusedAccount.flatMap { model.status[$0.id] }
            pass = model.fullPassCount
        }
    }

    private func updateActivity() {
        model.setActive(appActive && scenePhase != .background)
    }
}

/// Chooses the page for the selection and load state.
struct PageRouter: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            if model.loadState == .loading {
                LoadingPage()
            } else if case .failed(let message) = model.loadState {
                FailedPage(message: message) { Task { await model.refresh() } }
            } else {
                switch model.selection {
                // These pages show what accounts hold, so without one they say so.
                case .sessions where model.accounts.isEmpty:
                    NoAccountPage(model: model, title: "Sessions", symbol: "bubble.left.and.bubble.right", text: "Conversations you start with any account show up here.")
                case .projects where model.accounts.isEmpty:
                    NoAccountPage(model: model, title: "Projects", symbol: "folder", text: "Folders you work in with Claude show up here.")
                case .skills where model.accounts.isEmpty:
                    NoAccountPage(model: model, title: "Skills", symbol: "puzzlepiece.extension", text: "Skills are read from the folders of each account.")
                case .agents where model.accounts.isEmpty:
                    NoAccountPage(model: model, title: "Agents", symbol: "person.crop.square", text: "Agents and commands are read from the folders of each account.")
                case .plugins where model.accounts.isEmpty:
                    NoAccountPage(model: model, title: "Plugins", symbol: "shippingbox", text: "Plugins and marketplaces are read from the folders of each account.")
                case .mcp where model.accounts.isEmpty:
                    NoAccountPage(model: model, title: "MCP servers", symbol: "point.3.connected.trianglepath.dotted", text: "MCP servers are read from the files of each account.")
                case .unused where model.accounts.isEmpty:
                    NoAccountPage(model: model, title: "Unused", symbol: "minus.circle", text: "What each account has is compared with what its conversations used.")
                case .home, nil: HomePage(model: model)
                case .overview: OverviewPage(model: model)
                case .account(let id):
                    if let account = model.account(id: id) { AccountPage(model: model, account: account) } else { LoadingPage() }
                case .sessions: SessionsPage(model: model)
                case .projects: ProjectsPage(model: model)
                case .project(let id): ProjectPage(model: model, id: id)
                case .skills: SkillsPage(model: model)
                case .agents: AgentsPage(model: model)
                case .plugins: PluginsPage(model: model)
                case .mcp: McpPage(model: model)
                case .instructions: InstructionsPage(model: model)
                case .unused: UnusedPage(model: model)
                case .usage: UsagePage(model: model)
                case .limits: LimitsPage(model: model)
                case .backups: BackupsPage(model: model)
                case .activity: ActivityPage(model: model)
                case .health: HealthPage(model: model)
                case .settings: SettingsPage(model: model)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LoadingPage: View {
    var body: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Reading accounts").font(.system(size: 12.5)).foregroundStyle(Tone.soft)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NoAccountPage: View {
    let model: AppModel
    var title: String
    var symbol: String
    var text: String

    var body: some View {
        Page {
            PageHead(title, subtitle: "No account yet.")
            EmptyNote(symbol: symbol, title: "Add your first account", text: text) {
                Button { model.presentAddAccount() } label: { IconLabel("Add an account", symbol: "plus") }.buttonStyle(.key)
            }
        }
    }
}

private struct FailedPage: View {
    var message: String
    var retry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            IconTile(symbol: Glyph.warn, size: 52, tint: Tone.warn)
            Text("The account list could not be read").font(.system(size: 17, weight: .semibold))
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(Tone.soft)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .textSelection(.enabled)
            Text("Nothing was changed.").font(.system(size: 12)).foregroundStyle(Tone.faint)
            Button("Try again", action: retry).buttonStyle(.key)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shown when any testing override is in effect, so a window working against anything but the real setup says so.

/// A message at the top of the window for a moment.
private struct ToastView: View {
    var text: String
    var actionLabel: String?
    var act: () -> Void
    var close: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(Tone.text)
                .lineLimit(3)
                .frame(maxWidth: 480, alignment: .leading)
            if let actionLabel {
                Button(actionLabel, action: act)
                    .buttonStyle(.lineSmall)
            }
            Button("Close", action: close)
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Tone.soft)
                .padding(.horizontal, 8)
        }
        .padding(.vertical, 8)
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Tone.thumb).shadow(color: .black.opacity(0.35), radius: 14, y: 8))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tone.lineStrong, lineWidth: 1) }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// File menu entry: New Account, Command-N.
public struct AccountCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Commands {
        CommandGroup(after: .appInfo) {
            if model.updates.isAvailable {
                Button("Check for Updates…") { model.updates.checkNow() }
            }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Account…") {
                showWindow()
                model.presentAddAccount()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(model.activeSheet != nil || model.legacyImportPending || model.onboarding != nil)
        }
        CommandGroup(replacing: .help) {
            Button("Welcome to \(Brand.productName)") {
                showWindow()
                model.startOnboarding()
            }
            .disabled(model.activeSheet != nil || model.legacyImportPending || model.onboarding != nil)
        }
    }

    /// With the menu bar item on, the app can be running with its window closed.
    private func showWindow() { openWindow(id: "main") }
}

/// View menu entry: Refresh, Command-R.
public struct RefreshCommands: Commands {
    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Commands {
        CommandGroup(before: .toolbar) {
            Button("Refresh") {
                Task { await model.refresh() }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(model.isRefreshing)
            Divider()
        }
    }
}

/// Moving around and the main actions from the menu bar of macOS. The Settings page lists these same shortcuts.
public struct NavigationCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { go(.settings) }.keyboardShortcut(",", modifiers: .command)
        }
        CommandMenu("Go") {
            Button("Home") { go(.home) }.keyboardShortcut("1", modifiers: .command)
            Button("Sessions") { go(.sessions) }.keyboardShortcut("2", modifiers: .command)
            Button("Projects") { go(.projects) }.keyboardShortcut("3", modifiers: .command)
            Button("All Accounts") { go(.overview) }.keyboardShortcut("4", modifiers: .command)
            Divider()
            Button("Activity") { go(.activity) }.keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Run Health Checks") {
                go(.health)
                Task { await model.runHealthChecks(refreshFirst: true) }
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Back Up Now") {
                go(.backups)
                Task { await model.backups.prepareBackup() }
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .disabled(model.activeSheet != nil || model.writeGate.busyReason != nil)
        }
        CommandMenu("Accounts") {
            ForEach(Array(model.accounts.prefix(9).enumerated()), id: \.element.id) { index, account in
                Button("Open \(account.label)") { model.open(accountId: account.id) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
                    .disabled(model.openKey(for: account).disabledReason != nil)
            }
        }
    }

    private func go(_ page: Selection) {
        openWindow(id: "main")
        model.selection = page
    }
}
