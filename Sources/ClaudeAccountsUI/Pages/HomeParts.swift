import SwiftUI
import ClaudeAccountsCore

/// The accounts as columns of one ledger: a short bar in the account's colour, its name and state, what it spent this
/// week, the last fortnight as bars, and what it can still do. No boxes: the columns are told apart by space.
struct HomeLedger: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHead("Accounts") { LinkButton("Compare") { model.selection = .overview } }
            // Every account side by side and sharing the width; when they do not fit, they wrap.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 40) {
                    ForEach(model.accounts, id: \.id) { account in
                        HomeLedgerColumn(model: model, account: account).frame(minWidth: 250)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 460), spacing: 40, alignment: .top)], alignment: .leading, spacing: 34) {
                    ForEach(model.accounts, id: \.id) { account in
                        HomeLedgerColumn(model: model, account: account)
                    }
                }
            }
            Rectangle().fill(Tone.line).frame(height: 1).padding(.top, 2)
        }
    }
}

private struct HomeLedgerColumn: View {
    let model: AppModel
    let account: AccountCopy

    var body: some View {
        let watch = model.workspace.watch
        let summary = model.summary(for: account)
        let extra = model.extra(account.id)
        let key = model.openKey(for: account)
        let now = model.now()
        let week = watch.usageDays.filter { $0.daysAgo < 7 }.reduce(0) { $0 + ($1.tokensK[account.id] ?? 0) }
        let bars = watch.usageDays.filter { $0.daysAgo < 14 }.sorted { $0.daysAgo > $1.daysAgo }.map { $0.tokensK[account.id] ?? 0 }
        let out = watch.outNow(account.id, now: now)
        let sharedHit = watch.sharedHit(account.id, now: now)
        let opus = watch.opusOut(account.id, now: now)
        // What accounts that share their conversations used is under the first of them.
        let counted = watch.isCounted(account.id)
        let with = watch.group(of: account.id).filter { $0 != account.id }.map { model.accountLabel($0) }.joined(separator: " and ")
        VStack(alignment: .leading, spacing: 0) {
            RoundedRectangle(cornerRadius: 1.5).fill(model.tint(account.id)).frame(width: 28, height: 3).padding(.bottom, 14)
            Button { model.show(account: account.id) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(summary.label).font(.system(size: 18, weight: .semibold))
                        if let plan = extra.plan { Tag(plan) }
                    }
                    StatusLabel(
                        summary.isOpen ? "Open now" : (extra.minutesSinceUsed.map { "Closed, last used " + Words.lastUsed(minutes: $0) } ?? "Closed"),
                        mood: summary.isOpen ? .green : .plain
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if watch.usageDays.isEmpty {
                    Text("Counting").font(.system(size: 16, weight: .semibold)).foregroundStyle(Tone.faint)
                } else if !counted {
                    Text("Counted with \(model.accountLabel(watch.group(of: account.id)[0]))").font(.system(size: 16, weight: .semibold)).foregroundStyle(Tone.soft)
                } else {
                    Text(week > 0 ? Words.tokens(k: week) : "None").font(.system(size: 30, weight: .bold).monospacedDigit()).tracking(-0.4)
                    Text(with.isEmpty ? "this week" : "this week, with \(with)").font(.system(size: 13)).foregroundStyle(Tone.faint).lineLimit(1)
                }
            }
            .padding(.top, 16)
            if bars.contains(where: { $0 > 0 }) {
                let peak = max(bars.max() ?? 1, 1)
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(Array(bars.enumerated()), id: \.offset) { index, value in
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(model.tint(account.id).opacity(index == bars.count - 1 ? 1 : (value > 0 ? 0.55 : 0.18)))
                            .frame(height: max(3, 30 * CGFloat(value) / CGFloat(peak)))
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 30, alignment: .bottom)
                .padding(.top, 10)
            }
            if let card = model.planCards.first(where: { $0.id == account.id }), card.meters.contains(where: { $0.percent != nil }) {
                VStack(spacing: 7) {
                    ForEach(card.meters.prefix(2)) { meter in
                        HStack(spacing: 10) {
                            Text(meter.label).font(.system(size: 12)).foregroundStyle(Tone.soft).frame(width: 52, alignment: .leading)
                            PlanBar(percent: meter.percent, tint: model.tint(account.id), height: 4)
                            Text(meter.percent.map { "\($0)%" } ?? "").font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .frame(width: 36, alignment: .trailing)
                        }
                        .help(meter.note)
                    }
                }
                .padding(.top, 14)
            }
            if let out {
                VStack(alignment: .leading, spacing: 2) {
                    StatusLabel("Out of usage", mood: .red)
                    if let back = out.resetsAt { Text(LimitsReal.back(back, now: now)).font(.system(size: 12.5)).foregroundStyle(Tone.soft) }
                }
                .padding(.top, 14)
            } else if let sharedHit {
                VStack(alignment: .leading, spacing: 2) {
                    StatusLabel("One of them reached a limit", mood: .amber)
                    if let back = sharedHit.resetsAt { Text(LimitsReal.back(back, now: now)).font(.system(size: 12.5)).foregroundStyle(Tone.soft) }
                }
                .padding(.top, 14)
            } else if let opus {
                VStack(alignment: .leading, spacing: 2) {
                    StatusLabel("Opus limit reached", mood: .amber)
                    if let back = opus.resetsAt { Text(LimitsReal.back(back, now: now)).font(.system(size: 12.5)).foregroundStyle(Tone.soft) }
                }
                .padding(.top, 14)
            }
            HStack(spacing: 8) {
                if summary.waitingCount > 0 {
                    Text("\(summary.waitingCount) waiting").font(.system(size: 12.5)).foregroundStyle(Tone.warn)
                }
                Spacer(minLength: 4)
                if !model.legacyImportPending {
                    Button(summary.isOpen ? "Show window" : "Open \(summary.label)") { model.open(accountId: account.id) }
                        .buttonStyle(.lineSmall).disabled(key.disabledReason != nil).reason(key.disabledReason)
                }
            }
            .padding(.top, 16)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// The newest conversation, set large: what you were doing, where, and one button to go on. The one raised object on Home.
struct HomeContinue: View {
    let model: AppModel
    let session: WorkSession

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Pick up where you left off").font(.system(size: 13, weight: .medium)).foregroundStyle(Tone.faint)
                Spacer(minLength: 8)
                Text(Words.ago(minutes: session.minutesAgo)).font(.system(size: 12.5).monospacedDigit()).foregroundStyle(Tone.faint)
            }
            Text(session.title)
                .font(.system(size: 24, weight: .semibold)).tracking(-0.3)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            HStack(spacing: 14) {
                HStack(spacing: 5) {
                    Image(systemName: session.project.isEmpty ? "bubble.left" : "folder").font(.system(size: 11))
                    Text(session.project.isEmpty ? "No project" : session.project)
                }
                .foregroundStyle(Tone.soft)
                if !session.branch.isEmpty {
                    HStack(spacing: 5) { Image(systemName: "arrow.triangle.branch").font(.system(size: 11)); Text(session.branch) }.foregroundStyle(Tone.faint)
                }
                if session.hasTranscript { Text(Words.duration(session.minutes)).foregroundStyle(Tone.faint) }
                if session.commits > 0 { Text(Words.plural(session.commits, "commit")).foregroundStyle(Tone.faint) }
                if session.files > 0 { Text(Words.plural(session.files, "file")).foregroundStyle(Tone.faint) }
            }
            .font(.system(size: 13)).lineLimit(1)
            .padding(.top, 8)
            HStack(spacing: 10) {
                Button { model.resumePreferred(session, in: session.account) } label: {
                    HStack(spacing: 6) { Image(systemName: "play.fill").font(.system(size: 10)); Text("Resume in \(model.accountLabel(session.account))") }
                }
                .buttonStyle(.key)
                // The other way of the two, next to the one Settings chose.
                if model.desktopLinksAvailable {
                    let terminal = !model.opensSessionsInTerminal
                    Button {
                        if terminal { model.resume(session, in: session.account) } else { model.resumeInDesktop(session, in: session.account) }
                    } label: {
                        HStack(spacing: 6) { Symbol(terminal ? "terminal" : "macwindow", size: 12); Text(terminal ? "Terminal" : "Desktop app") }
                    }
                    .buttonStyle(.line)
                }
                Button("Details") { model.openSession(session.id) }.buttonStyle(.line)
                Spacer(minLength: 8)
                AccountDots(model: model, ids: session.holders, ring: Tone.row)
            }
            .padding(.top, 20)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Tone.row))
    }
}

/// What needs attention, as a plain list: a coloured symbol, the sentence, and the one button for it.
struct HomeNeeds: View {
    struct Item: Identifiable {
        var id: String
        var mood: Mood
        var symbol: String
        var title: String
        var detail: String
        var button: String
        var run: @MainActor () -> Void
    }

    var items: [Item]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if items.isEmpty {
                HStack(spacing: 11) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 17)).foregroundStyle(Tone.fine)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Nothing needs you").font(.system(size: 14, weight: .semibold))
                        Text("Nothing is waiting, and nothing looks wrong.").font(.system(size: 13)).foregroundStyle(Tone.soft)
                    }
                }
            } else {
                SectionHead("Needs you", count: "\(items.count)") {}.padding(.bottom, 4)
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: item.symbol).font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(item.mood == .plain ? Tone.soft : item.mood.ink)
                            .frame(width: 20, height: 20).padding(.top, 1)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(.system(size: 14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                            Text(item.detail).font(.system(size: 13)).foregroundStyle(Tone.soft).fixedSize(horizontal: false, vertical: true)
                            Button(item.button, action: item.run).buttonStyle(.lineSmall).padding(.top, 5)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 14)
                    .overlay(alignment: .top) { if index > 0 { Rectangle().fill(Tone.line).frame(height: 1) } }
                }
            }
        }
    }
}
