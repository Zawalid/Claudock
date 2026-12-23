import SwiftUI
import ClaudeAccountsCore

/// One account: a header with its app icon, name and open button, an account-colour rule, and four tabs.
struct AccountPage: View {
    @Bindable var model: AppModel
    let account: AccountCopy

    private var summary: AccountSummary { model.summary(for: account) }

    var body: some View {
        let summary = summary
        let facts = model.facts(for: account.id)
        let tint = model.tint(account.id)
        Page {
            Crumb(title: "All accounts") { model.selection = .overview }
            AccountHero(model: model, account: account, summary: summary)
            Rectangle().fill(tint).frame(height: 3).clipShape(Capsule()).padding(.top, 20)
            TabBar(items: tabs(summary: summary, facts: facts), selection: $model.accountTab)
            switch model.accountTab {
            case .overview: AccountOverviewTab(model: model, account: account, summary: summary)
            case .sessions: AccountSessionsTab(model: model, account: account, summary: summary)
            case .library: AccountLibraryTab(model: model, account: account)
            case .setup: AccountSetupTab(model: model, account: account, summary: summary)
            }
        }
        .id(account.id)
    }

    private func tabs(summary: AccountSummary, facts: AccountFacts) -> [TabBar<AccountTab>.Item] {
        let waiting = summary.waitingCount
        // The same list the tab shows, Terminal conversations included.
        let held = model.sessionFiles.loaded ? model.workspace.sessions.held(by: account.id).count : summary.conversationCount
        return [
            .init(id: .overview, title: "Overview"),
            .init(id: .sessions, title: "Sessions", count: waiting > 0 ? "\(waiting) waiting" : "\(held)", warn: waiting > 0),
            .init(id: .library, title: "Library", count: facts.libraryTotal > 0 ? "\(facts.libraryTotal)" : nil),
            .init(id: .setup, title: "Setup"),
        ]
    }
}

/// Icon, name and plan, state, e-mail and command; Open, Terminal and a menu at the right.
private struct AccountHero: View {
    let model: AppModel
    let account: AccountCopy
    let summary: AccountSummary

    var body: some View {
        let extra = model.extra(account.id)
        let key = model.openKey(for: account)
        HStack(alignment: .center, spacing: 20) {
            AppIconBadge(account: account, size: 64, ring: Tone.shell)
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 10) {
                    Text(summary.label).font(.system(size: 28, weight: .bold)).tracking(-0.4).foregroundStyle(Tone.text)
                        .accessibilityAddTraits(.isHeader)
                    if let plan = extra.plan { Tag(plan) }
                    if summary.isMain && extra.plan == nil { Tag("Main account") }
                }
                FlowLayout(spacing: 14, lineSpacing: 6) {
                    StatusLabel(summary.isOpen ? "Open now" : "Closed", mood: summary.isOpen ? .green : .plain)
                    if let email = extra.email {
                        Text(email).font(.system(size: 13.5)).foregroundStyle(Tone.soft)
                    } else if summary.isChecked, !summary.isSignedIn {
                        Text("Not signed in").font(.system(size: 13.5)).foregroundStyle(Tone.soft)
                    }
                    if let command = summary.command {
                        HStack(spacing: 7) {
                            Text("In Terminal, type").font(.system(size: 13.5)).foregroundStyle(Tone.soft)
                            CommandChip(text: command)
                        }
                    }
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                if !model.legacyImportPending {
                    Button(key.title) { model.open(accountId: account.id) }
                        .buttonStyle(.key)
                        .disabled(key.disabledReason != nil)
                        .reason(key.disabledReason)
                    if summary.command != nil {
                        Button { model.startInTerminal(account) } label: {
                            HStack(spacing: 6) { Image(systemName: "terminal").font(.system(size: 12, weight: .medium)); Text("Terminal") }
                        }
                        .buttonStyle(.line)
                    }
                }
                moreMenu
            }
            // The buttons keep their words; the column beside them wraps instead.
            .fixedSize()
        }
    }

    private var moreMenu: some View {
        Menu {
            Button("Name and colour") { model.presentRename(of: account.id) }
            if let appPath = model.extra(account.id).appPath {
                Button("Show app in Finder") { model.showInFinder(appPath) }
            }
            Button("Show data folder in Finder") { model.showInFinder(account.dataDir) }
            if let command = summary.command { Button("Copy Terminal command") { model.copyToPasteboard(command) } }
            if !summary.isMain {
                Divider()
                Button("Remove \(summary.label)", role: .destructive) { model.presentRemoval(of: account.id) }
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Tone.tile))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More")
    }
}
