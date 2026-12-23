import SwiftUI
import ClaudeAccountsCore

/// Backups: what is kept, back up now, restore, and what is and is not in a backup. It reads `BackupsModel`.
struct BackupsPage: View {
    @Bindable var model: AppModel

    private var backups: BackupsModel { model.backups }
    private var safety: SafetyStore { model.workspace.safety }

    /// "12 conversations, skills and agents, instructions and settings": what the backup holds, in words.
    fileprivate static func contents(of row: SnapshotRow) -> String {
        var parts: [String] = []
        if row.sessionCount > 0 { parts.append(Words.plural(row.sessionCount, "conversation")) }
        for area in ["Skills and agents", "Instructions", "Settings", "Sidebar folders"] where row.areaFiles[area, default: 0] > 0 {
            parts.append(area.lowercased())
        }
        let text = parts.count > 1 ? parts.dropLast().joined(separator: ", ") + " and " + (parts.last ?? "") : (parts.first ?? "Nothing in it")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private var totalText: String {
        ByteCountFormatter.string(fromByteCount: backups.snapshots.reduce(0) { $0 + $1.totalBytes }, countStyle: .file)
    }

    private var retentionRow: RetentionRow? {
        RealRetention.build(model.accounts.compactMap { account in
            model.pluginFiles.retention[account.id].map { (account.label, $0) }
        })
    }

    private var writesOff: Bool { backups.isBusy || model.writeGate.isHeld }
    private var backUpOff: Bool { writesOff || !backups.hasSomethingToBackUp }
    private var backUpOffReason: String? {
        model.writeGate.busyReason ?? (backups.hasSomethingToBackUp ? nil : "Choose an account and something to back up.")
    }

    var body: some View {
        let shown = backups.snapshots
        Page {
            PageHead("Backups", subtitle: subtitle(shown.count)) {
                headAction
            }
            ForEach(backups.errors, id: \.self) { error in
                Banner(symbol: Glyph.warn, title: "Something went wrong", text: error, mood: .red).padding(.top, 20)
            }
            if let problem = backups.destinationProblem {
                Banner(symbol: Glyph.warn, title: "The backup folder is out of reach", text: problem, mood: .red).padding(.top, 20)
            }
            notices
            if backups.destination != nil || !shown.isEmpty { space(count: shown.count) }
            backupList(shown)
            WatchWidth { width in
                let wide = width >= 900
                let columns = VStack(alignment: .leading, spacing: 0) { settingsColumn }
                let included = VStack(alignment: .leading, spacing: 0) { includedColumn }
                if wide {
                    HStack(alignment: .top, spacing: 56) {
                        columns.frame(maxWidth: .infinity, alignment: .topLeading)
                        included.frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 34) { columns; included }
                }
            }
            .padding(.top, 40)
            if let message = backups.message {
                Text(message).font(.system(size: 12.5)).foregroundStyle(Tone.soft).padding(.top, 24)
            }
        }
        .task { await backups.load() }
    }

    private func subtitle(_ count: Int) -> String {
        if backups.destinationProblem != nil { return "The backup folder cannot be read." }
        guard let last = backups.lastBackup else {
            return "No backup yet."
        }
        return "Last backup \(WatchDates.ago(last)). \(count) kept, \(totalText)."
    }

    // MARK: Head

    @ViewBuilder
    private var headAction: some View {
        if backups.destination == nil {
            Button { Task { await backups.chooseDestination() } } label: { WatchActionLabel(symbol: "folder", title: "Choose folder") }
                .buttonStyle(.key)
                .disabled(backups.isBusy)
        } else {
            Button { backUpNow() } label: { WatchActionLabel(symbol: "externaldrive", title: "Back up now") }
                .buttonStyle(.key)
                .disabled(backUpOff)
                .reason(backUpOffReason)
        }
    }

    // MARK: Notices

    @ViewBuilder
    private var notices: some View {
        if backups.destination == nil {
            Banner(symbol: "folder", title: "Choose where to keep backups", text: "Backups are dated folders. Pick one on this Mac or on a drive.", mood: .plain)
                .padding(.top, 20)
        } else if model.legacyImportPending {
            Banner(symbol: Glyph.warn, title: "Set the app up before making a backup", text: "Until then every write is refused.", mood: .amber)
                .padding(.top, 20)
        } else if let last = backups.lastBackup, Date().timeIntervalSince(last) > 2 * 86_400 {
            Banner(symbol: Glyph.warn, title: "The last backup is \(WatchDates.ago(last))", text: "Make one before you change anything else.", mood: .amber) {
                Button("Back up now") { backUpNow() }.buttonStyle(.capsule).disabled(backUpOff)
            }
            .padding(.top, 20)
        }
    }

    // MARK: Space

    private func space(count: Int) -> some View {
        let path = backups.destination.map { abbreviated($0.path) }
        return VStack(alignment: .leading, spacing: 0) {
            SectionHead("Space", count: count == 0 ? nil : "\(totalText) in \(Words.plural(count, "backup"))") {
                HStack(spacing: 4) {
                    if let path {
                        Text(path).font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1).truncationMode(.middle)
                        Button("Show in Finder") { showFolder() }.buttonStyle(.quietSmall)
                    }
                }
            }
            if let parts = spaceParts() {
                SpaceBar(parts: parts)
            }
        }
        .padding(.top, 34)
    }

    /// How the bytes of every backup are spread over what is in them, biggest first.
    private func spaceParts() -> [(String, Double, Double, String)]? {
        var bytes: [String: Int64] = [:]
        for snapshot in backups.snapshots { for (area, size) in snapshot.areaBytes { bytes[area, default: 0] += size } }
        let total = bytes.values.reduce(0, +)
        guard total > 0 else { return nil }
        let order = bytes.sorted { $0.value > $1.value }
        let opacities = [0.7, 0.6, 0.42, 0.28, 0.17]
        return order.enumerated().map { index, item in
            (item.key, Double(item.value) / Double(total), opacities[min(index, opacities.count - 1)], ByteCountFormatter.string(fromByteCount: item.value, countStyle: .file))
        }
    }

    // MARK: List

    private func backupList(_ list: [SnapshotRow]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionHead("Backups", count: "\(list.count)")
            if list.isEmpty {
                EmptyNote(
                    symbol: "externaldrive", title: "No backups yet",
                    text: "A backup is a copy of your conversations, skills, agents, instructions and settings."
                ) {
                    if backups.destination != nil {
                        Button("Back up now") { backUpNow() }.buttonStyle(.line).disabled(backUpOff)
                    }
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, row in
                        BackupRow(
                            row: row, latest: index == 0, first: index == 0, canWrite: !writesOff,
                            reason: model.writeGate.busyReason,
                            reveal: { model.reveal(path: row.folder.path) },
                            restore: { Task { await backups.previewRestore(row) } }
                        )
                    }
                }
            }
        }
        .padding(.top, 34)
    }

    // MARK: Settings column

    @ViewBuilder
    private var settingsColumn: some View {
        SectionHead("Options")
        VStack(spacing: 0) {
            if let destination = backups.destination {
                SettingRow(title: "Backup folder", detail: abbreviated(destination.path), first: true) {
                    Button("Change") { Task { await backups.chooseDestination() } }.buttonStyle(.capsule).disabled(backups.isBusy)
                }
            }
            if backups.destination != nil {
                SettingRow(title: "Automatic backups", detail: automaticDetail) {
                    choiceSwitch("Automatic backups", isOn: backups.automaticEnabled) { backups.automaticEnabled = $0 }
                }
                if backups.automaticEnabled {
                    SettingRow(
                        title: "Keep the newest",
                        detail: "After each automatic backup, older ones move to the Trash. Backups you made yourself count too."
                    ) {
                        Picker("Keep the newest", selection: Binding(get: { backups.keepCount }, set: { backups.setKeepCount($0) })) {
                            ForEach(keepChoices, id: \.self) { Text("\($0) backups").tag($0) }
                        }
                        .labelsHidden().pickerStyle(.menu).fixedSize().disabled(backups.isBusy)
                    }
                }
            }
            if backups.transcriptsEnabled {
                SettingRow(
                    title: "Conversation text folder",
                    detail: backups.transcriptsDestination.map { abbreviated($0.path) } ?? "None chosen, so the text is not copied.",
                    first: backups.destination == nil
                ) {
                    Button("Choose") { Task { await backups.chooseTranscriptsDestination() } }.buttonStyle(.capsule).disabled(backups.isBusy)
                }
            }
            if backups.canRestoreText {
                SettingRow(
                    title: "Bring back conversations",
                    detail: "Copies back conversations this Mac no longer has, from the text backup. A conversation that is still here is never replaced.",
                    first: backups.destination == nil && !backups.transcriptsEnabled
                ) {
                    Button("Review") { Task { await backups.previewTextRestore() } }
                        .buttonStyle(.capsule).disabled(!canRestoreText).reason(model.writeGate.busyReason)
                }
            }
            let changes = safety.entries.filter { $0.journal != nil && !$0.what.hasPrefix("Undid") }.count
            SettingRow(
                title: "Before every change",
                detail: changes > 0
                    ? "Always on. \(Words.plural(changes, "change")) in the last \(ActivityReal.days) days were backed up first and can be undone from Activity."
                    : "Always on. Conversations brought in, library edits and plugin changes are backed up first, so they can be undone from Activity.",
                first: backups.destination == nil && !backups.transcriptsEnabled && !backups.canRestoreText,
                lock: true
            ) {
                Button("See Activity") { model.selection = .activity }.buttonStyle(.capsule)
            }
        }
        .padding(.top, 4)

        if let row = retentionRow {
            SectionHead("Terminal conversations").padding(.top, 34)
            SettingRow(title: "Claude Code keeps them for", detail: row.detail, first: true) {
                Picker(
                    "Claude Code keeps them for",
                    selection: Binding(get: { row.selected ?? 0 }, set: { days in Task { await model.pluginFiles.setRetention(days: days) } })
                ) {
                    if row.selected == nil { Text(row.prompt).tag(0) }
                    ForEach(row.choices, id: \.days) { Text($0.title).tag($0.days) }
                }
                .labelsHidden().pickerStyle(.menu).fixedSize().disabled(model.writeGate.isHeld).reason(model.writeGate.busyReason)
            }
            .padding(.top, 4)
        }

        if !backups.accounts.isEmpty {
            SectionHead("Accounts to back up").padding(.top, 34)
            VStack(spacing: 0) {
                ForEach(Array(backups.accounts.enumerated()), id: \.element.id) { index, account in
                    SettingRow(
                        title: account.label, detail: account.history, first: index == 0,
                        mark: AnyView(model.avatar(account.id, size: 26))
                    ) {
                        choiceSwitch(account.label, isOn: backups.choice.includes(account: account.id)) {
                            backups.setAccount(account.id, included: $0)
                        }
                    }
                }
            }
            .padding(.top, 4)
        }
    }

    // MARK: What is taken

    @ViewBuilder
    private var includedColumn: some View {
        SectionHead("What to back up")
        VStack(spacing: 0) {
            ForEach(Array(BackupKind.allCases.enumerated()), id: \.element) { index, kind in
                SettingRow(title: kind.title, detail: detail(of: kind), first: index == 0) {
                    choiceSwitch(kind.title, isOn: backups.choice.includes(kind)) { backups.set(kind, included: $0) }
                }
            }
            SettingRow(
                title: "Conversation text",
                detail: "Everything said in each chosen account. It goes to a folder of its own, and only changes are copied."
            ) {
                choiceSwitch("Conversation text", isOn: backups.transcriptsEnabled) { backups.transcriptsEnabled = $0 }
            }
        }
        .padding(.top, 4)
        if !backups.hasSomethingToBackUp {
            Text("Nothing is chosen. Turn on at least one account and one thing to back up.")
                .font(.system(size: 12.5)).foregroundStyle(Tone.warn).padding(.horizontal, 10).padding(.top, 6)
        }
        IncludedGroup(title: "Never copied", yes: false, items: [
            ("Sign-ins and credentials", "You stay signed in after a restore."),
            ("The Claude apps themselves", nil),
            ("Your project files and code", nil),
        ])
    }

    private func detail(of kind: BackupKind) -> String {
        switch kind {
        case .sessions: "The title and folder of each conversation, so it shows in the sidebar again."
        case .sidebar: "How each account's sidebar is grouped."
        case .library: "Those that live in an account. One that several accounts read is taken once."
        case .instructions: "What you told Claude to always do."
        case .settings: "Each account's command line settings."
        }
    }

    private func choiceSwitch(_ title: String, isOn: Bool, set: @escaping @MainActor @Sendable (Bool) -> Void) -> some View {
        // The closure is wrapped, not passed straight through: Swift 6.3 crashes compiling the direct form.
        Toggle(title, isOn: Binding(get: { isOn }, set: { set($0) }))
            .labelsHidden().toggleStyle(.accentSwitch).disabled(backups.isBusy)
    }

    // MARK: Actions

    private var keepChoices: [Int] {
        (BackupsModel.keepChoices + [backups.keepCount]).reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }.sorted()
    }

    private var canRestoreText: Bool { !writesOff }

    private var automaticDetail: String {
        if backups.automaticEnabled {
            return backups.automaticStatus ?? "Runs once a day while \(Brand.productName) is open, and keeps the newest \(backups.keepCount)."
        }
        return "Backs up once a day while \(Brand.productName) is open, then keeps only the newest ones."
    }

    private func backUpNow() {
        Task { await backups.prepareBackup() }
    }

    private func showFolder() {
        if let destination = backups.destination { model.reveal(path: destination.path) }
    }
}

private struct BackupRow: View {
    var row: SnapshotRow
    var latest: Bool
    var first: Bool
    var canWrite: Bool
    var reason: String?
    var reveal: () -> Void
    var restore: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 14) {
            IconTile(symbol: "shield", size: 28)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(WatchDates.stamp(row.createdAt)).font(.system(size: 14, weight: .medium))
                    if latest { Tag("Latest").padding(.leading, 0) }
                }
                Text(BackupsPage.contents(of: row)).font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 16) {
                Text(Words.plural(row.fileCount, "file")).frame(minWidth: 62, alignment: .trailing)
                Text(ByteCountFormatter.string(fromByteCount: row.totalBytes, countStyle: .file)).frame(minWidth: 62, alignment: .trailing)
                HStack(spacing: 2) {
                    iconButton("folder", "Show in Finder", reveal)
                }
                .opacity(hovering ? 1 : 0)
                .fixedSize()
                Button("Restore", action: restore).buttonStyle(.lineSmall).fixedSize().disabled(!canWrite).reason(reason)
            }
            .font(.system(size: 13)).foregroundStyle(Tone.soft).monospacedDigit()
        }
        .padding(.horizontal, 10).padding(.vertical, 11)
        .frame(minHeight: 52)
        .background(RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous).fill(hovering ? Tone.hover : Color.clear))
        .overlay(alignment: .top) { if !first && !hovering { Rectangle().fill(Tone.line).frame(height: 1).padding(.horizontal, 10) } }
        .onHover { hovering = $0 }
    }

    private func iconButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Symbol(symbol, size: 15).frame(width: 28, height: 28) }
            .buttonStyle(.quiet)
            .help(help)
            .accessibilityLabel(help)
    }
}

/// The bar of how the backups folder space is spread over the kinds of content.
private struct SpaceBar: View {
    /// Label, share of the whole, opacity of its colour and the amount in words.
    var parts: [(label: String, share: Double, opacity: Double, amount: String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GeometryReader { proxy in
                let usable = proxy.size.width - CGFloat(parts.count - 1) * 2
                HStack(spacing: 2) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                        UnevenRoundedRectangle(
                            topLeadingRadius: index == 0 ? 5 : 2, bottomLeadingRadius: index == 0 ? 5 : 2,
                            bottomTrailingRadius: index == parts.count - 1 ? 5 : 2, topTrailingRadius: index == parts.count - 1 ? 5 : 2
                        )
                        .fill(Tone.text.opacity(part.opacity))
                        .frame(width: max(3, usable * part.share))
                    }
                }
            }
            .frame(height: 10)
            WatchFlow(spacing: 22, lineSpacing: 6) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    HStack(spacing: 7) {
                        RoundedRectangle(cornerRadius: 2).fill(Tone.text.opacity(part.opacity)).frame(width: 8, height: 8)
                        Text(part.label)
                        Text(part.amount).fontWeight(.semibold).foregroundStyle(Tone.text).monospacedDigit()
                    }
                    .font(.system(size: 12.5)).foregroundStyle(Tone.soft)
                }
            }
        }
        .padding(.top, 16)
    }
}

private struct SettingRow<Control: View>: View {
    var title: String
    var detail: String
    var first = false
    var lock = false
    var mark: AnyView?
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 14) {
            mark
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 7) {
                    Text(title).font(.system(size: 14, weight: .medium))
                    if lock { Symbol("lock", size: 12).foregroundStyle(Tone.faint) }
                }
                Text(detail).font(.system(size: 12.5)).foregroundStyle(Tone.faint).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) { control }
        }
        .padding(.horizontal, 10).padding(.vertical, 11)
        .frame(minHeight: 52)
        .overlay(alignment: .top) { if !first { Rectangle().fill(Tone.line).frame(height: 1).padding(.horizontal, 10) } }
    }
}

private struct IncludedGroup: View {
    var title: String
    var yes: Bool
    var items: [(String, String?)]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tone.soft)
                .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 2)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .top, spacing: 11) {
                    Symbol(yes ? "checkmark" : (item.0.hasPrefix("Sign-ins") ? "lock" : "xmark"), size: 13)
                        .foregroundStyle(yes ? Tone.fine : Tone.faint).padding(.top, 3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.0).foregroundStyle(yes ? Tone.text : Tone.soft)
                        if let note = item.1 { Text(note).font(.system(size: 12.5)).foregroundStyle(Tone.faint) }
                    }
                }
                .font(.system(size: 13.5))
                .padding(.horizontal, 10).padding(.vertical, 7)
            }
        }
    }
}
