import SwiftUI
import ClaudeAccountsCore

private func bytesText(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

private func number(_ n: Int) -> String {
    n.formatted(.number)
}

// MARK: Sharing

/// Switching one item between shared and the account's own copy: exact size, the acknowledgement a large switch needs,
/// and the progress with Cancel while it runs.
struct ShareSheet: View {
    let model: AppModel

    private var share: ShareModel { model.share }
    private var accountLabel: String { share.accountId.flatMap { model.account(id: $0)?.label } ?? "this account" }

    private func itemName(_ item: ShareItem) -> String {
        switch item {
        case .projects: return "transcripts"
        case .claudeMD: return "CLAUDE.md"
        case .agents: return "agents"
        case .skill(let name): return "the skill \(name)"
        }
    }

    var body: some View {
        if let pending = share.pending {
            let name = itemName(pending.plan.item)
            let toShared = pending.plan.target == .shared
            SheetFrame(
                symbol: Glyph.accounts,
                title: toShared ? "Share \(name) with \(share.mainLabel)?" : "Give \(accountLabel) its own \(name)?",
                sub: toShared
                    ? "\(accountLabel) will read \(share.mainLabel)'s copy." + (pending.movesToTrash != nil ? " Its own copy goes to the Trash, where you can put it back." : "")
                    : "\(share.mainLabel)'s copy is copied to \(accountLabel). From then on they change separately."
            ) {
                if let reason = pending.plan.blockedReason {
                    SheetNote(text: reason, kind: .warn)
                } else if pending.hasNothingToDo {
                    SheetNote(text: "Nothing to do: it is already that way.")
                } else {
                    SheetFact(label: "Size", value: pending.sizeText)
                    if pending.requiresExplicitConfirm {
                        Toggle(isOn: Bindable(share).largeSwitchAcknowledged) {
                            Text(toShared ? "Move \(pending.sizeText) to the Trash. It can be put back from there." : "Copy \(pending.sizeText). This takes several minutes.")
                        }
                        .toggleStyle(.check)
                        .disabled(share.isSwitching)
                    }
                    if share.isSwitching {
                        SheetProgress(text: toShared ? "Switching" : "Copying \(pending.sizeText)")
                    }
                }
            } footer: {
                if share.isSwitching {
                    Button("Cancel") { share.cancelSwitch() }.buttonStyle(.capsuleSmall)
                } else {
                    let closeOnly = pending.isBlocked || pending.hasNothingToDo
                    Button(closeOnly ? "Close" : "Cancel") { share.cancelPending() }
                        .buttonStyle(.capsuleSmall)
                        .keyboardShortcut(.cancelAction)
                    if !closeOnly {
                        Button(pending.movesToTrash != nil ? "Move to the Trash and share" : (toShared ? "Share" : "Make own copy")) {
                            Task { await share.confirmPending() }
                        }
                        .buttonStyle(.keySmall)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!share.canConfirmPending || share.isWriteGateHeld)
                        .reason(pending.requiresExplicitConfirm && !share.largeSwitchAcknowledged ? "Tick the box first" : nil)
                    }
                }
            }
        } else if share.isSwitching {
            SheetFrame(symbol: Glyph.accounts, title: "Changing what \(accountLabel) shares", sub: nil) {
                SheetProgress(text: "Working")
            } footer: {
                Button("Cancel") { share.cancelSwitch() }.buttonStyle(.capsuleSmall)
            }
        }
    }
}

// MARK: Bringing conversations in

struct BringInSheet: View {
    let model: AppModel

    var body: some View {
        let panel = model.syncPanel
        let account = model.bringInAccountId.flatMap { model.account(id: $0) }
        let label = account?.label ?? "this account"
        // Only a plan made for the account the dialog names is shown or applied.
        let planned = account != nil && panel.destinationId == account?.id
        let plan = planned ? panel.plan : nil
        let adds = plan?.sources.reduce(0) { $0 + $1.adds } ?? 0
        let refreshes = plan?.sources.reduce(0) { $0 + $1.refreshes } ?? 0
        let layouts = plan?.sources.compactMap(\.layout).filter(\.hasChanges) ?? []
        let filed = layouts.reduce(0) { $0 + $1.assignmentsChanged }
        let pinned = layouts.reduce(0) { $0 + $1.pinsCopied }
        let applying = panel.phase == .applying
        let reason = planned ? panel.syncDisabledReason : "Working out what to bring in…"
        SheetFrame(
            symbol: Glyph.chats, title: "Bring \(AccountSummary.conversations(adds + refreshes)) into \(label)?",
            sub: "Nothing is removed, and you can undo it."
        ) {
            SheetFact(label: "New", value: number(adds))
            SheetFact(label: "Continued elsewhere", value: number(refreshes))
            if !layouts.isEmpty { SheetFact(label: "Sidebar folders", value: "\(number(filed)) filed, \(number(pinned)) pinned") }
            if let account, SidebarSectionsMode(for: account) == .ask {
                Toggle(isOn: Binding(get: { panel.includeLayout }, set: { on in Task { await panel.setIncludeLayout(on) } })) {
                    Text("Also copy the sidebar folders this time")
                }
                .toggleStyle(.check)
                .disabled(applying)
            }
            if let plan {
                ForEach(plan.refusals + plan.failures, id: \.self) { SheetNote(text: $0, kind: .warn) }
                ForEach(plan.notes, id: \.self) { SheetNote(text: $0) }
                if let text = plan.missingSectionsText { SheetNote(text: "\(text). \(Brand.productName) cannot, but the account's Setup tab has a prompt that has Claude do it.") }
            }
            if applying {
                SheetProgress(text: "Bringing them in")
            } else if let reason, panel.phase == .ready {
                SheetNote(text: reason, kind: .warn)
            }
        } footer: {
            Button("Cancel") {
                model.bringInAccountId = nil
                Task { await panel.setIncludeLayout(false) }
            }
            .buttonStyle(.capsuleSmall)
            .keyboardShortcut(.cancelAction)
            .disabled(applying)
            Button("Bring in") {
                Task {
                    let applied = await panel.syncNow()
                    model.bringInAccountId = nil
                    await panel.setIncludeLayout(false)
                    announce(applied: applied, label: label, count: adds + refreshes)
                }
            }
            .buttonStyle(.keySmall)
            .keyboardShortcut(.defaultAction)
            .disabled(reason != nil)
            .reason(reason)
        }
    }

    @MainActor
    private func announce(applied: Bool, label: String, count: Int) {
        let panel = model.syncPanel
        if !applied {
            model.notify(panel.notice ?? "Nothing was brought in.")
        } else if let result = panel.result, result.failed > 0 || !result.problems.isEmpty {
            model.notify(([result.summary + "."] + result.problems).joined(separator: " "))
        } else {
            model.notify("\(AccountSummary.conversations(count)) brought into \(label). Backed up first, so it can be undone.")
        }
    }
}

// MARK: Undo

struct UndoSheet: View {
    let model: AppModel

    var body: some View {
        let panel = model.syncPanel
        if let candidate = panel.pendingUndo {
            SheetFrame(symbol: Glyph.undo, title: "Undo the last time?", sub: sentence(candidate), narrow: true) {
                if !candidate.createdHere {
                    SheetNote(text: "It is a run from \(candidate.date.map { When.sentence($0) } ?? "an earlier time") (a launcher or the terminal), the newest that changed this account.")
                }
                Text("Every copy it touches must be closed.")
                    .font(.system(size: 12.5)).foregroundStyle(Tone.soft)
            } footer: {
                Button("Cancel") { panel.cancelUndo() }
                    .buttonStyle(.capsuleSmall)
                    .keyboardShortcut(.cancelAction)
                Button("Undo") { Task { await panel.confirmUndo() } }
                    .buttonStyle(.keyDanger)
                    .keyboardShortcut(.defaultAction)
                    .disabled(panel.isWriteGateHeld)
            }
        }
    }

    private func sentence(_ candidate: UndoCandidate) -> String {
        var parts: [String] = []
        if candidate.added > 0 {
            parts.append("\(candidate.added) added \(candidate.added == 1 ? "conversation moves" : "conversations move") to the Trash")
        }
        if candidate.refreshed > 0 {
            parts.append("\(candidate.refreshed) changed \(candidate.refreshed == 1 ? "one goes" : "ones go") back")
        }
        if parts.isEmpty { return "The run recorded no files, so this changes nothing." }
        return parts.joined(separator: " and ") + ". What is replaced is backed up first."
    }
}

// MARK: Removing

struct RemoveSheet: View {
    @Bindable var model: RemoveAccountModel
    let app: AppModel

    var body: some View {
        if let plan = model.plan {
            if model.isFinished {
                finished(plan)
            } else {
                confirm(plan)
            }
        } else {
            SheetFrame(symbol: Glyph.trash, danger: true, title: "Remove an account", sub: nil, narrow: true) {
                SheetProgress(text: "Checking what removing it involves")
            } footer: {
                Button("Cancel") { app.dismissRemoval() }.buttonStyle(.capsuleSmall).keyboardShortcut(.cancelAction)
            }
        }
    }

    private func confirm(_ plan: RemovalPlan) -> some View {
        let label = plan.account.label
        let mainLabel = app.mainAccount?.label ?? "the main account"
        return SheetFrame(
            symbol: Glyph.trash, danger: true, title: "Remove \(label)?",
            sub: plan.refusal == nil ? "Items move to the Trash, where you can put them back." : nil
        ) {
            if let refusal = plan.refusal {
                SheetNote(text: refusal, kind: .warn)
            } else {
                if let launcher = plan.launcher {
                    SheetItem(symbol: Glyph.launcher, title: "Launcher", mono: launcher)
                } else if let note = plan.launcherNote {
                    SheetItem(symbol: Glyph.launcher, title: "Launcher", text: note)
                }
                SheetItem(symbol: Glyph.list, title: "Account list entry", mono: plan.configPath, text: "Backed up before it changes")
                if plan.aliasChanges {
                    SheetItem(symbol: Glyph.terminal, title: "The command in the terminal", mono: plan.zshrcPath, text: "The file is backed up first")
                    DiffBox(lines: plan.aliasDiff)
                    if let problem = plan.aliasProblem { SheetNote(text: problem, kind: .warn) }
                    if !plan.aliasChange.conflicts.isEmpty {
                        SheetNote(
                            text: "\(plan.aliasChange.conflicts.joined(separator: ", ")) is already defined outside this app's block. Updating adds a later definition that replaces yours.",
                            kind: .warn
                        )
                    }
                    Toggle(isOn: $model.updateShellFile) { Text("Update \(URL(fileURLWithPath: plan.zshrcPath).lastPathComponent) as shown") }
                        .toggleStyle(.check)
                }
                Toggle(isOn: $model.alsoTrashData) {
                    Text("Also trash \(label)'s sign-in, settings and conversation list. \(mainLabel)'s files are not touched.")
                }
                .toggleStyle(.check)
                .disabled(plan.dataFolder == nil && plan.cliFolder == nil)
                if model.alsoTrashData {
                    VStack(alignment: .leading, spacing: 3) {
                        if let data = plan.dataFolder { Text(abbreviated(data)) }
                        if let cli = plan.cliFolder { Text(abbreviated(cli)) }
                        if !plan.cliOwnItems.isEmpty {
                            Text("Moves with them: \(plan.cliOwnItems.sorted().joined(separator: ", "))")
                                .font(.system(size: 11.5)).foregroundStyle(Tone.soft)
                        }
                        if !plan.cliLinks.isEmpty {
                            Text("Links in it are removed as links only. What they point to is not touched.")
                                .font(.system(size: 11.5)).foregroundStyle(Tone.soft)
                        }
                    }
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Tone.soft)
                }
                ForEach([plan.cliNote, plan.dataNote].compactMap { $0 }, id: \.self) { SheetNote(text: $0) }
                if let error = model.error { SheetNote(text: error, kind: .danger) }
                if model.isBusy { SheetProgress(text: "Removing \(label)") }
            }
        } footer: {
            if plan.refusal != nil {
                Button("Close") { app.dismissRemoval() }.buttonStyle(.keySmall).keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel") { app.dismissRemoval() }
                    .buttonStyle(.capsuleSmall)
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isBusy)
                Button("Remove account") { Task { await model.removeAccount() } }
                    .buttonStyle(.keyDanger)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canRemove || model.isWriteGateHeld)
            }
        }
    }

    private func finished(_ plan: RemovalPlan) -> some View {
        SheetFrame(symbol: Glyph.ok, title: "\(plan.account.label) was removed", sub: nil) {
            ForEach(model.log, id: \.self) { line in
                Text(line).font(.system(size: 12.5)).foregroundStyle(Tone.soft).fixedSize(horizontal: false, vertical: true)
            }
            if let error = model.error { SheetNote(text: error, kind: .warn) }
        } footer: {
            Button("Done") { app.dismissRemoval() }.buttonStyle(.keySmall).keyboardShortcut(.defaultAction)
        }
    }
}

// MARK: Launcher

struct RebuildSheet: View {
    let model: AppModel

    var body: some View {
        if let preview = model.launcherRebuild {
            let name = (preview.bundlePath as NSString).lastPathComponent
            let title = name.hasSuffix(".app") ? String(name.dropLast(4)) : name
            SheetFrame(
                symbol: Glyph.refresh, title: "Rebuild the launcher?",
                sub: preview.existed
                    ? "A new \(title) is made in Applications. The current one moves to the Trash once the new one is in place."
                    : "A new \(title) is made in Applications.",
                narrow: true
            ) {
                if let refusal = preview.refusal { SheetNote(text: refusal, kind: .warn) }
            } footer: {
                Button("Cancel") { model.cancelLauncherRebuild() }.buttonStyle(.capsuleSmall).keyboardShortcut(.cancelAction)
                Button("Rebuild") { Task { await model.confirmLauncherRebuild() } }
                    .buttonStyle(.keySmall)
                    .keyboardShortcut(.defaultAction)
                    .disabled(preview.refusal != nil || model.writeGate.isHeld)
                    .reason(preview.refusal)
            }
        }
    }
}

/// Name, badge and colour. Saving rebuilds the launcher, so it waits while the account is open.
struct RenameSheet: View {
    let model: AppModel

    var body: some View {
        if let form = model.rename {
            RenameForm(form: form, app: model)
        }
    }
}

private struct RenameForm: View {
    @Bindable var form: RenameAccountModel
    let app: AppModel

    var body: some View {
        SheetFrame(
            symbol: Glyph.pencil, title: "Name and badge",
            sub: form.original.isDefault ? "The badge and colour change in this app." : "The launcher is rebuilt. Everything else stays.",
            narrow: true
        ) {
            HStack(spacing: 12) {
                Text("Name").font(.system(size: 12.5)).foregroundStyle(Tone.soft).frame(width: 44, alignment: .trailing)
                TextField("Name", text: $form.label).insetField().disabled(form.nameIsLocked).reason(form.lockedNameReason)
            }
            HStack(spacing: 12) {
                Text("Badge").font(.system(size: 12.5)).foregroundStyle(Tone.soft).frame(width: 44, alignment: .trailing)
                TextField("Badge", text: $form.badge).insetField().frame(width: 86)
            }
            HStack(spacing: 12) {
                Text("Colour").font(.system(size: 12.5)).foregroundStyle(Tone.soft).frame(width: 44, alignment: .trailing)
                ColourSwatches(selection: Binding(
                    get: { AccountColor(rawValue: form.color.rawValue) ?? .graphite },
                    set: { form.color = $0.badgeColor }
                ))
            }
            if let message = form.error { SheetNote(text: message, kind: .danger) }
            else if let message = form.validationMessage { SheetNote(text: message) }
            if form.isSaving { SheetProgress(text: "Saving and rebuilding the launcher") }
        } footer: {
            Button("Cancel") { app.dismissRename() }
                .buttonStyle(.capsuleSmall)
                .keyboardShortcut(.cancelAction)
                .disabled(form.isSaving)
            Button("Save") {
                Task {
                    await form.save()
                    if form.savedMessage != nil { app.dismissRename() }
                }
            }
            .buttonStyle(.keySmall)
            .keyboardShortcut(.defaultAction)
            .disabled(form.saveDisabledReason != nil || form.isSaving)
            .reason(form.saveDisabledReason)
        }
    }
}

// MARK: Importing

struct ImportSheet: View {
    let model: AppModel
    @State private var showDetails = false

    var body: some View {
        if let lines = model.legacyImportPreview {
            let blocked = model.legacyImportBlocked
            let failed = model.legacyImportFailed
            SheetFrame(
                symbol: Glyph.list,
                title: failed ? "Setup did not finish" : blocked ? "Setup cannot run yet" : "Set up \(Brand.productName)?",
                sub: failed ? "Some of it may have been done. The details say what." : blocked ? "Nothing was changed." : "Nothing changes until you click Set up."
            ) {
                if blocked {
                    ForEach(problems(in: lines), id: \.self) { SheetNote(text: $0, kind: .warn) }
                } else {
                    SheetItem(symbol: Glyph.list, title: "Your accounts", text: "\(model.accounts.map(\.label).joined(separator: ", ")) are added to this app.")
                    if model.accounts.contains(where: { !$0.isDefault }) {
                        SheetItem(
                            symbol: Glyph.launcher, title: "Apps in your Applications folder",
                            text: "Rebuilt for \(model.accounts.filter { !$0.isDefault }.map(\.label).joined(separator: ", ")). The old ones go to the Trash."
                        )
                    }
                    SheetItem(symbol: Glyph.chats, title: "Left alone", text: "Your conversations, sign-ins and Terminal commands.")
                }
                Button(showDetails ? "Hide details" : "Show details") { showDetails.toggle() }
                    .buttonStyle(.capsuleSmall)
                if showDetails { MonoBox(lines: lines) }
            } footer: {
                Button("Cancel") { model.cancelLegacyImport() }.buttonStyle(.capsuleSmall).keyboardShortcut(.cancelAction)
                Button("Set up") { Task { await model.confirmLegacyImport() } }
                    .buttonStyle(.keySmall)
                    .keyboardShortcut(.defaultAction)
                    .disabled(blocked)
            }
        }
    }

    /// The engine's own reasons it will not run, without their prefix.
    private func problems(in lines: [String]) -> [String] {
        let found = lines.compactMap { line -> String? in
            for prefix in ["refused: ", "error: "] where line.hasPrefix(prefix) { return String(line.dropFirst(prefix.count)) }
            return nil
        }
        return found.isEmpty ? ["Open the details to see why."] : found
    }
}

// MARK: Backups

struct BackupSheet: View {
    @Bindable var backups: BackupsModel

    var body: some View {
        if let pending = backups.pendingBackup {
            let running = backups.phase == .snapshotting || backups.phase == .copyingTranscripts
            SheetFrame(
                symbol: Glyph.backups, title: "Back up now",
                sub: "A dated snapshot in \(abbreviated(pending.destination.path)).", narrow: true
            ) {
                SheetFact(label: "Accounts", value: pending.accounts.formatted(.list(type: .and)))
                SheetFact(label: "Included", value: pending.kinds.isEmpty ? "Only the list of accounts" : pending.kinds.joined(separator: ", "))
                SheetFact(label: "Snapshot", value: "\(number(pending.snapshotFiles)) files")
                if let transcripts = pending.transcripts {
                    SheetFact(
                        label: "Conversation text",
                        value: "\(number(transcripts.newCount)) new, \(number(transcripts.changedCount)) changed, \(bytesText(transcripts.totalBytes))"
                    )
                } else {
                    SheetFact(label: "Conversation text", value: "Not included")
                }
                if let problem = pending.transcriptsProblem { SheetNote(text: problem, kind: .warn) }
                if !backups.isBusy, backups.isWriteGateHeld { SheetNote(text: "Another change is running. Try again when it is done.", kind: .warn) }
                if backups.phase == .snapshotting {
                    SheetProgress(text: "Saving the snapshot")
                } else if backups.phase == .copyingTranscripts {
                    SheetProgress(
                        text: "Copying conversation text",
                        fraction: backups.progress.flatMap { $0.total > 0 ? Double($0.done) / Double($0.total) : nil }
                    )
                }
            } footer: {
                if backups.phase == .copyingTranscripts {
                    Button("Stop") { backups.cancelBackup() }.buttonStyle(.capsuleSmall)
                } else {
                    Button("Cancel") { backups.dismissPendingBackup() }
                        .buttonStyle(.capsuleSmall)
                        .keyboardShortcut(.cancelAction)
                        .disabled(running)
                    Button("Start") { Task { await backups.startBackup() } }
                        .buttonStyle(.keySmall)
                        .keyboardShortcut(.defaultAction)
                        .disabled(backups.isBusy || backups.isWriteGateHeld)
                }
            }
        }
    }
}

struct RestoreSheet: View {
    @Bindable var backups: BackupsModel

    var body: some View {
        if let preview = backups.restorePreview {
            let when = When.sentence(preview.createdAt)
            SheetFrame(
                symbol: Glyph.backups, title: "Restore \(preview.createdAt.formatted(.dateTime.day().month(.wide).hour().minute().locale(Locale(identifier: "en_GB"))))?",
                sub: "Everything replaced is backed up first, so this can be undone."
            ) {
                SheetFact(label: "To replace", value: "\(number(preview.replaces.count)) files")
                SheetFact(label: "To add", value: "\(number(preview.adds.count)) files")
                SheetFact(label: "Already the same", value: "\(number(preview.unchanged)) files")
                ForEach(preview.blocked, id: \.path) { blocked in
                    SheetNote(text: "\(abbreviated(blocked.path)): \(blocked.reason)", kind: .warn)
                }
                if preview.replacesAccountList {
                    SheetNote(text: "The list of accounts goes back too. An account added since this backup leaves the list; its folders stay where they are.", kind: .warn)
                }
                if !preview.hasWork && preview.blocked.isEmpty {
                    SheetNote(text: "Nothing to restore: everything already matches this snapshot.")
                }
                if !preview.replaces.isEmpty || !preview.adds.isEmpty {
                    let all = preview.replaces + preview.adds
                    MonoBox(lines: Array(all.prefix(2).map(abbreviated)), more: max(0, all.count - 2))
                }
                if backups.phase == .restoring { SheetProgress(text: "Restoring \(when)") }
            } footer: {
                Button("Cancel") { backups.cancelRestore() }
                    .buttonStyle(.capsuleSmall)
                    .keyboardShortcut(.cancelAction)
                    .disabled(backups.phase == .restoring)
                Button("Restore") { Task { await backups.confirmRestore() } }
                    .buttonStyle(.keySmall)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!preview.canRestore || backups.isBusy || backups.isWriteGateHeld)
            }
        }
    }
}

struct RestoreTextSheet: View {
    @Bindable var backups: BackupsModel

    var body: some View {
        if let preview = backups.textRestorePreview {
            SheetFrame(
                symbol: Glyph.backups, title: "Bring back conversations?",
                sub: "Only conversations this Mac no longer has are copied back. Nothing that is here is replaced."
            ) {
                if preview.lines.isEmpty {
                    SheetNote(text: "Nothing is missing: every conversation in the text backup is still here.")
                }
                ForEach(preview.lines) { line in
                    SheetFact(label: line.label, value: "\(number(line.files)) files, \(bytesText(line.bytes))")
                }
                if preview.alreadyHere > 0 {
                    SheetFact(label: "Already here", value: "\(number(preview.alreadyHere)) files")
                }
                ForEach(preview.warnings, id: \.self) { SheetNote(text: $0, kind: .warn) }
                if let blocked = preview.blocked { SheetNote(text: blocked, kind: .warn) }
                if let message = backups.message { SheetNote(text: message, kind: .warn) }
                if backups.phase == .restoring { SheetProgress(text: "Copying conversations back") }
            } footer: {
                Button("Cancel") { backups.cancelTextRestore() }
                    .buttonStyle(.capsuleSmall)
                    .keyboardShortcut(.cancelAction)
                    .disabled(backups.phase == .restoring)
                Button("Bring back") { Task { await backups.confirmTextRestore() } }
                    .buttonStyle(.keySmall)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!preview.canRestore || backups.isBusy || backups.isWriteGateHeld)
            }
        }
    }
}

// MARK: Tools

/// The result of the health check, or the install preview and its outcome.
struct ToolsSheet: View {
    let tools: ToolsModel

    var body: some View {
        switch tools.report {
        case .health(let lines):
            SheetFrame(symbol: Glyph.ok, title: "Health check", sub: "Read only. Nothing was changed.") {
                MonoBox(lines: lines)
            } footer: {
                Button("Done") { tools.dismiss() }.buttonStyle(.keySmall).keyboardShortcut(.defaultAction)
            }
        case .installPreview(let lines, let refused):
            SheetFrame(
                symbol: Glyph.terminal, title: "Install the command line tool",
                sub: refused ? "It cannot be installed as it is." : "Nothing is written until you click Install."
            ) {
                MonoBox(lines: lines)
            } footer: {
                Button("Cancel") { tools.dismiss() }.buttonStyle(.capsuleSmall).keyboardShortcut(.cancelAction)
                if !refused {
                    Button("Install") { Task { await tools.confirmInstall() } }
                        .buttonStyle(.keySmall)
                        .keyboardShortcut(.defaultAction)
                        .disabled(tools.isWorking)
                }
            }
        case .installed(let lines):
            SheetFrame(symbol: Glyph.ok, title: "Command line tool", sub: nil) {
                MonoBox(lines: lines)
            } footer: {
                Button("Done") { tools.dismiss() }.buttonStyle(.keySmall).keyboardShortcut(.defaultAction)
            }
        case nil:
            EmptyView()
        }
    }
}
