import SwiftUI
import ClaudeAccountsCore

/// Identity, app and command, what is shared with Main, and removing the account.
struct AccountSetupTab: View {
    let model: AppModel
    let account: AccountCopy
    let summary: AccountSummary

    @State private var sidebar: SidebarSetup?

    private var extra: AccountExtra { model.extra(account.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            identity
            appAndCommand
            if summary.isMain { readByOthers } else { sharedWithMain }
            if !summary.isMain { removeZone }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Read again when the app closes: that is when it has saved the sections Claude made.
        .task(id: "\(account.id) \(summary.isOpen)") { sidebar = await model.sidebarSetup(of: account.id) }
    }

    // MARK: Rows

    private func row<Trailing: View>(_ title: String, _ detail: String?, mono: Bool = false, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 14, weight: .medium))
                if let detail {
                    Text(detail).font(mono ? .system(size: 12.5, design: .monospaced) : .system(size: 12.5)).foregroundStyle(Tone.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 10) { trailing() }.font(.system(size: 13)).foregroundStyle(Tone.soft)
        }
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
    }

    private var readOnly: String? { model.writeGate.busyReason }
    private var closedReason: String? { readOnly ?? (summary.isOpen ? "Quit \(summary.label) first." : nil) }

    // MARK: Identity

    private var identity: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHead("Identity").padding(.top, 28)
            row("Name and colour", "\(summary.label), the app is called \(appName)") {
                Avatar(account: account, size: 22)
                Button("Change") { model.presentRename(of: account.id) }.buttonStyle(.lineSmall)
                    // The main account's name is only the app's own label, so it can change while Claude is open.
                    .disabled((summary.isMain ? readOnly : closedReason) != nil)
                    .reason(summary.isMain ? readOnly : closedReason)
            }
            row("Signed in", signedInText) { EmptyView() }
        }
    }

    /// The app's own sign in, then who the Terminal command is signed in as, which is kept apart from it.
    private var signedInText: String {
        var parts = [summary.isSignedIn ? "The app is signed in." : "The app has not signed in yet."]
        if let email = extra.email { parts.append("Terminal is signed in as \(email)" + (extra.plan.map { " on \($0)." } ?? ".")) }
        return parts.joined(separator: " ")
    }

    private var appName: String {
        if account.isDefault { return "Claude" }
        let name = (try? LauncherNaming.bundleName(label: account.label)) ?? "Claude – \(account.label).app"
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    // MARK: App and command

    private var appAndCommand: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHead("App and command").padding(.top, 34)
            let appPath = extra.appPath
            let missing = summary.isMain ? "Claude is not in Applications." : "Not in Applications. Rebuild makes it."
            row(appName + ".app", appPath.map { path in [path, extra.appVersion.map { "version \($0)" }].compactMap { $0 }.joined(separator: ", ") } ?? missing, mono: appPath != nil) {
                if let appPath {
                    Button("Show in Finder") { model.showInFinder(appPath) }.buttonStyle(.lineSmall)
                }
                if !summary.isMain {
                    Button("Rebuild") { Task { await model.previewLauncherRebuild(accountId: account.id) } }.buttonStyle(.lineSmall)
                        .disabled(closedReason != nil).reason(closedReason)
                }
            }
            if let command = summary.command {
                row("Terminal command", "In Terminal, type it to start Claude as \(summary.label)") {
                    CommandChip(text: command)
                    Button("Copy") { model.copyToPasteboard(command) }.buttonStyle(.lineSmall)
                }
            }
        }
    }

    // MARK: Sharing

    private var readByOthers: some View {
        let others = model.accounts.filter { !$0.isDefault }.map(\.label)
        return VStack(alignment: .leading, spacing: 6) {
            SectionHead("Read by other accounts")
            Text(others.isEmpty
                ? "Add another account to share Main's history, instructions, agents and skills with it."
                : "Main is the source. \(others.joined(separator: " and ")) can read its history, instructions, agents and skills, set on their own pages.")
                .font(.system(size: 13.5)).foregroundStyle(Tone.soft).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 34)
    }

    private var sharedWithMain: some View {
        let reason = sharingOffReason(model: model, summary: summary)
        return VStack(alignment: .leading, spacing: 0) {
            SectionHead("Shared with Main").padding(.top, 34)
            Text("When on, \(summary.label) reads Main's copy when you use it in Terminal. The Claude app itself always reads its own.")
                .font(.system(size: 13)).foregroundStyle(Tone.soft).padding(.top, 4).padding(.bottom, 4)
                .fixedSize(horizontal: false, vertical: true)
            if model.share.availability == .noCLIFolder {
                row("\(summary.label) has no folder of its own for Terminal", "There is nothing to share.") { EmptyView() }
            } else if model.share.availability == .sameAsMain {
                row("\(summary.label) already uses Main's folder", "Everything is shared.") { EmptyView() }
            } else {
                shareRow("Conversation history", "Past conversations held in Terminal", item: .projects, reason: reason)
                shareRow("Instructions (CLAUDE.md)", "The file Claude reads every time", item: .claudeMD, reason: reason)
                shareRow("Agents", "Custom agents and commands", item: .agents, reason: reason)
                skillsRow(reason: reason)
                sectionsRow
                if !model.share.staleItems.isEmpty {
                    row(
                        "Left over from an interrupted change",
                        model.share.staleItems.map { abbreviated($0) }.joined(separator: ", ") + ". Nothing here deletes them."
                    ) { EmptyView() }
                }
            }
        }
    }

    private func shareRow(_ title: String, _ detail: String, item: ShareItem, reason: String?) -> some View {
        let on = model.share.state(of: item) == .shared
        return row(title, detail) {
            Text(on ? "Main's" : "Its own")
            Toggle(title, isOn: Binding(get: { on }, set: { to in Task { await model.share.requestSwitch(item, shared: to) } }))
                .labelsHidden().toggleStyle(.accentSwitch)
                .disabled(reason != nil).reason(reason)
        }
    }

    private func skillsRow(reason: String?) -> some View {
        let rows = model.share.skills
        let shared = rows.filter { $0.state == .shared }.count
        return row("Skills", rows.isEmpty ? "Main has no skills yet." : "\(shared) of \(rows.count) shared") {
            Button("Choose") { model.accountTab = .library }.buttonStyle(.lineSmall)
            if !rows.isEmpty {
                Button("Share all") { Task { await model.share.linkAllSkills() } }
                    .buttonStyle(.lineSmall).disabled(reason != nil || shared == rows.count).reason(reason)
            }
        }
    }

    private var sectionsRow: some View {
        let reason = model.writeGate.busyReason ?? (model.mainAccount == nil ? "There is no main account to copy from." : nil)
        let mode = SidebarSectionsMode(for: account)
        let missing = sidebar?.missing ?? []
        let detail = missing.isEmpty
            ? "When you bring conversations in, they are filed into the folders this account already has"
            : "Not here yet: \(missing.joined(separator: ", ")). Only Claude can create folders. Copy the prompt and paste it into a Claude Code session in \(summary.label)."
        return row("Copy Main's sidebar folders and pins", detail) {
            if !missing.isEmpty {
                Button("Copy prompt") { Task { await model.copySidebarSetup(of: account.id) } }.buttonStyle(.lineSmall)
            }
            Picker("Copy sidebar folders and pins", selection: Binding(
                get: { mode },
                set: { new in Task { await model.setSidebarSections(accountId: account.id, to: new) } }
            )) {
                Text("Every time").tag(SidebarSectionsMode.always)
                Text("Ask each time").tag(SidebarSectionsMode.ask)
                Text("Never").tag(SidebarSectionsMode.never)
            }
            .labelsHidden().pickerStyle(.menu).fixedSize()
            .disabled(reason != nil).reason(reason)
        }
    }

    // MARK: Remove

    private var removeZone: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Remove \(summary.label)").font(.system(size: 14, weight: .semibold))
                Text(closedReason ?? "Removes the app and the command. Conversations stay in the data folder.")
                    .font(.system(size: 12.5)).foregroundStyle(Tone.faint)
            }
            Spacer()
            Button("Remove \(summary.label)") { model.presentRemoval(of: account.id) }
                .buttonStyle(.capsuleDanger)
                .disabled(closedReason != nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 22)
        .overlay(alignment: .top) { Rectangle().fill(Tone.line).frame(height: 1) }
        .padding(.top, 40)
    }
}

/// Why the share switches are off right now, or nil when they work.
@MainActor
func sharingOffReason(model: AppModel, summary: AccountSummary) -> String? {
    if summary.isOpen { return "Quit \(summary.label) and its Terminal sessions to change these." }
    if summary.needsAttention { return "Nothing is changed in \(summary.label) until its problem is fixed." }
    if let reason = model.writeGate.readOnlyReason { return reason }
    if model.share.isSwitching || model.share.isWorking { return "A change is running" }
    if model.share.isWriteGateHeld { return "Another change is running" }
    return nil
}
