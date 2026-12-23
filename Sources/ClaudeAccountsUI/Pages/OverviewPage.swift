import SwiftUI
import ClaudeAccountsCore

/// All accounts: one column per account, one row per thing it has, side by side.
struct OverviewPage: View {
    @Bindable var model: AppModel

    var body: some View {
        let summaries = model.summaries
        let open = summaries.filter(\.isOpen).map(\.label)
        Page {
            PageHead(
                "All accounts",
                subtitle: summaries.isEmpty
                    ? "No account yet."
                    : "\(Words.plural(summaries.count, "account")) on this Mac" + (open.isEmpty ? "" : ", \(open.joined(separator: " and ")) open now")
                        + ". Click an account to see everything about it."
            ) {
                Button { model.presentAddAccount() } label: { HStack(spacing: 6) { Image(systemName: "plus"); Text("Add an account") } }
                    .buttonStyle(.key)
                    .disabled(model.legacyImportPending || model.addAccount != nil || model.writeGate.isHeld)
                    .reason(model.writeGate.busyReason)
            }
            if model.legacyImportPending { SetupCard(model: model).padding(.top, 22) }
            if summaries.isEmpty {
                EmptyNote(
                    symbol: "person.2", title: "Add your first account",
                    text: "Each account gets its own Claude app, its own Terminal command and its own conversations."
                ) {
                    Button { model.presentAddAccount() } label: { HStack(spacing: 6) { Image(systemName: "plus"); Text("Add an account") } }
                        .buttonStyle(.key)
                }
            } else {
                Comparison(model: model, summaries: summaries).padding(.top, 24)
            }
        }
    }
}

private struct Comparison: View {
    let model: AppModel
    let summaries: [AccountSummary]
    private var store: SessionStore { model.workspace.sessions }

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                Color.clear.frame(width: 168).frame(maxHeight: .infinity)
                    .overlay(alignment: .bottom) { Rectangle().fill(Tone.lineStrong).frame(height: 1) }
                ForEach(summaries, id: \.id) { header($0) }
            }
            group("Conversations")
            row("In this account") { summary in
                let count = model.sessionFiles.loaded ? store.held(by: summary.id).count : summary.conversationCount
                Button { model.show(account: summary.id); model.accountTab = .sessions } label: { big("\(count)") }.buttonStyle(.plain)
            }
            row("Waiting to come in") { summary in
                if summary.waitingCount > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        big("\(summary.waitingCount)", tone: Tone.warn)
                        if !model.legacyImportPending {
                            Button("Bring in") { model.presentRealBringIn(into: summary.id) }
                                .buttonStyle(.lineSmall)
                                .disabled(bringInReason(summary) != nil)
                                .reason(bringInReason(summary))
                        }
                    }
                } else if summary.isSignedIn && !summary.needsAttention {
                    StatusLabel("In step", mood: .green)
                } else {
                    sub("Not checked")
                }
            }
            row("Last used") { summary in
                Text(summary.isOpen ? "Now" : (model.extra(summary.id).minutesSinceUsed.map { Words.ago(minutes: $0) } ?? "No conversations yet")).font(.system(size: 13.5))
            }
            if model.workspace.watch.measured {
                let cards = model.planCards
                let labels = cards.flatMap { $0.meters.map(\.label) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                // Claude's own numbers, read per account. These are the ones that tell the accounts apart.
                group("Limits")
                ForEach(labels, id: \.self) { label in
                    row(label == "5 hours" ? "5-hour limit" : label == "Week" ? "Weekly limit" : label) { summary in
                        let meter = cards.first { $0.id == summary.id }?.meters.first { $0.label == label }
                        if let percent = meter?.percent {
                            big("\(percent)% used", tone: percent >= 90 ? Tone.warn : Tone.text)
                        } else {
                            sub("Not read")
                        }
                        if let note = meter?.note, !note.isEmpty { sub(note.prefix(1).uppercased() + note.dropFirst()) }
                    }
                }
                row("Right now") { summary in
                    if let out = model.workspace.watch.outNow(summary.id, now: model.now()) {
                        StatusLabel("Out of usage", mood: .red)
                        if let back = out.resetsAt { sub(LimitsReal.back(back, now: model.now())) }
                    } else if let hit = model.workspace.watch.sharedHit(summary.id, now: model.now()) {
                        StatusLabel("Limit reached", mood: .amber)
                        if let back = hit.resetsAt { sub(LimitsReal.back(back, now: model.now())) }
                        sub("By one of the accounts that share a history")
                    } else {
                        Text("Not out").font(.system(size: 13.5))
                    }
                }
                group("Tokens, counted on this Mac", note: sharedNote)
                countedRow("Last 5 hours") { counted in
                    let tokens = model.workspace.watch.counted(counted, hours: 5, now: model.now())
                    return tokens > 0 ? UsageFormat.tokens(Double(tokens) / 1000) : "None"
                }
                countedRow("Last 7 days") { counted in
                    let week = model.workspace.watch.usageDays.filter { $0.daysAgo < 7 }.reduce(0) { $0 + ($1.tokensK[counted] ?? 0) }
                    return week > 0 ? Words.tokens(k: week) : "None"
                }
            }
            if model.libraryFiles.loaded {
                group("Library")
                row("Skills") { summary in
                    let f = model.facts(for: summary.id)
                    Button { model.show(account: summary.id); model.accountTab = .library } label: { big("\(f.skills)") }.buttonStyle(.plain)
                    sub("\(f.skillsOwn) its own" + (f.skillsShared > 0 ? ", \(f.skillsShared) from Main" : ""))
                }
                row("Agents") { summary in
                    let f = model.facts(for: summary.id)
                    big("\(f.agents)")
                    sub("\(f.agentsOwn) its own" + (f.agentsShared > 0 ? ", \(f.agentsShared) from Main" : ""))
                }
                row("Plugins") { summary in
                    big("\(model.facts(for: summary.id).plugins)")
                    if let match = model.accountMatch(into: summary.id), !match.plugins.isEmpty { matchButton(match, summary) }
                }
                row("MCP servers") { summary in
                    let f = model.facts(for: summary.id)
                    big("\(f.mcp)")
                    sub("Configured")
                    // One button adds both, so it is only here when there are no plugins to put it under.
                    if let match = model.accountMatch(into: summary.id), match.plugins.isEmpty { matchButton(match, summary) }
                }
                row("Instructions") { summary in
                    Text(summary.isMain || !model.workspace.library.isShared(summary.id) ? "Its own" : "Main's").font(.system(size: 13.5))
                    sub("CLAUDE.md")
                }
            }
            group("Where it lives")
            row("App") { summary in
                let path = model.extra(summary.id).appPath ?? ""
                if path.isEmpty, let account = model.account(id: summary.id) {
                    switch model.launcherStatus(for: account) {
                    case .needsRepair: Text("Needs a rebuild").font(.system(size: 13.5)).foregroundStyle(Tone.warn)
                    case .available: sub("Reading")
                    case .missing, .notApplicable: Text("Not in Applications").font(.system(size: 13.5)).foregroundStyle(Tone.warn)
                    }
                } else {
                    mono(path.isEmpty ? (summary.isMain ? "Claude.app" : "Claude – \(summary.label).app") : (path as NSString).lastPathComponent, help: path)
                }
            }
            row("Terminal command") { summary in
                if let command = summary.command { mono(command, tone: Tone.text) }
            }
            row("Data folder") { summary in
                let dir = model.account(id: summary.id)?.dataDir ?? ""
                mono(dir.replacingOccurrences(of: "~/Library/Application Support/", with: ".../"), help: dir)
            }
            row("Terminal folder") { summary in
                let account = model.account(id: summary.id)
                mono(account?.cliConfigDir.flatMap { $0.isEmpty ? nil : $0 } ?? (account?.isDefault == true ? "~/.claude" : "None"))
            }
            row("Sidebar folders") { summary in
                if summary.isMain {
                    Text("The source").font(.system(size: 13.5))
                } else if let account = model.account(id: summary.id) {
                    let mode = SidebarSectionsMode(for: account)
                    Text(mode == .ask ? "Ask each time" : mode == .never ? "Never copied" : "Copied every time").font(.system(size: 13.5))
                }
            }
        }
    }

    // MARK: Pieces

    private func bringInReason(_ summary: AccountSummary) -> String? {
        model.writeGate.busyReason ?? (summary.isOpen ? "Quit \(summary.label) first." : summary.needsAttention ? "\(summary.label) needs attention first." : nil)
    }

    @ViewBuilder private func matchButton(_ match: AccountMatch, _ summary: AccountSummary) -> some View {
        if !model.legacyImportPending, let main = summaries.first(where: \.isMain) {
            let reason = model.matchBlockedReason(summary.id)
            Button("Match \(main.label)") {
                model.present { MatchSheet(model: model, account: summary.id, from: main.label, match: match) }
            }
            .buttonStyle(.lineSmall)
            .disabled(reason != nil)
            .reason(reason)
            .padding(.top, 5)
        }
    }

    private func header(_ summary: AccountSummary) -> some View {
        let account = model.account(id: summary.id)
        let extra = model.extra(summary.id)
        return VStack(alignment: .leading, spacing: 0) {
            if let account { AppIconBadge(account: account, size: 52, ring: Tone.shell) }
            Button { model.show(account: summary.id) } label: {
                HStack(spacing: 8) {
                    Text(summary.label).font(.system(size: 18, weight: .bold)).tracking(-0.2)
                    if let plan = extra.plan { Tag(plan) }
                }
            }
            .buttonStyle(.plain).padding(.top, 12)
            Text(extra.email ?? (summary.isSignedIn ? "" : "Not signed in")).font(.system(size: 12.5)).foregroundStyle(Tone.faint).lineLimit(1).padding(.top, 1)
            StatusLabel(summary.isOpen ? "Open now" : "Closed", mood: summary.isOpen ? .green : .plain).padding(.top, 6)
            HStack(spacing: 6) {
                if let account, !model.legacyImportPending {
                    Button(summary.isOpen ? "Show" : "Open") { model.open(accountId: account.id) }.buttonStyle(.lineSmall)
                }
                Button("Page") { model.show(account: summary.id) }.buttonStyle(.lineSmall)
            }
            .padding(.top, 12)
        }
        .padding(.trailing, 14).padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(Tone.lineStrong).frame(height: 1) }
    }

    private func group(_ title: String, note: String? = nil) -> some View {
        GridRow {
            VStack(alignment: .leading, spacing: 4) {
                Text(title.uppercased()).tracking(0.5).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tone.faint)
                if let note { sub(note) }
            }
            .padding(.top, 26).padding(.bottom, 4)
            .gridCellColumns(summaries.count + 1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row<Cell: View>(_ label: String, @ViewBuilder cell: @escaping (AccountSummary) -> Cell) -> some View {
        GridRow {
            rowLabel(label)
            ForEach(summaries, id: \.id) { summary in
                box { cell(summary) }
            }
        }
    }

    /// Token counts come from the history on disk. Accounts that keep one history have one number between them, so it
    /// is written once, across their columns. `value` is asked about the account the others are counted under.
    private func countedRow(_ label: String, value: @escaping (String) -> String) -> some View {
        GridRow {
            rowLabel(label)
            ForEach(runs, id: \.first) { run in
                let group = model.workspace.watch.group(of: run[0])
                box {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(value(group[0])).font(.system(size: 13.5).monospacedDigit())
                        if run.count > 1 {
                            sub(run.count == 2 ? "for both accounts" : "for \(run.count) accounts together")
                        } else if group.count > 1 {
                            sub("with \(names(group.filter { $0 != run[0] }))")
                        }
                    }
                }
                .gridCellColumns(run.count)
            }
        }
    }

    /// Why some totals are written once, or nil when every account has its own.
    private var sharedNote: String? {
        let groups = model.workspace.watch.shared.map { "\(names($0)) share conversations, so their tokens cannot be told apart." }
        return groups.isEmpty ? nil : groups.joined(separator: " ")
    }

    /// Neighbouring columns counted as one.
    private var runs: [[String]] {
        summaries.map(\.id).reduce(into: []) { runs, id in
            if let last = runs.last?.last, model.workspace.watch.group(of: id) == model.workspace.watch.group(of: last) {
                runs[runs.count - 1].append(id)
            } else {
                runs.append([id])
            }
        }
    }

    private func names(_ ids: [String]) -> String {
        let labels = ids.map { id in summaries.first { $0.id == id }?.label ?? id }
        return labels.count > 1 ? labels.dropLast().joined(separator: ", ") + " and " + (labels.last ?? "") : labels.joined()
    }

    // Both kinds of cell take the height of their row, so the line under a row is one line.
    private func rowLabel(_ label: String) -> some View {
        Text(label).font(.system(size: 13)).foregroundStyle(Tone.soft)
            .padding(.vertical, 11).frame(width: 168, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
    }

    private func box<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 1) { content() }
            .padding(.vertical, 11).padding(.trailing, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
    }

    private func big(_ text: String, tone: Color = Tone.text) -> some View {
        Text(text).font(.system(size: 15, weight: .semibold).monospacedDigit()).foregroundStyle(tone)
    }

    private func sub(_ text: String, tone: Color = Tone.faint) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(tone)
    }

    private func mono(_ text: String, tone: Color = Tone.soft, help: String = "") -> some View {
        Text(text).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(tone).lineLimit(1).truncationMode(.middle).help(help)
    }
}

/// Shown until the old setup is taken over: what was found, what the button changes, and the button.
private struct SetupCard: View {
    let model: AppModel

    private var found: String {
        let names = model.summaries.map(\.label)
        let list = names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "") : names.joined()
        return names.count == 1 ? "It found 1 account on this Mac: \(list)." : "It found \(names.count) accounts on this Mac: \(list)."
    }

    private var changes: String {
        let apps = model.accounts.filter { !$0.isDefault }.map { "Claude – \($0.label)" }
        let kept = "Your conversations, sign-ins and Terminal commands stay as they are."
        guard !apps.isEmpty else { return kept }
        return "Setting up rebuilds \(apps.joined(separator: ", ")) in your Applications folder; the old one goes to the Trash. \(kept)"
    }

    var body: some View {
        let problem = model.setupLocationProblem
        VStack(alignment: .leading, spacing: 10) {
            Text("Set up \(Brand.productName)")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Tone.text)
            Text("\(found) Set it up to bring conversations from one to another, share your skills, and add accounts.")
                .font(.system(size: 13))
                .foregroundStyle(Tone.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(problem.map { "First: \($0)" } ?? changes)
                .font(.system(size: 12.5))
                .foregroundStyle(Tone.soft)
                .fixedSize(horizontal: false, vertical: true)
            if problem == nil {
                Button("Set up") { Task { await model.previewLegacyImport() } }
                    .buttonStyle(.key)
                    .disabled(model.writeGate.owner != nil)
                    .padding(.top, 4)
            } else {
                Button("Show the app in Finder") { model.revealApp() }
                    .buttonStyle(.key)
                    .padding(.top, 4)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Tone.accentWash))
    }
}
