import AppKit
import SwiftUI
import ClaudeAccountsCore

/// The welcome: the words and choices on the left, a drawing of what they do on the right.
struct OnboardingView: View {
    @Bindable var app: AppModel
    @Bindable var flow: OnboardingModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var nameFocused: Bool
    @State private var showLine = false
    @State private var startsAtLogin = false
    @State private var checksUpdates = false

    var body: some View {
        GeometryReader { space in
            HStack(spacing: 0) {
                column.frame(width: min(468, max(420, space.size.width * 0.43)))
                OnboardingStage(app: app, flow: flow)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            flow.checkClaude()
        }
    }

    private var column: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch flow.step {
                    case .welcome: welcome
                    case .name: name
                    case .setUp: setUp
                    case .signIn: signIn
                    case .preferences: preferences
                    case .done: done
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 36)
                .padding(.top, 54)
                .padding(.bottom, 16)
                .id(flow.step)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
            }
            .scrollBounceBehavior(.basedOnSize)
            footer
        }
        .animation(reduceMotion ? nil : Motion.sheet, value: flow.step)
    }

    private var label: String { flow.accountLabel.isEmpty ? "the new account" : flow.accountLabel }

    /// The Claude icon with the new account's badge: what its app looks like.
    private var newIcon: OnboardingIcon {
        .account(flow.accountBadge, (AccountColor(rawValue: flow.accountColor.rawValue) ?? .jade).color)
    }

    private func head(_ title: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 25, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(sub)
                .font(.system(size: 13.5))
                .foregroundStyle(Tone.soft)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 4)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Tone.soft)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Welcome

    @ViewBuilder private var welcome: some View {
        if let found = flow.found {
            if !found.claudeInstalled {
                head("Install Claude first", "\(Brand.productName) runs your accounts inside the Claude desktop app, and it is not on this Mac yet.")
                RowPanel {
                    OnboardingLine(icon: .symbol("arrow.down.app.fill"), title: "Claude for Mac", text: "Free from claude.ai/download") {
                        Button("Download") {
                            if let url = URL(string: "https://claude.ai/download") { NSWorkspace.shared.open(url) }
                        }
                        .buttonStyle(.keySmall)
                    }
                }
                note("\(Brand.productName) notices it as soon as it is in Applications.")
            } else {
                head(
                    found.accounts > 1 ? "Add another Claude account" : "Two Claude accounts, side by side",
                    "Keep work and personal open at the same time, and switch when one runs out. The account you use today stays exactly as it is."
                )
                RowPanel {
                    OnboardingLine(icon: .symbol("person.fill"), title: "Your account is here", text: identity(found)) {
                        OnboardingMark(text: "Found")
                    }
                    FaintDivider()
                    OnboardingLine(icon: .claude, title: "Claude for Mac", text: "In Applications, never changed by \(Brand.productName)") {
                        OnboardingMark(text: "Ready")
                    }
                }
                note("Takes about two minutes. You need the email of the other account.")
            }
        } else {
            SheetProgress(text: "Looking at what is on this Mac")
        }
    }

    private func identity(_ found: OnboardingModel.Found) -> String {
        let parts = [found.email, found.plan.map { "\($0) plan" }].compactMap { $0 }
        return parts.isEmpty ? "The one the Claude app opens" : parts.joined(separator: ", ")
    }

    // MARK: Name

    @ViewBuilder private var name: some View {
        @Bindable var add = flow.add
        head(
            (flow.found?.accounts ?? 0) > 1 ? "Name the new account" : "Name your second account",
            "The name and colour go on its Claude icon, so you always know which one you are in."
        )
        TextField("Work", text: $add.label)
            .textFieldStyle(.plain)
            .font(.system(size: 18, weight: .medium))
            .focused($nameFocused)
            .padding(.horizontal, 14)
            .frame(height: 46)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Tone.row))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(nameFocused ? Tone.accentLine : Color.clear, lineWidth: 1.5)
            }
            .accessibilityLabel("Name")
            .onSubmit { Task { await flow.confirmName() } }
            .onAppear { nameFocused = true }
        HStack(spacing: 8) {
            ForEach(["Work", "Personal", "Client"], id: \.self) { suggestion in
                Button(suggestion) { add.label = suggestion }.buttonStyle(.capsuleSmall)
            }
            Spacer(minLength: 8)
            ColourSwatches(selection: Binding(
                get: { AccountColor(rawValue: add.color.rawValue) ?? .jade },
                set: { add.color = $0.badgeColor; add.colorChosen = true }
            ), choices: AccountColor.allCases.filter { $0 != .cobalt })
        }
        if let message = flow.nameProblem, !add.label.isEmpty { SheetNote(text: message) }
        if let problem = flow.problem { SheetNote(text: problem, kind: .danger) }
    }

    // MARK: Set up

    @ViewBuilder private var setUp: some View {
        let found = flow.found ?? OnboardingModel.Found()
        head("Set up \(label)", "It gets its own app and sign-in. Choose what Claude Code in Terminal takes from your account.")
        RowPanel {
            OnboardingLine(icon: newIcon, title: "Claude – \(label).app", text: "Goes in your Applications folder") { EmptyView() }
        }
        HStack {
            Text("In Terminal").font(.system(size: 13, weight: .semibold))
            Spacer()
            Seg(items: presets, selection: preset)
        }
        .padding(.top, 2)
        RowPanel {
            OnboardingCheck(
                title: "Conversations", text: "Resume the same work from either account",
                count: found.conversations > 0 ? "\(found.conversations)" : "", isOn: $flow.shares.conversations
            )
            FaintDivider()
            OnboardingCheck(
                title: "Instructions", text: found.hasInstructions ? "Your CLAUDE.md" : "You have no CLAUDE.md yet",
                count: "", isOn: $flow.shares.instructions
            )
            FaintDivider()
            OnboardingCheck(title: "Skills", text: "", count: "\(found.skills)", isOn: $flow.shares.skills)
            FaintDivider()
            OnboardingCheck(title: "Agents", text: "", count: "\(found.agents)", isOn: $flow.shares.agents)
            FaintDivider()
            commandRow
            if showLine, let review = flow.command?.review {
                DiffBox(lines: review.diff).padding(.horizontal, 6).padding(.bottom, 6)
            }
        }
        .disabled(flow.isCreating)
        if let review = flow.command?.review {
            if let problem = review.problem {
                SheetNote(text: problem, kind: .warn)
            } else if !review.conflicts.isEmpty {
                SheetNote(
                    text: "Your shell file already defines \(review.conflicts.joined(separator: ", ")). Adding the command would replace yours.",
                    kind: .warn
                )
            }
        }
        if let reason = flow.writeBusyReason { SheetNote(text: reason, kind: .warn) }
        if let problem = flow.problem { SheetNote(text: problem, kind: .danger) }
        if flow.isCreating {
            SheetProgress(text: "Making the folder, the app and the list entry")
        } else if !showLine {
            note("Code inside the Claude app already uses your skills and instructions.")
        }
    }

    private var presets: [Seg<Int>.Item] {
        [.init(id: 0, title: "Share my setup"), .init(id: 1, title: "Start clean")]
    }

    /// Neither half is lit for a mix of the two.
    private var preset: Binding<Int> {
        Binding(
            get: { flow.shares == .all ? 0 : (flow.shares == .nothing ? 1 : 2) },
            set: { flow.shares = $0 == 0 ? .all : .nothing }
        )
    }

    private var commandRow: some View {
        let file = flow.command?.review.zshrcPath
        let shownFile = file.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "~/.zshrc"
        return OnboardingLine(
            icon: .symbol(Glyph.terminal), title: "Add the \(flow.commandName) command",
            text: "One block in \(URL(fileURLWithPath: shownFile).lastPathComponent), backed up first."
        ) {
            HStack(spacing: 10) {
                LinkButton(showLine ? "Hide" : "Show it") { showLine.toggle() }
                Toggle("Add the \(flow.commandName) command", isOn: $flow.wantsCommand)
                    .toggleStyle(.accentSwitch)
                    .labelsHidden()
                    .disabled(flow.command?.review.problem != nil)
            }
        }
    }

    // MARK: Sign in

    private var isDone: Bool {
        if case .done = flow.bring { return true }
        return false
    }

    private var signedIn: Bool {
        if case .signedIn = flow.signIn { return true }
        return false
    }

    @ViewBuilder private var signIn: some View {
        if isDone {
            head("\(label) is ready", "Your things are in. Both accounts can stay open together.")
        } else if signedIn {
            head("\(label) is signed in", "Choose what to bring over to its Claude window.")
        } else {
            head("Now sign in to \(label)", "\(label) is created. Sign in with the other account's email. \(Brand.productName) never sees your password or code.")
        }
        if let problem = flow.commandProblem { SheetNote(text: problem, kind: .warn) }
        if let problem = flow.problem { SheetNote(text: problem, kind: .warn) }
        signInStatus
        if isDone { results } else { choices }
    }

    @ViewBuilder private var signInStatus: some View {
        switch flow.signIn {
        case .notOpened:
            Button("Open \(label) and sign in") { flow.openAccount() }
                .buttonStyle(.key)
        case .waiting:
            RowPanel {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small).frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Waiting for you to sign in").font(.system(size: 13, weight: .medium))
                        note("This moves on once its Code tab is ready.")
                    }
                    Spacer(minLength: 8)
                    Button("I am in") { Task { await flow.confirmSignedIn() } }.buttonStyle(.capsuleSmall)
                }
                .padding(10)
            }
        case .signedIn(let seen):
            RowPanel {
                if seen {
                    OnboardingLine(icon: newIcon, title: label, text: "Ready for your conversations") {
                        OnboardingMark(text: "Signed in")
                    }
                } else {
                    OnboardingLine(icon: .symbol("person.fill"), title: "Open the Code tab in \(label) once", text: "Things can be brought over after that.") {
                        Button("Open \(label)") { flow.openAccount() }.buttonStyle(.capsuleSmall)
                    }
                }
            }
        }
    }

    @ViewBuilder private var choices: some View {
        let waiting = flow.bringable
        Text(signedIn ? "Bring over" : "Once you are in")
            .font(.system(size: 13, weight: .semibold))
            .padding(.top, 2)
        RowPanel {
            OnboardingLine(icon: .symbol(Glyph.chats), title: "My Code conversations", text: "New ones also come in every time \(label) opens") {
                // Counted only once the account is signed in: before that there is nowhere to compare against.
                Text(waiting.map { $0.conversations > 0 ? "\($0.conversations)" : "All here" } ?? "")
                    .font(.system(size: 12))
                    .foregroundStyle(Tone.soft)
            }
            FaintDivider()
            OnboardingCheck(
                title: "My pins and project order", text: "Sidebar folders are not created for you",
                count: waiting.map { $0.pins == 0 ? "" : ($0.pins == 1 ? "1 pin" : "\($0.pins) pins") } ?? "", isOn: $flow.bringPins
            )
        }
        .disabled(flow.bring.isRunning)
        switch flow.bring {
        case .closing: SheetProgress(text: "Closing \(label)", fraction: 0.25)
        case .copying: SheetProgress(text: "Copying your conversations", fraction: 0.65)
        case .opening: SheetProgress(text: "Opening \(label) again", fraction: 0.9)
        case .failed(let reason): SheetNote(text: reason, kind: .warn)
        default: note("\(label) closes for a few seconds while this runs. What it changes can be undone.")
        }
    }

    @ViewBuilder private var results: some View {
        if case .done(let conversations, let pins) = flow.bring {
            RowPanel {
                OnboardingLine(
                    icon: .symbol(Glyph.chats),
                    title: conversations == 1 ? "1 conversation brought in" : "\(conversations) conversations brought in",
                    text: "Undo any time from Activity"
                ) { OnboardingMark(text: "") }
                if pins > 0 {
                    FaintDivider()
                    OnboardingLine(
                        icon: .symbol("pin.fill"), title: pins == 1 ? "1 pin and project order copied" : "\(pins) pins and project order copied",
                        text: "Sidebar folders are not created for you"
                    ) { OnboardingMark(text: "") }
                }
            }
        }
    }

    // MARK: Preferences

    @ViewBuilder private var preferences: some View {
        head("Make it yours", "See how each one looks on the right. You can change them later in Settings.")
        RowPanel {
            OnboardingSwitch(
                symbol: "menubar.rectangle", title: "Show in the menu bar", text: "Limits of every account, one click away",
                isOn: Binding(get: { app.showsMenuBarItem }, set: { app.showsMenuBarItem = $0 })
            )
            FaintDivider()
            OnboardingSwitch(
                symbol: "bell.fill", title: "Warn me before a limit", text: "A notification that says which account has room",
                isOn: Binding(get: { app.workspace.settings.limitAlerts }, set: { on in Task { await app.setLimitAlerts(on) } })
            )
            FaintDivider()
            OnboardingSwitch(
                symbol: "power", title: "Open at login", text: "\(Brand.productName) only, your Claude apps stay closed",
                isOn: Binding(get: { startsAtLogin }, set: { on in app.setStartsAtLogin(on); startsAtLogin = app.startsAtLogin })
            )
            if app.updates.isAvailable {
                FaintDivider()
                OnboardingSwitch(
                    symbol: Glyph.refresh, title: "Check for updates daily", text: "Off unless you turn it on",
                    isOn: Binding(get: { checksUpdates }, set: { on in app.updates.setAutomaticallyChecks(on); checksUpdates = on })
                )
            }
        }
        .onAppear {
            startsAtLogin = app.startsAtLogin
            checksUpdates = app.updates.automaticallyChecks()
        }
    }

    // MARK: Done

    @ViewBuilder private var done: some View {
        head("You are set", "How to move between your accounts.")
        RowPanel {
            OnboardingLine(icon: .symbol("dock.rectangle"), title: "The Dock", text: "Each account is its own Claude icon") { EmptyView() }
            if app.showsMenuBarItem {
                FaintDivider()
                OnboardingLine(icon: .symbol("menubar.rectangle"), title: "The menu bar", text: "See which account has room, then open it") { EmptyView() }
            }
            if flow.commandAdded {
                FaintDivider()
                OnboardingLine(icon: .symbol(Glyph.terminal), title: "Terminal", text: "Type \(flow.commandName) in a new tab for \(label)") { EmptyView() }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 0) {
            leading
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                ForEach(OnboardingModel.Step.allCases, id: \.self) { step in
                    Capsule()
                        .fill(step == flow.step ? Tone.text : Tone.lineStrong)
                        .frame(width: step == flow.step ? 16 : 6, height: 6)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Step \(flow.step.rawValue + 1) of \(OnboardingModel.Step.allCases.count)")
            Spacer(minLength: 12)
            trailing
        }
        .lineLimit(1)
        .padding(.horizontal, 26)
        .padding(.vertical, 20)
    }

    @ViewBuilder private var leading: some View {
        switch flow.step {
        case .welcome:
            LinkButton("Look around first") { app.endOnboarding() }
                .keyboardShortcut(.cancelAction)
        case .name:
            LinkButton("Back") { flow.back() }.keyboardShortcut(.cancelAction)
        case .setUp:
            if !flow.isCreating { LinkButton("Back") { flow.back() }.keyboardShortcut(.cancelAction) }
        case .signIn:
            if !isDone, !flow.bring.isRunning {
                LinkButton(signedIn ? "Skip this" : "Sign in later") { flow.continueFromSignIn() }
            }
        case .preferences, .done:
            EmptyView()
        }
    }

    @ViewBuilder private var trailing: some View {
        switch flow.step {
        case .welcome:
            primary((flow.found?.accounts ?? 0) > 1 ? "Add an account" : "Get started", off: flow.found?.claudeInstalled != true) {
                flow.begin()
            }
        case .name:
            primary("Continue", off: flow.nameProblem != nil) { Task { await flow.confirmName() } }
        case .setUp:
            primary("Create \(label)", off: flow.isCreating || flow.writeBusyReason != nil) { Task { await flow.create() } }
        case .signIn:
            if signedIn, !isDone, flow.canBring {
                primary("Bring them over", off: false) { Task { await flow.bringOver() } }
            } else {
                primary("Continue", off: !signedIn || flow.bring.isRunning) { flow.continueFromSignIn() }
            }
        case .preferences:
            primary("Continue", off: false) { flow.finishPreferences() }
        case .done:
            primary("Open \(Brand.productName)", off: false) { app.endOnboarding() }
        }
    }

    private func primary(_ title: String, off: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.key)
            .keyboardShortcut(.defaultAction)
            .disabled(off)
            .fixedSize()
    }
}

// MARK: - Rows

/// What stands at the start of a row.
enum OnboardingIcon {
    case symbol(String)
    case claude
    case account(String, Color)
}

/// A row of the welcome: an icon, two lines, and something at the end.
struct OnboardingLine<Trailing: View>: View {
    var icon: OnboardingIcon
    var title: String
    var text: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            switch icon {
            case .symbol(let name): IconTile(symbol: name)
            case .claude: Image(nsImage: ClaudeIcon.image).resizable().interpolation(.high).frame(width: 30, height: 30)
            case .account(let letter, let color): AppIconBadge(text: letter, color: color, size: 30, ring: Tone.row)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                if !text.isEmpty {
                    Text(text).font(.system(size: 12)).foregroundStyle(Tone.soft).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(10)
    }
}

/// A row that is ticked or not; the whole row switches it.
struct OnboardingCheck: View {
    var title: String
    var text: String
    var count: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            Toggle(isOn: $isOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    if !text.isEmpty { Text(text).font(.system(size: 12)).foregroundStyle(Tone.soft) }
                }
            }
            .toggleStyle(.check)
            Spacer(minLength: 8)
            Text(count).font(.system(size: 12)).foregroundStyle(Tone.soft)
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 8)
    }
}

/// A setting with a switch at the end.
struct OnboardingSwitch: View {
    var symbol: String
    var title: String
    var text: String
    @Binding var isOn: Bool

    var body: some View {
        OnboardingLine(icon: .symbol(symbol), title: title, text: text) {
            Toggle(title, isOn: $isOn)
                .toggleStyle(.accentSwitch)
                .labelsHidden()
        }
    }
}

/// A green tick, with a word when there is one.
struct OnboardingMark: View {
    var text: String

    var body: some View {
        HStack(spacing: 5) {
            Symbol(Glyph.ok, size: 13)
            if !text.isEmpty { Text(text).font(.system(size: 12, weight: .medium)) }
        }
        .foregroundStyle(Tone.fine)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text.isEmpty ? "Done" : text)
    }
}
