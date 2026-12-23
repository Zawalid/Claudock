import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Estimated token usage: a range, the accounts, a stacked chart per day, models, busy hours and projects.
struct UsagePage: View {
    let model: AppModel

    private var watch: WatchStore { model.workspace.watch }
    private var ids: [String] { model.countedIds }

    var body: some View {
        Page {
            if ids.isEmpty {
                PageHead("Usage", subtitle: "No account yet.")
                EmptyNote(
                    symbol: "chart.bar", title: "Usage appears once an account has been used",
                    text: "The app reads the logs on this Mac to count tokens, conversations and busy hours per account."
                ) {
                    Button { model.presentAddAccount() } label: { WatchActionLabel(symbol: Glyph.plus, title: "Add an account") }
                        .buttonStyle(.key)
                }
            } else if !watch.hasUsage {
                let counting = model.usageFiles.loading || !watch.measured
                PageHead("Usage", subtitle: counting ? "Counting what each account used." : "Nothing to show yet.")
                if counting {
                    EmptyNote(symbol: "chart.bar", title: "Counting", text: "The first count reads every conversation of the last 90 days, so it takes a moment.")
                } else {
                    EmptyNote(
                        symbol: "chart.bar", title: "No usage found",
                        text: "No conversation of the last 90 days was found in the logs on this Mac."
                    )
                }
            } else {
                UsageContent(model: model, ids: ids)
            }
        }
    }
}

private struct UsageContent: View {
    let model: AppModel
    let ids: [String]

    private var watch: WatchStore { model.workspace.watch }

    var body: some View {
        let shown = watch.shownAccounts(ids)
        let sessions = model.workspace.sessions.sessions
        let summary = watch.summary(range: watch.usageRange, ids: shown)
        VStack(alignment: .leading, spacing: 0) {
            PageHead("Usage", subtitle: subtitle(summary)) {
                Button { export(summary) } label: { WatchActionLabel(symbol: "arrow.down.circle", title: "Export CSV") }
                    .buttonStyle(.line)
            }
            controls
            ForEach(model.countedTogetherNotes, id: \.self) { note in
                Text(note).font(.system(size: 12.5)).foregroundStyle(Tone.faint).padding(.top, 10)
            }
            stats(summary)
            chart(summary, sessions: sessions)
            trio(summary, sessions: sessions)
            WatchFootnote(text: "Counted from the conversation logs of each account on this Mac: input, output and cache writing tokens, each answer once. Reading from the cache is left out. The Claude app does not report exact numbers, so treat them as close, not as a bill.")
                .padding(.top, 36)
        }
    }

    private func subtitle(_ summary: UsageSummary) -> String {
        let who: String
        if summary.ids.count < ids.count {
            who = " on " + (summary.ids.map { model.countedLabel($0) }.joined(separator: " and ").nonEmpty ?? "no account")
        } else {
            who = ", across \(Words.plural(model.accounts.count, "account"))"
        }
        return "\(UsageFormat.tokens(summary.total)) tokens in the last \(summary.range) days\(who). \(Words.plural(summary.activeDays, "active day")) out of \(summary.range)."
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 14) {
            Seg(
                items: [7, 30, 90].map { Seg<Int>.Item(id: $0, title: "\($0) days") },
                selection: Binding(get: { watch.usageRange }, set: { watch.usageRange = $0 })
            )
            Spacer(minLength: 0)
            Text("Accounts").font(.system(size: 12.5)).foregroundStyle(Tone.faint)
            HStack(spacing: 6) {
                ForEach(ids, id: \.self) { id in
                    UsageAccountChip(name: model.countedLabel(id), color: model.tint(id), on: !watch.usageOff.contains(id)) {
                        if !watch.toggleUsage(id, among: ids) { model.notify("Keep at least one account on.") }
                    }
                }
            }
        }
        .padding(.top, 22)
    }

    // MARK: Stats

    private func stats(_ summary: UsageSummary) -> some View {
        let label = summary.comparisonLabel
        let busy = summary.best.flatMap { $0.tokens(summary.ids) > 0 ? $0 : nil }
        return HStack(alignment: .top, spacing: 0) {
            UsageStat(value: UsageFormat.tokens(summary.total), label: "Tokens", note: UsageFormat.comparison(summary.total, summary.totalBefore, label: label))
            UsageStat(value: "\(summary.conversations)", label: "Conversations", note: UsageFormat.comparison(summary.conversations, summary.conversationsBefore, label: label))
            UsageStat(
                value: "\(summary.activeDays)", suffix: " of \(summary.range)", label: "Active days",
                note: summary.activeBefore.map { "\($0) in the \(label)" } ?? "No earlier data on this Mac"
            )
            UsageStat(
                value: busy.map { WatchDates.short($0.date) } ?? "None", label: "Busiest day",
                note: busy.map { "\(UsageFormat.tokens($0.tokens(summary.ids))) tokens that day" } ?? "No activity", last: true
            )
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 22)
    }

    // MARK: Chart

    private func chart(_ summary: UsageSummary, sessions: [WorkSession]) -> some View {
        let pinnedDay = watch.pinnedDay.flatMap { pin in summary.current.first { $0.daysAgo == pin } }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Tokens per day").font(.system(size: 15, weight: .semibold))
                Text("\(UsageFormat.tokens(Double(summary.total) / Double(summary.range))) a day on average")
                    .font(.system(size: 13)).foregroundStyle(Tone.faint)
                Spacer(minLength: 8)
                Text("Click a day to pin it").font(.system(size: 12.5)).foregroundStyle(Tone.faint)
            }
            UsageChart(
                model: model, summary: summary,
                pinned: Binding(get: { pinnedDay?.daysAgo }, set: { watch.pinnedDay = $0 })
            )
            .padding(.top, 8)
            if let pinnedDay {
                UsagePinBox(
                    model: model, day: pinnedDay, summary: summary,
                    conversations: watch.conversations(on: pinnedDay, ids: summary.ids.flatMap { watch.group(of: $0) }, sessions: sessions)
                ) { watch.pinnedDay = nil }
            }
        }
        .padding(.top, 34)
    }

    // MARK: Models, hours, projects

    private func trio(_ summary: UsageSummary, sessions: [WorkSession]) -> some View {
        WatchWidth { width in
            let wide = width >= 900
            VStack(alignment: .leading, spacing: 36) {
                HStack(alignment: .top, spacing: 40) {
                    column("Models", "Share of tokens") { modelsBody(summary) }
                        .frame(width: 236, alignment: .leading)
                    column("Busy hours", "When you work, by weekday and hour") { heatBody(summary) }
                    if wide {
                        column("By project", "Top 8 by tokens") { UsageProjects(model: model, projects: watch.projectUse(summary, sessions: sessions)) }
                    }
                }
                if !wide {
                    column("By project", "Top 8 by tokens") { UsageProjects(model: model, projects: watch.projectUse(summary, sessions: sessions)) }
                }
            }
        }
        .padding(.top, 40)
    }

    private func column<Body: View>(_ title: String, _ sub: String, @ViewBuilder _ body: () -> Body) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(sub).font(.system(size: 12.5)).foregroundStyle(Tone.faint).padding(.top, 1).padding(.bottom, 14)
            body()
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func modelsBody(_ summary: UsageSummary) -> some View {
        let uses = watch.modelUse(summary)
        if uses.isEmpty {
            nothing
        } else {
            UsageModels(models: uses) { model.selection = .limits }
        }
    }

    @ViewBuilder
    private func heatBody(_ summary: UsageSummary) -> some View {
        if summary.total == 0 { nothing } else { UsageHeat(grid: watch.heat(summary)) }
    }

    private var nothing: some View {
        Text("Nothing to show for these accounts.").font(.system(size: 13.5)).foregroundStyle(Tone.soft).padding(.vertical, 18)
    }

    // MARK: Export

    private func export(_ summary: UsageSummary) {
        let text = model.usageFiles.csv(range: summary.range, ids: summary.ids) { model.countedLabel($0) }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "claude-usage-\(summary.range)-days.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            model.notify("Saved \(Words.plural(summary.current.count, "day")) of usage to \(url.lastPathComponent)")
        } catch {
            model.notify("Could not save the file: \(error.localizedDescription)")
        }
    }
}

private struct UsageStat: View {
    var value: String
    var suffix: String?
    var label: String
    var note: String
    var last = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(value).font(.system(size: 26, weight: .bold).monospacedDigit()).tracking(-0.3)
                    if let suffix {
                        Text(suffix).font(.system(size: 14, weight: .semibold)).foregroundStyle(Tone.faint)
                    }
                }
                .lineLimit(1)
                Text(label).font(.system(size: 12.5)).foregroundStyle(Tone.soft).padding(.top, 1)
                Text(note).font(.system(size: 12.5)).foregroundStyle(Tone.faint).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, last ? 0 : 24)
            if !last {
                Rectangle().fill(Tone.line).frame(width: 1).padding(.trailing, 24)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct UsageAccountChip: View {
    var name: String
    var color: Color
    var on: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                WatchDot(color: color, hollow: !on)
                Text(name)
            }
            .font(.system(size: 12.5, weight: on ? .semibold : .regular))
            .foregroundStyle(on ? Tone.text : Tone.soft)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on || hovering ? Tone.chosen : Tone.tile))
            .opacity(on ? 1 : 0.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
