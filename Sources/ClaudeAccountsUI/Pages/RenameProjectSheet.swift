import SwiftUI
import ClaudeAccountsCore

/// Rename a project folder, or find one that was renamed by hand: what comes along, what stays, and what has to be
/// closed first. Everything it says comes from the model.
struct RenameProjectSheet: View {
    let app: AppModel
    @Bindable var rename: RenameModel

    private var reconnecting: Bool { rename.kind == .reconnect }
    private var verb: String { reconnecting ? "Reconnect" : "Rename" }

    var body: some View {
        SheetFrame(
            symbol: "folder", title: reconnecting ? "Reconnect" : "Rename folder",
            sub: reconnecting
                ? "The conversations, memory and settings of the old folder join the one you chose. Nothing on disk is renamed."
                : "The conversations, memory and settings Claude keeps for it come along."
        ) {
            if reconnecting { folders } else { nameField }
            if let problem = rename.problem { SheetNote(text: problem, kind: .danger) }
            if let plan = rename.plan {
                row("Comes along", rename.comingAlong)
                row("Stays as it is", rename.staying)
                if !plan.rulesLeft.isEmpty {
                    MonoBox(lines: Array(plan.rulesLeft.prefix(3)), more: max(plan.rulesLeft.count - 3, 0))
                }
                if !plan.clashingNotes.isEmpty {
                    row("Kept beside", "Both folders have these memory notes, so the old ones are kept under new names: "
                        + plan.clashingNotes.joined(separator: ", "))
                }
                if !rename.blockers.isEmpty {
                    row("Close first", rename.blockers.map(app.renameBlockerText).joined(separator: "\n"), mood: Tone.danger)
                }
            }
            if rename.working { SheetProgress(text: reconnecting ? "Reconnecting" : "Renaming") }
        } footer: {
            Button("Cancel") { app.dismissCustom() }
                .buttonStyle(.capsuleSmall)
                .keyboardShortcut(.cancelAction)
                .disabled(rename.working)
            Button(verb) {
                Task {
                    if await rename.run() { app.dismissCustom() }
                }
            }
            .buttonStyle(.keySmall)
            .keyboardShortcut(.defaultAction)
            .disabled(!rename.canRun)
        }
        // What has to be closed is looked at again every second, so the list empties as things are quit.
        .task {
            while !Task.isCancelled {
                await rename.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(short((rename.old as NSString).deletingLastPathComponent) + "/")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(Tone.soft)
                    .lineLimit(1)
                    .truncationMode(.head)
                TextField("Name", text: $rename.name)
                    .insetField()
                    .frame(width: 220)
                    .disabled(rename.working)
                    .accessibilityLabel("New folder name")
            }
            Text("Was \((rename.old as NSString).lastPathComponent)")
                .font(.system(size: 11.5))
                .foregroundStyle(Tone.faint)
        }
    }

    private var folders: some View {
        VStack(alignment: .leading, spacing: 6) {
            row("Old folder", short(rename.old))
            row("Is now", short(rename.plan?.request.new ?? rename.name))
        }
    }

    private func row(_ label: String, _ value: String, mood: Color = Tone.text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundStyle(Tone.soft)
                .frame(width: 92, alignment: .leading)
            Text(value)
                .font(.system(size: 12.5))
                .foregroundStyle(mood)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func short(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
}
