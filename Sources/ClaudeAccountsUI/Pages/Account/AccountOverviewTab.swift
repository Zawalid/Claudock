import SwiftUI
import ClaudeAccountsCore

/// Limits, what is waiting from Main, recent sessions; on the right what the account has and where it lives.
struct AccountOverviewTab: View {
    let model: AppModel
    let account: AccountCopy
    let summary: AccountSummary

    private var store: SessionStore { model.workspace.sessions }

    var body: some View {
        let facts = model.facts(for: account.id)
        SideBySide(side: 340, main: 400, spacing: 48) {
            VStack(alignment: .leading, spacing: 0) {
                usage
                if !summary.isMain { fromMain }
                recent
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                whatItHas(facts)
                whereItLives
                if summary.isMain { readBy }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Usage

    /// There is no percentage to show: what the logs count, and whether Claude said it is out.
    @ViewBuilder
    private var usage: some View {
        let watch = model.workspace.watch
        if watch.measured {
            let now = model.now()
            // Accounts that share their conversations are counted as one, under the first of them.
            let counted = watch.group(of: account.id)[0]
            let five = watch.counted(counted, hours: 5, now: now)
            let week = watch.usageDays.filter { $0.daysAgo < 7 }.reduce(0) { $0 + ($1.tokensK[counted] ?? 0) }
            let out = watch.outNow(account.id, now: now)
            let shared = watch.sharedHit(account.id, now: now)
            VStack(alignment: .leading, spacing: 0) {
                SectionHead("Usage", count: "counted on this Mac") {
                    LinkButton("Limits") { model.selection = .limits }
                }
                HStack(alignment: .top, spacing: 28) {
                    figure("Last 5 hours", five > 0 ? UsageFormat.tokens(Double(five) / 1000) : "None")
                    figure("Last 7 days", week > 0 ? Words.tokens(k: week) : "None")
                    figure("Right now", out != nil ? "Out of usage" : shared != nil ? "Limit reached" : "Not out", tone: out != nil ? Tone.danger : shared != nil ? Tone.warn : Tone.text)
                }
                .padding(.top, 14)
                if let note = model.countedTogetherNote(account.id) {
                    Text(note).font(.system(size: 12.5)).foregroundStyle(Tone.soft).padding(.top, 8).fixedSize(horizontal: false, vertical: true)
                }
                if let back = (out ?? shared)?.resetsAt {
                    Text(LimitsReal.back(back, now: now)).font(.system(size: 12.5)).foregroundStyle(Tone.soft).padding(.top, 8)
                }
            }
            .padding(.top, 28)
        }
    }

    private func figure(_ title: String, _ value: String, tone: Color = Tone.text) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12.5)).foregroundStyle(Tone.soft)
            Text(value).font(.system(size: 22, weight: .bold).monospacedDigit()).foregroundStyle(tone)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: From Main

    @ViewBuilder
    private var fromMain: some View {
        let count = summary.waitingCount
        let continued = summary.waitingContinued
        VStack(alignment: .leading, spacing: 0) {
            let checked = summary.isSignedIn && !summary.needsAttention
            SectionHead("From your other accounts", count: count > 0 ? "\(count) waiting" : checked ? "in step" : "not checked")
            if count > 0 {
                let titles = Array(summary.waiting.map(\.title).prefix(3))
                Banner(
                    symbol: "arrow.left.arrow.right",
                    title: waitingTitle(count: count, continued: continued),
                    text: titles.joined(separator: "  ·  ") + (count > 3 ? " and more" : ""),
                    mood: .amber
                ) {
                    if !model.legacyImportPending {
                        Button("Bring \(count) in") { model.presentRealBringIn(into: account.id) }
                            .buttonStyle(.line)
                            .disabled(model.writeGate.busyReason != nil || summary.isOpen || summary.needsAttention)
                            .reason(model.writeGate.busyReason ?? (summary.isOpen ? "Quit \(summary.label) first." : nil))
                    }
                }
                .padding(.top, 8)
            } else if checked {
                Banner(symbol: "checkmark.circle.fill", title: "Every conversation from your other accounts is here", mood: .green)
                    .padding(.top, 8)
            } else {
                Banner(
                    symbol: "questionmark.circle", title: "What is waiting is not known yet",
                    text: "\(summary.label) has to be signed in and readable before it can be compared.", mood: .plain
                ) {}
                    .padding(.top, 8)
            }
        }
        .padding(.top, 34)
    }

    private func waitingTitle(count: Int, continued: Int) -> String {
        let new = count - continued
        var parts: [String] = []
        if new > 0 { parts.append("\(Words.plural(new, "conversation")) not here yet") }
        if continued > 0 { parts.append("\(Words.plural(continued, "conversation")) newer in another account") }
        return parts.joined(separator: ", ")
    }

    // MARK: Recent sessions

    @ViewBuilder
    private var recent: some View {
        let mine = store.held(by: account.id).sorted { $0.minutesAgo < $1.minutesAgo }
        if !mine.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionHead("Recent sessions", count: "\(mine.count) in total") {
                    LinkButton("See all") { model.accountTab = .sessions }
                }
                ForEach(Array(mine.prefix(5).enumerated()), id: \.element.id) { index, session in
                    if index > 0 { RowRule() }
                    SessionRow(model: model, session: session) { model.openSession(session.id) }
                }
            }
            .padding(.top, 34)
        }
    }

    // MARK: Right column

    private func whatItHas(_ facts: AccountFacts) -> some View {
        let extra = model.extra(account.id)
        return VStack(alignment: .leading, spacing: 0) {
            SectionHead("What it has")
                .padding(.bottom, 6)
            hasRow("puzzlepiece.extension", "Skills", "\(facts.skillsOwn) its own" + (facts.skillsShared > 0 ? ", \(facts.skillsShared) from Main" : ""), "\(facts.skills)") { model.accountTab = .library }
            hasRow("person.crop.square", "Agents and commands", "\(facts.agentsOwn) its own" + (facts.agentsShared > 0 ? ", \(facts.agentsShared) from Main" : ""), "\(facts.agents + facts.commands)") { model.accountTab = .library }
            hasRow("shippingbox", "Plugins", facts.pluginUpdates > 0 ? "\(facts.pluginUpdates) can be updated" : facts.plugins > 0 ? "Installed" : "None yet", "\(facts.plugins)") { model.accountTab = .library }
            hasRow("point.3.connected.trianglepath.dotted", "MCP servers", "Configured", "\(facts.mcp)") { model.accountTab = .library }
            hasRow("text.alignleft", "Instructions", "CLAUDE.md", summary.isMain || !extra.readsMainInstructions ? "Its own" : "Main's") { model.selection = .instructions }
        }
        .padding(.top, 28)
    }

    private func hasRow(_ symbol: String, _ title: String, _ detail: String, _ trailing: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                IconTile(symbol: symbol, size: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Tone.text)
                    Text(detail).font(.system(size: 12.5)).foregroundStyle(Tone.faint)
                }
                Spacer(minLength: 8)
                Text(trailing).font(.system(size: 13)).foregroundStyle(Tone.soft)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
        }
        .buttonStyle(.plain)
    }

    private var whereItLives: some View {
        let extra = model.extra(account.id)
        let cli = account.cliConfigDir.flatMap { $0.isEmpty ? nil : $0 } ?? (account.isDefault ? "~/.claude" : nil)
        return VStack(alignment: .leading, spacing: 0) {
            SectionHead("Where it lives").padding(.bottom, 6)
            if let appPath = extra.appPath {
                place("App", appPath, "Show") { model.showInFinder(appPath) }
            }
            if let command = summary.command {
                place("Terminal command", command, "Copy") { model.copyToPasteboard(command) }
            }
            place("Data folder", account.dataDir, "Show") { model.showInFinder(account.dataDir) }
            if let cli { place("Terminal folder", cli, "Show") { model.showInFinder(cli) } }
        }
        .padding(.top, 34)
    }

    private func place(_ title: String, _ value: String, _ button: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 12)).foregroundStyle(Tone.faint)
            HStack(spacing: 8) {
                Text(value).font(.system(size: 12.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Button(button, action: action).buttonStyle(.quietSmall)
            }
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
    }

    @ViewBuilder
    private var readBy: some View {
        let others = model.accounts.filter { !$0.isDefault && !model.extra($0.id).shares.isEmpty }.map(\.label)
        if !others.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionHead("Read by")
                Text("\(others.joined(separator: " and ")) read some of Main's files. Changing a shared skill, agent or the instructions here changes it there too.")
                    .font(.system(size: 13.5)).foregroundStyle(Tone.soft).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 34)
        }
    }
}
