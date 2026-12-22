import SwiftUI
import ClaudeAccountsCore

/// Adding an account in four steps: name and badge, what gets created, the shell file change for a second
/// approval, and the sign-in instruction. Nothing is written before Create.
///
/// One picture stays through the steps: the three places the account shows up (Applications, this app, Terminal),
/// live while the name is typed and ticked as each place is made.
struct AddAccountSheet: View {
    @Bindable var model: AddAccountModel
    let app: AppModel
    @FocusState private var nameFocused: Bool

    var body: some View {
        Group {
            switch model.step {
            case .form, .cancelled: form
            case .preview:
                if let plan = model.plan { preview(plan) }
            case .creating: creating
            case .aliasReview, .applyingAlias: alias
            case .done: done
            case .failed: failed
            }
        }
        .onChange(of: model.step) { _, step in
            if step == .cancelled { app.dismissAddAccount() }
        }
    }

    private var mainLabel: String { app.mainAccount?.label ?? "your main account" }

    private var label: String { model.plan?.account.label ?? model.label.trimmingCharacters(in: .whitespaces) }

    private var command: String { model.plan?.aliasName ?? "claude\(model.number)" }

    /// The account as it would look, for the live picture.
    private var sketch: AccountCopy {
        model.plan?.account ?? AccountCopy(
            id: slug(model.label), label: label.isEmpty ? "New account" : label, badge: model.badge, isDefault: false,
            dataDir: "", color: model.color.rawValue
        )
    }

    // MARK: Step 1

    private var form: some View {
        AddFrame(
            current: 0, title: "Add an account", sub: "Its own sign-in and window, sharing \(mainLabel)'s work."
        ) {
            AccountPlaces(account: sketch, command: command)
            VStack(spacing: 12) {
                TextField("Name it, for example Work", text: $model.label)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16, weight: .medium))
                    .multilineTextAlignment(.center)
                    .focused($nameFocused)
                    .frame(height: 40)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Tone.desk))
                    .overlay {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(nameFocused ? Tone.accentLine : Color.clear, lineWidth: 1.5)
                    }
                    .accessibilityLabel("Name")
                HStack(spacing: 10) {
                    Text("Badge").font(.system(size: 12.5)).foregroundStyle(Tone.soft)
                    TextField("W", text: $model.badge)
                        .multilineTextAlignment(.center)
                        .insetField()
                        .frame(width: 64)
                        .help("1 to 3 letters or digits")
                        .accessibilityLabel("Badge, 1 to 3 letters or digits")
                    Spacer(minLength: 12)
                    Text("Colour").font(.system(size: 12.5)).foregroundStyle(Tone.soft)
                    ColourSwatches(selection: Binding(
                        get: { AccountColor(rawValue: model.color.rawValue) ?? .jade },
                        set: { model.color = $0.badgeColor; model.colorChosen = true }
                    ), choices: AccountColor.allCases.filter { $0 != .cobalt })
                }
            }
            if let message = model.validationMessage, !model.label.isEmpty {
                SheetNote(text: message)
            } else if let refusal = model.refusal {
                SheetNote(text: refusal, kind: .danger)
            }
            if let notice = model.notice { SheetNote(text: notice) }
        } leading: {
            Button("Cancel") { model.cancel() }
                .buttonStyle(.capsuleSmall)
                .keyboardShortcut(.cancelAction)
        } trailing: {
            Button("Continue") { Task { await model.showPreview() } }
                .buttonStyle(.keySmall)
                .keyboardShortcut(.defaultAction)
                .disabled(model.validationMessage != nil || model.isPlanning)
                .reason(model.validationMessage)
        }
        .onAppear { nameFocused = true }
    }

    // MARK: Step 2

    private func preview(_ plan: AddAccountPlan) -> some View {
        AddFrame(current: 1, title: "Create \(plan.account.label)?", sub: "This is everything that gets made. Nothing else changes.") {
            AccountPlaces(account: plan.account, command: plan.aliasName)
            RowPanel {
                MadeRow(
                    symbol: Glyph.launcher, title: "\(launcherName(plan)) in Applications",
                    text: "Opens \(plan.account.label) in its own window", path: plan.launcherPath
                )
                FaintDivider()
                MadeRow(symbol: Glyph.terminal, title: "Terminal settings", text: sharedText(plan), path: plan.cliFolder)
                FaintDivider()
                MadeRow(
                    symbol: Glyph.folder, title: "Claude data",
                    text: "Claude makes it the first time you open \(plan.account.label)", path: plan.dataFolder
                )
                FaintDivider()
                MadeRow(
                    symbol: Glyph.list, title: "Account list",
                    text: "\(plan.account.label) is added. The list is backed up first.", path: plan.configPath
                )
            }
            if let main = plan.defaultEntry {
                SheetNote(text: "No main account is listed yet, so the normal Claude copy is added first as \(main.label).")
            }
            if let reason = model.writeBusyReason { SheetNote(text: reason, kind: .warn) }
            if let refusal = model.refusal { SheetNote(text: refusal, kind: .danger) }
        } leading: {
            Button("Back") { model.back() }.buttonStyle(.capsuleSmall)
            Button("Cancel") { model.cancel() }
                .buttonStyle(.capsuleSmall)
                .keyboardShortcut(.cancelAction)
        } trailing: {
            Button("Create account") { Task { await model.create() } }
                .buttonStyle(.keySmall)
                .keyboardShortcut(.defaultAction)
                .disabled(model.writeBusyReason != nil)
                .reason(model.writeBusyReason)
        }
    }

    private func launcherName(_ plan: AddAccountPlan) -> String {
        URL(fileURLWithPath: plan.launcherPath).deletingPathExtension().lastPathComponent
    }

    private func sharedText(_ plan: AddAccountPlan) -> String {
        let whole = plan.sharedItems.filter { !$0.hasPrefix("skills/") }
        let skills = plan.sharedItems.count - whole.count
        var names = whole.map { $0 == "projects" ? "transcripts" : $0 }
        if skills > 0 { names.append("skills") }
        let main = app.mainAccount?.label ?? "the main account"
        if names.isEmpty { return "Its own settings and sign-in. \(main) has nothing to share yet." }
        return "Reads \(main)'s \(list(names))"
    }

    private func list(_ names: [String]) -> String {
        guard names.count > 1, let last = names.last else { return names.joined() }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    private var creating: some View {
        AddFrame(current: 1, title: "Creating \(label)", sub: "This takes a moment.") {
            AccountPlaces(account: sketch, command: command)
            SheetProgress(text: "Making the folder, the launcher and the list entry")
                .frame(maxWidth: .infinity)
        } leading: {
            EmptyView()
        } trailing: {
            EmptyView()
        }
    }

    // MARK: Step 3

    private var alias: some View {
        let path = model.aliasReview?.zshrcPath ?? "~/.zshrc"
        let file = URL(fileURLWithPath: path).lastPathComponent
        return AddFrame(
            current: 2, title: "Add the \(command) command?",
            sub: "One change to \(file), inside this app's own block. The file is backed up first."
        ) {
            AccountPlaces(account: sketch, command: command, made: [.applications, .app])
            if let review = model.aliasReview {
                if let problem = review.problem { SheetNote(text: problem, kind: .warn) }
                if !review.conflicts.isEmpty {
                    SheetNote(
                        text: "\(file) already defines \(review.conflicts.joined(separator: ", ")) outside this app's block. The block comes later in the file, so what it writes would replace yours. Rename or remove yours first, or skip this step.",
                        kind: .warn
                    )
                }
                DiffBox(lines: review.diff).help(abbreviated(path))
            }
            if let error = model.aliasError { SheetNote(text: error, kind: .danger) }
            if let notice = model.notice { SheetNote(text: notice) }
            if let reason = model.writeBusyReason { SheetNote(text: reason, kind: .warn) }
            if model.step == .applyingAlias { SheetProgress(text: "Writing \(file)") }
        } leading: {
            Button("Skip") { model.skipAlias() }
                .buttonStyle(.capsuleSmall)
                .keyboardShortcut(.cancelAction)
                .disabled(model.step == .applyingAlias)
        } trailing: {
            Button("Add command") { Task { await model.applyAlias() } }
                .buttonStyle(.keySmall)
                .keyboardShortcut(.defaultAction)
                .disabled(
                    model.step == .applyingAlias || model.aliasReview?.problem != nil || model.aliasReview?.hasChange != true
                        || model.writeBusyReason != nil
                )
        }
    }

    // MARK: Step 4

    private var done: some View {
        let added = model.aliasApplied == true
        return AddFrame(current: 3, title: "\(label) is ready", sub: "One thing left: sign in to it.") {
            AccountPlaces(account: sketch, command: command, made: added ? [.applications, .app, .terminal] : [.applications, .app])
            VStack(alignment: .leading, spacing: 10) {
                NextStep(number: 1, text: "Open \(label).")
                NextStep(number: 2, text: "Sign in with that account's email code. This app never sees your password.")
                NextStep(number: 3, text: "Come back and bring your conversations in.")
            }
            .padding(.horizontal, 4)
            if added {
                SheetNote(text: "Open a new terminal tab to use \(command).")
            } else if let line = model.aliasText {
                SheetNote(text: "The shell file was not changed. To use \(command), add this line to it yourself:")
                MonoBox(lines: [line])
            } else {
                SheetNote(text: "You can add the terminal command later.")
            }
        } leading: {
            Button("Later") { app.dismissAddAccount() }
                .buttonStyle(.capsuleSmall)
                .keyboardShortcut(.cancelAction)
        } trailing: {
            Button("Open \(label)") {
                let id = model.createdAccountId
                app.dismissAddAccount()
                if let id { app.open(accountId: id) }
            }
            .buttonStyle(.keySmall)
            .keyboardShortcut(.defaultAction)
        }
    }

    private var failed: some View {
        SheetFrame(symbol: Glyph.warn, danger: true, title: "The account could not be created", sub: nil) {
            SheetNote(text: model.error ?? "Unknown error", kind: .danger)
            if model.rollbackNotes.isEmpty {
                Text("Nothing was written.").font(.system(size: 12.5)).foregroundStyle(Tone.soft)
            }
            ForEach(model.rollbackNotes, id: \.self) { note in
                Text(note).font(.system(size: 12.5)).foregroundStyle(Tone.soft).fixedSize(horizontal: false, vertical: true)
            }
        } footer: {
            Button("Done") { app.dismissAddAccount() }
                .buttonStyle(.keySmall)
                .keyboardShortcut(.defaultAction)
        }
    }
}

/// The frame of the four steps: where you are, a centred title, the content, and the buttons at both ends.
private struct AddFrame<Content: View, Leading: View, Trailing: View>: View {
    var current: Int
    var title: String
    var sub: String
    @ViewBuilder var content: Content
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    @State private var contentHeight: CGFloat = 0
    private let maxContentHeight: CGFloat = 380

    var body: some View {
        VStack(spacing: 0) {
            StepTrail(current: current)
            VStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Tone.text)
                    .accessibilityAddTraits(.isHeader)
                Text(sub)
                    .font(.system(size: 13))
                    .foregroundStyle(Tone.soft)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 16)
            ScrollView(.vertical) {
                VStack(spacing: 14) {
                    content
                }
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: contentHeight > 0 ? min(contentHeight, maxContentHeight) : nil)
            .padding(.top, 18)
            HStack(spacing: 8) {
                leading
                Spacer(minLength: 0)
                trailing
            }
            .padding(.top, 22)
        }
        .padding(22)
        .frame(width: 560)
        .sheetSurface()
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

/// The four steps in a row; the current one is filled, the finished ones are ticked.
private struct StepTrail: View {
    var current: Int
    private let names = ["Name", "Check", "Command", "Sign in"]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(names.indices, id: \.self) { index in
                HStack(spacing: 5) {
                    if index < current { Symbol(Glyph.check, size: 9) }
                    Text(names[index])
                }
                .font(.system(size: 11.5, weight: index == current ? .semibold : .regular))
                .foregroundStyle(index == current ? Tone.text : (index < current ? Tone.soft : Tone.faint))
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Capsule().fill(index == current ? Tone.chosen : Color.clear))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(current + 1) of \(names.count), \(names[current])")
    }
}

/// Where an account shows up: its launcher in Applications, its row in this app, its command in Terminal.
struct AccountPlaces: View {
    enum Place { case applications, app, terminal }

    let account: AccountCopy
    var command: String
    var made: Set<Place> = []

    var body: some View {
        HStack(spacing: 7) {
            tile("In Applications", .applications) {
                VStack(spacing: 8) {
                    AppIconBadge(account: account, size: 46, ring: Tone.solid)
                    Text(launcherName).font(.system(size: 11.5)).foregroundStyle(Tone.text).lineLimit(1)
                }
            }
            tile("In this app", .app) {
                HStack(spacing: 8) {
                    Avatar(account: account, size: 22)
                    Text(account.label).font(.system(size: 13, weight: .medium)).foregroundStyle(Tone.text).lineLimit(1)
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Tone.chosen))
            }
            tile("In Terminal", .terminal) {
                Text(command)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Tone.text)
                    .lineLimit(1)
                    .padding(.horizontal, 11)
                    .frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Tone.desk))
            }
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: Metrics.stageRadius, style: .continuous).fill(Tone.desk))
    }

    private func tile<Picture: View>(_ caption: String, _ place: Place, @ViewBuilder picture: () -> Picture) -> some View {
        VStack(spacing: 8) {
            picture()
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 68, maxHeight: 68)
            HStack(spacing: 4) {
                if made.contains(place) { Symbol(Glyph.ok, size: 11).foregroundStyle(Tone.fine) }
                Text(caption).font(.system(size: 11.5)).foregroundStyle(Tone.soft)
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Tone.row))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(caption): \(place == .terminal ? command : account.label)\(made.contains(place) ? ", made" : "")")
    }

    private var launcherName: String {
        let name = (try? LauncherNaming.bundleName(label: account.label)) ?? "Claude – \(account.label).app"
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

/// One thing Create makes, in words; the full path is in the tooltip.
private struct MadeRow: View {
    var symbol: String
    var title: String
    var text: String
    var path: String

    var body: some View {
        HStack(spacing: 11) {
            IconTile(symbol: symbol, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tone.text).lineLimit(1)
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(Tone.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .help(abbreviated(path))
        .accessibilityElement(children: .combine)
    }
}

/// A numbered thing to do after the account is made.
private struct NextStep: View {
    var number: Int
    var text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(Tone.soft)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Tone.chosen))
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Tone.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The five colours as small discs; the chosen one has a ring.
struct ColourSwatches: View {
    @Binding var selection: AccountColor
    var choices: [AccountColor] = AccountColor.allCases

    var body: some View {
        HStack(spacing: 10) {
            ForEach(choices, id: \.self) { color in
                Button { selection = color } label: {
                    Circle()
                        .fill(color.color)
                        .frame(width: 22, height: 22)
                        .overlay {
                            if color == selection { Circle().strokeBorder(Tone.text, lineWidth: 2).padding(-3) }
                        }
                        .padding(3)
                }
                .buttonStyle(PressScale())
                .accessibilityLabel(color.displayName)
                .accessibilityAddTraits(color == selection ? .isSelected : [])
            }
        }
    }
}
