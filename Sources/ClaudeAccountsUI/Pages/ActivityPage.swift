import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Everything this app changed on the Mac, newest first, with a button to undo what can be undone.
struct ActivityPage: View {
    let model: AppModel

    private var safety: SafetyStore { model.workspace.safety }

    var body: some View {
        let page = Page {
            PageHead("Activity", subtitle: subtitle) {
                Button { export() } label: {
                    WatchActionLabel(symbol: "arrow.down.circle", title: "Export the log")
                }
                .buttonStyle(.line)
            }
            if let problem = safety.problem {
                Banner(symbol: Glyph.warn, title: "The undo did not finish", text: problem, mood: .red) {
                    Button("Dismiss") { safety.problem = nil }.buttonStyle(.capsule)
                }
                .padding(.top, 20)
            }
            WatchWidth { width in
                VStack(alignment: .leading, spacing: 0) {
                    filters
                    list(showWho: width >= 900)
                    footer
                }
            }
        }
        return page.task { await model.safetyFiles.reload(maxAge: 5) }
    }

    private var subtitle: String {
        let count = safety.entries.count
        guard count > 0 else { return model.safetyFiles.isLoading ? "Reading the change backups." : "Nothing has changed yet." }
        let span = safety.capped ? "The newest \(ActivityReal.limit) changes and the backups" : "\(count) \(count == 1 ? "entry" : "entries") in the last \(ActivityReal.days) days"
        return "\(span). \(safety.undoableCount) \(safety.undoableCount == 1 ? "change" : "changes") can still be undone."
    }

    // MARK: Filters

    private var filters: some View {
        VStack(alignment: .leading, spacing: 10) {
            WatchFlow {
                SearchField(prompt: "Search the log", text: Binding(get: { safety.filter.query }, set: { safety.filter.query = $0 }))
                    .padding(.trailing, 10)
                WatchChip(title: "All accounts", dot: nil, count: nil, selected: safety.filter.account == nil) { safety.filter.account = nil }
                ForEach(model.accounts.map(\.id), id: \.self) { id in
                    WatchChip(title: model.accountLabel(id), dot: model.tint(id), count: nil, selected: safety.filter.account == id) {
                        safety.filter.account = id
                    }
                }
            }
            WatchFlow {
                WatchChip(title: "Everything", dot: nil, count: nil, selected: safety.filter.kind == nil) { safety.filter.kind = nil }
                ForEach(safety.usedKinds) { kind in
                    WatchChip(title: kind.label, dot: nil, count: safety.entries(of: kind), selected: safety.filter.kind == kind) {
                        safety.filter.kind = kind
                    }
                }
            }
        }
        .padding(.top, 20)
    }

    // MARK: List

    @ViewBuilder
    private func list(showWho: Bool) -> some View {
        let entries = safety.filtered { model.accountLabel($0) }
        if safety.entries.isEmpty {
            EmptyNote(symbol: "clock.arrow.circlepath", title: "Nothing has changed yet", text: "When this app edits files in your accounts, the change is listed here with a button to undo it.")
        } else if entries.isEmpty {
            EmptyNote(symbol: "magnifyingglass", title: "Nothing matches", text: "No change fits these filters.") {
                Button("Clear filters") { safety.clearFilters() }.buttonStyle(.line)
            }
        } else {
            let groups = grouped(entries)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(groups, id: \.key) { group in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(group.label).font(.system(size: 12.5, weight: .semibold))
                        Text(group.date).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tone.faint)
                    }
                    .padding(.top, 30).padding(.bottom, 6)
                    ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                        ActivityRow(
                            model: model, entry: entry, first: index == 0, last: index == group.entries.count - 1,
                            showWho: showWho
                        ) { askUndo(entry) }
                    }
                }
            }
        }
    }

    private struct Group {
        var key: String
        var label: String
        var date: String
        var entries: [ActivityEntry]
    }

    private func grouped(_ entries: [ActivityEntry]) -> [Group] {
        let calendar = Calendar.current
        var groups: [Group] = []
        for entry in entries {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: entry.date), to: calendar.startOfDay(for: Date())).day ?? 0
            let label = days == 0 ? "Today" : days == 1 ? "Yesterday" : WatchDates.weekdayLong[WatchDates.weekday(entry.date)]
            let date = WatchDates.dayMonth(entry.date)
            let key = label + date
            if groups.last?.key == key {
                groups[groups.count - 1].entries.append(entry)
            } else {
                groups.append(Group(key: key, label: label, date: date, entries: [entry]))
            }
        }
        return groups
    }

    private var footer: some View {
        WatchFootnote(text: "Listed here: the changes this app backed up before making them, such as conversations brought in, library and instruction edits, plugin changes, restores and project renames. Adding, renaming or removing an account, sharing switches and the Terminal lines are not listed. The last 90 days are shown; the backups are kept until you delete them.")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 16)
            .overlay(alignment: .top) { Rectangle().fill(Tone.line).frame(height: 1) }
            .padding(.top, 34)
    }

    // MARK: Undo

    private func askUndo(_ entry: ActivityEntry) {
        model.presentSafetyConfirm(
            symbol: Glyph.undo, title: entry.interrupted ? "Put \"\(entry.what)\" back?" : "Undo \"\(entry.what)\"?",
            body: entry.undoText ?? "Files added by this change go to the Trash and replaced files come back from the backup.",
            ok: entry.interrupted ? "Put it back" : "Undo it"
        ) {
            Task {
                if let stamp = entry.rename {
                    entry.interrupted ? await model.putBackRename(stamp: stamp) : await model.undoRename(stamp: stamp)
                } else {
                    await model.safetyFiles.undo(entry)
                }
            }
        }
    }

    // MARK: Export

    /// The log as a CSV file: when, what, where, which account and the detail.
    private func export() {
        let formatter = ISO8601DateFormatter()
        func field(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var lines = ["when,account,kind,what,detail,undone"]
        for entry in safety.entries {
            let who = entry.account.map { model.accountLabel($0) } ?? ""
            lines.append([formatter.string(from: entry.date), who, entry.kind.label, entry.what, entry.detail, entry.undone ? "yes" : "no"].map(field).joined(separator: ","))
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "claude-accounts-activity.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url, options: .atomic)
            model.notify("Saved \(safety.entries.count) \(safety.entries.count == 1 ? "entry" : "entries") to \(url.lastPathComponent)")
        } catch {
            model.notify("Could not save the file: \(error.localizedDescription)")
        }
    }
}

private struct ActivityRow: View {
    let model: AppModel
    let entry: ActivityEntry
    let first: Bool
    let last: Bool
    let showWho: Bool
    var undo: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Text(WatchDates.clock(entry.date))
                .font(.system(size: 12.5)).foregroundStyle(Tone.faint).monospacedDigit()
                .frame(width: 48, alignment: .trailing)
            IconTile(symbol: entry.kind.symbol, size: 28, background: Tone.row)
                .opacity(entry.undone ? 0.6 : 1)
                .help(entry.kind.label)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.what)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(entry.undone ? Tone.soft : Tone.text)
                    .strikethrough(entry.undone, color: Tone.faint)
                Text(entry.detail).font(.system(size: 13)).foregroundStyle(Tone.soft).textSelection(.enabled)
                    .frame(maxWidth: 640, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showWho {
                HStack(spacing: 7) {
                    if let account = entry.account {
                        WatchDot(color: model.tint(account))
                        Text(model.accountLabel(account))
                    } else {
                        Text("Whole app").foregroundStyle(Tone.faint)
                    }
                }
                .font(.system(size: 12.5)).foregroundStyle(Tone.soft).lineLimit(1)
            }
            Group {
                if entry.undone {
                    Tag("Undone")
                } else if entry.canUndo {
                    Button(action: undo) { WatchActionLabel(symbol: Glyph.undo, title: entry.interrupted ? "Put it back" : "Undo") }
                        .buttonStyle(.lineSmall)
                }
            }
            .frame(width: 104, alignment: .trailing)
        }
        .padding(.vertical, 11)
        .background {
            GeometryReader { proxy in
                if !(first && last) {
                    Path { path in
                        let x: CGFloat = 76
                        path.move(to: CGPoint(x: x, y: first ? proxy.size.height / 2 : 0))
                        path.addLine(to: CGPoint(x: x, y: last ? proxy.size.height / 2 : proxy.size.height))
                    }
                    .stroke(Tone.line, lineWidth: 1)
                }
            }
        }
    }
}
