import SwiftUI
import ClaudeAccountsCore

/// Reorganizing the projects folder: note where everything is, then look where it went and reconnect it all.
/// Everything it says comes from the model.
struct ReorganizeSheet: View {
    let app: AppModel
    @Bindable var model: ReorganizeModel
    /// Opened from the banner's Check, which goes straight to looking.
    var checking = false

    var body: some View {
        SheetFrame(symbol: "folder", title: title, sub: sub) {
            if let failure = model.failure { SheetNote(text: failure, kind: .danger) }
            switch model.stage {
            case .reading: SheetProgress(text: "Reading what Claude knows")
            case .prepare: preparing
            case .noted: noted
            case .review: review
            case .done: SheetNote(text: model.summary)
            }
            if model.working { SheetProgress(text: "Working") }
        } footer: {
            footer
        }
        .task {
            await model.load()
            if checking, model.stage == .noted { await model.check() }
            // What has to be closed is looked at again every second, so the list empties as things are quit.
            while !Task.isCancelled {
                await model.refreshBlockers()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var title: String {
        switch model.stage {
        case .review: "Where your folders went"
        case .done: "Done"
        default: "Reorganize folders"
        }
    }

    private var sub: String {
        switch model.stage {
        case .review: "Nothing changes until you press Reconnect all."
        case .noted: "Move and rename folders in Finder or the Terminal, then press Check."
        case .done: "Claude keeps each folder's conversations, memory and settings."
        default: "Claudock notes where every folder is and copies Claude's history, so it can follow what you move."
        }
    }

    // MARK: Stages

    @ViewBuilder private var preparing: some View {
        row("Folders noted", "\(model.folderCount)")
        row("Copy of history", "\(size(model.copySize)) at most, kept until you delete it")
        if model.missingCount > 0 {
            row("Already gone", Words.plural(model.missingCount, "folder") + ". Each follows only the folder it was in.")
        }
        if !model.unfollowable.isEmpty {
            row("Not followed", "Claude files these in a way a move cannot be followed. Leave them where they are.", mood: Tone.warn)
            MonoBox(lines: model.unfollowable.prefix(4).map(short), more: max(model.unfollowable.count - 4, 0))
        }
    }

    @ViewBuilder private var noted: some View {
        if let notes = app.reorganizing {
            row("Folders noted", "\(notes.folders.filter { $0.number != nil }.count) on \(notes.date.formatted(date: .abbreviated, time: .shortened))")
        }
        copyRow
        SheetNote(text: "Move folders, do not copy them, and keep them on this disk. Quit Claude sessions in the folders you move.")
        HStack { CopyInstructionsButton(text: model.instructions); Spacer() }
    }

    @ViewBuilder private var review: some View {
        if !model.summary.isEmpty { SheetNote(text: model.summary) }
        if model.moved.isEmpty, model.gone.isEmpty, model.refused.isEmpty {
            SheetNote(text: "Nothing has moved yet.")
        }
        ForEach(model.moved, id: \.folder.path) { one in
            Toggle(isOn: Binding(get: { !model.left.contains(one.folder.path) },
                                 set: { on in Task { await model.include(one.folder.path, on) } })) {
                moveLines(one)
            }
            .toggleStyle(.check)
            .disabled(model.working)
        }
        ForEach(model.gone, id: \.folder.path) { one in goneRow(one.folder.path) }
        ForEach(model.refused, id: \.folder) { one in
            row("Not followed", short(one.folder) + ". " + one.why, mood: Tone.warn)
        }
        if !model.held.isEmpty {
            row("Waits", "The new name of these holds the history of a folder that stayed or went missing.", mood: Tone.warn)
            MonoBox(lines: model.held.prefix(4).map(short), more: max(model.held.count - 4, 0))
        }
        if !model.joining.isEmpty {
            row("Joins", "These places have history already. The two are put together, and nothing is replaced.")
            MonoBox(lines: model.joining.prefix(4).map(short), more: max(model.joining.count - 4, 0))
        }
        if let plan = model.plan, !plan.batch.isEmpty {
            row("Comes along", [Words.plural(plan.conversations, "conversation"), Words.plural(plan.memoryNotes, "memory note")].joined(separator: ", "))
            if !plan.rulesLeft.isEmpty {
                row("Rules left", "Permission rules that name an old path stay as they are.")
                MonoBox(lines: Array(plan.rulesLeft.prefix(3)), more: max(plan.rulesLeft.count - 3, 0))
            }
            if !plan.clashingNotes.isEmpty {
                row("Kept beside", "Memory notes both places have: " + plan.clashingNotes.joined(separator: ", "))
            }
        }
        if !model.mentioned.isEmpty {
            row("Still say old paths", "These are yours, so they are not changed.")
            MonoBox(lines: model.mentioned.prefix(6).map(short), more: max(model.mentioned.count - 6, 0))
        }
        if !model.blockers.isEmpty {
            row("Close first", model.blockers.map(app.renameBlockerText).joined(separator: "\n"), mood: Tone.danger)
        }
        copyRow
        if !model.moved.isEmpty || !model.gone.isEmpty {
            SheetNote(text: "Done reorganizing forgets where the folders were. What is not reconnected by then can only be reconnected one at a time.")
        }
    }

    @ViewBuilder private var footer: some View {
        switch model.stage {
        case .reading, .done:
            close("Close")
        case .prepare:
            close("Cancel")
            Button("Prepare") { Task { await model.prepare() } }
                .buttonStyle(.keySmall)
                .keyboardShortcut(.defaultAction)
                .disabled(model.working || model.folderCount == 0)
        case .noted:
            Button("Stop reorganizing") { model.finish() }.buttonStyle(.capsuleSmall)
            Spacer()
            close("Close")
            Button("Check") { Task { await model.check() } }
                .buttonStyle(.keySmall)
                .keyboardShortcut(.defaultAction)
                .disabled(model.working)
        case .review:
            Button("Done reorganizing") { model.finish() }.buttonStyle(.capsuleSmall).disabled(model.working)
            Spacer()
            close("Close")
            Button("Reconnect all") { Task { await model.reconnect() } }
                .buttonStyle(.keySmall)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canReconnect)
        }
    }

    // MARK: Parts

    private func close(_ label: String) -> some View {
        Button(label) { app.dismissCustom() }
            .buttonStyle(.capsuleSmall)
            .keyboardShortcut(.cancelAction)
            .disabled(model.working)
    }

    private func moveLines(_ one: FollowedFolder) -> some View {
        let along = model.along(with: one.folder.path)
        return VStack(alignment: .leading, spacing: 2) {
            Text(short(one.folder.path)).foregroundStyle(Tone.soft)
            HStack(spacing: 6) {
                Image(systemName: "arrow.right").font(.system(size: 9)).accessibilityLabel("moved to")
                Text(short(model.destination(one))).foregroundStyle(Tone.text)
            }
            if along > 0 {
                Text("and \(Words.plural(along, "folder")) inside it").foregroundStyle(Tone.faint)
            }
        }
        .font(.system(size: 11.5, design: .monospaced))
        .lineLimit(1)
        .truncationMode(.middle)
    }

    private func goneRow(_ path: String) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(short(path)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Tone.text)
                    .lineLimit(1).truncationMode(.middle)
                Text(model.plan?.batch.isEmpty == false ? "Not found. Choose where it went after Reconnect all." : "Not found.")
                    .font(.system(size: 11.5)).foregroundStyle(Tone.warn)
            }
            Spacer(minLength: 8)
            if model.plan?.batch.isEmpty != false {
                Button("Choose folder...") { Task { await app.chooseReconnect(for: path) } }.buttonStyle(.capsuleSmall)
            }
        }
    }

    @ViewBuilder private var copyRow: some View {
        if model.copy != nil {
            HStack(spacing: 12) {
                Text("Safety copy").font(.system(size: 12.5)).foregroundStyle(Tone.soft).frame(width: 110, alignment: .leading)
                Button("Show in Finder") { model.showCopy() }.buttonStyle(.quietSmall)
                Button("Delete") { model.deleteCopy() }.buttonStyle(.quietSmall)
                Spacer()
            }
        }
    }

    private func row(_ label: String, _ value: String, mood: Color = Tone.text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).font(.system(size: 12.5)).foregroundStyle(Tone.soft).frame(width: 110, alignment: .leading)
            Text(value).font(.system(size: 12.5)).foregroundStyle(mood)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func short(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    private func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }
}

/// Puts the instructions for the session that does the moving on the clipboard.
struct CopyInstructionsButton: View {
    var text: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.4))
                copied = false
            }
        } label: {
            HStack(spacing: 6) {
                Symbol(copied ? Glyph.check : Glyph.copy, size: 11)
                Text(copied ? "Copied" : "Copy instructions for Claude")
            }
        }
        .buttonStyle(.capsuleSmall)
        .disabled(text.isEmpty)
    }
}

/// Shown on Home and Projects while folders are being moved.
struct ReorganizeBanner: View {
    let app: AppModel
    let notes: Preparation

    var body: some View {
        HStack(spacing: 14) {
            Symbol(Glyph.folder, size: 16).foregroundStyle(Tone.soft)
            VStack(alignment: .leading, spacing: 2) {
                Text("Reorganizing: \(Words.plural(notes.folders.filter { $0.number != nil }.count, "folder")) noted on \(notes.date.formatted(date: .abbreviated, time: .omitted))")
                    .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tone.text)
                Text("Move folders, do not copy them. Quit Claude sessions in the ones you move.")
                    .font(.system(size: 12.5)).foregroundStyle(Tone.soft)
            }
            Spacer(minLength: 8)
            CopyInstructionsButton(text: moveInstructions(notes, home: app.dependencies.context.home))
            Button("Check") { app.presentReorganize(checking: true) }.buttonStyle(.keySmall)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Tone.row))
    }
}

extension AppModel {
    func presentReorganize(checking: Bool = false) {
        let model = ReorganizeModel(app: self)
        present { ReorganizeSheet(app: self, model: model, checking: checking) }
    }
}
