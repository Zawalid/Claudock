import SwiftUI
import ClaudeAccountsCore

/// An account's conversations: the ones here and the ones from the other accounts that are not here yet.
struct AccountSessionsTab: View {
    let model: AppModel
    let account: AccountCopy
    let summary: AccountSummary

    enum Which: Hashable { case all, here, waiting }
    @State private var which: Which = .all
    @State private var query = ""

    private var store: SessionStore { model.workspace.sessions }

    var body: some View {
        let here = store.held(by: account.id)
        let waiting = summary.waiting.filter { matches($0.title + " " + $0.project) }
        let waitingCount = summary.waitingCount
        var list: [WorkSession] = which == .waiting ? [] : here
        list = list.filter { matches($0.title + " " + $0.project) }.sorted { $0.minutesAgo < $1.minutesAgo }
        let groups = Dictionary(grouping: list) { Words.dayGroup(minutes: $0.minutesAgo) }
        let order = list.map { Words.dayGroup(minutes: $0.minutesAgo) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let showsWaiting = which != .here && !waiting.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                SearchField(prompt: "Search this account", text: $query)
                Seg(items: segItems(here: here.count, waiting: waitingCount), selection: $which)
                Spacer()
                if waitingCount > 0, !model.legacyImportPending {
                    bringButton
                }
            }
            .padding(.top, 22)
            if waitingCount > 0, !model.legacyImportPending, let bringReason {
                Text(bringReason).font(.system(size: 12.5)).foregroundStyle(Tone.soft)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, 8)
            }
            if showsWaiting { waitingRows(waiting) }
            if list.isEmpty {
                if !showsWaiting { empty }
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(order, id: \.self) { group in
                        GroupLabel(group, count: groups[group]?.count)
                        ForEach(Array((groups[group] ?? []).enumerated()), id: \.element.id) { index, session in
                            if index > 0 { RowRule() }
                            SessionRow(
                                model: model, session: session,
                                missingIn: session.holders.contains(account.id) ? nil : account.id
                            ) { model.openSession(session.id) }
                        }
                    }
                }
            }
        }
    }

    private func matches(_ text: String) -> Bool { query.isEmpty || text.localizedCaseInsensitiveContains(query) }

    private var bringReason: String? { model.writeGate.busyReason ?? summary.bringInReason }

    private var bringButton: some View {
        Button("Bring \(summary.waitingCount) in") { model.presentRealBringIn(into: account.id) }
            .buttonStyle(.key)
            .disabled(bringReason != nil)
            .reason(bringReason)
    }

    private var empty: some View {
        let title: String
        let text: String
        if !query.isEmpty {
            (title, text) = ("No session matches", "Try fewer words.")
        } else if which == .waiting {
            (title, text) = summary.isSignedIn && !summary.needsAttention
                ? ("Nothing is waiting", "Every conversation from your other accounts is already here.")
                : ("Nothing to show yet", "\(summary.label) cannot be checked until it is signed in and readable.")
        } else if !summary.isSignedIn {
            (title, text) = ("Sign in first", "Open \(summary.label) once and sign in. Conversations can come in after that.")
        } else {
            (title, text) = ("No conversations here yet", "Conversations started in \(summary.label) show up here.")
        }
        return EmptyNote(symbol: "bubble.left.and.bubble.right", title: title, text: text)
    }

    private func waitingRows(_ rows: [WaitingConversation]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupLabel("Waiting to be brought in", count: rows.count)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { RowRule() }
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                        Text(row.project.isEmpty ? "No project" : row.project).font(.system(size: 12.5)).foregroundStyle(Tone.faint)
                    }
                    Spacer()
                    Tag(row.isContinued ? "Newer in \(row.sourceLabel)" : "Not in \(summary.label)", mood: row.isContinued ? .amber : .plain)
                    Text(When.listStamp(row.date)).font(.system(size: 12.5)).foregroundStyle(Tone.faint).monospacedDigit()
                }
                .rowSurface()
            }
        }
    }

    private func segItems(here: Int, waiting: Int) -> [Seg<Which>.Item] {
        var items: [Seg<Which>.Item] = [.init(id: .all, title: "All"), .init(id: .here, title: "Here \(here)")]
        items.append(.init(id: .waiting, title: "Waiting \(waiting)"))
        return items
    }
}
