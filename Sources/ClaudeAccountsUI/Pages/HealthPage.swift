import AppKit
import SwiftUI

/// Checks of the setup, each with a safe fix, the versions, and a report for support.
struct HealthPage: View {
    let model: AppModel
    @State private var showReport = false

    private var safety: SafetyStore { model.workspace.safety }

    var body: some View {
        Page {
            if safety.checks.isEmpty {
                PageHead("Health", subtitle: "Reading your accounts, apps and folders.")
                EmptyNote(
                    symbol: "heart.text.square", title: "Running the checks",
                    text: "The app checks the Claude app version, the apps in Applications, the Terminal commands, the folders of each account and the backups. It only reads; it changes nothing."
                )
            } else {
                content
            }
        }
        .task { if safety.checks.isEmpty { await model.runHealthChecks(refreshFirst: true) } }
    }

    private var subtitle: String {
        if safety.isChecking { return "Checking your accounts, apps and folders." }
        let good = safety.working.count
        let bad = safety.problems.count
        let pass = "\(Words.plural(good, "check")) pass\(good == 1 ? "es" : "")"
        let need = bad > 0 ? ", \(bad) need\(bad == 1 ? "s" : "") a look" : ""
        return "\(pass)\(need). Last checked \(WatchDates.ago(safety.checkedAt))."
    }

    private var content: some View {
        let bad = safety.problems
        let checking = safety.isChecking
        return VStack(alignment: .leading, spacing: 0) {
            PageHead("Health", subtitle: subtitle) {
                Button { run() } label: {
                    if checking {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking") }
                    } else {
                        WatchActionLabel(symbol: Glyph.refresh, title: "Run checks again")
                    }
                }
                .buttonStyle(.line)
                .disabled(checking)
            }
            if !checking { banner(bad) }
            checksSection(bad: bad, checking: checking)
            versions
            diagnostics
        }
    }

    // MARK: Banner

    @ViewBuilder
    private func banner(_ bad: [HealthCheck]) -> some View {
        Group {
            if bad.isEmpty, model.accounts.isEmpty {
                Banner(symbol: "person.2", title: "No account yet", text: "Add an account, and its folders, app and Terminal command are checked here.", mood: .plain)
            } else if bad.isEmpty {
                Banner(symbol: "checkmark.circle.fill", title: "Everything is in order", text: "All \(safety.checks.count) checks pass.", mood: .green)
            } else {
                let fails = bad.contains { $0.status == .fail }
                Banner(
                    symbol: Glyph.warn, title: bad.count == 1 ? "1 thing needs a look" : "\(bad.count) things need a look",
                    text: "Your accounts keep working. Each one says what to do about it. This page only reads; it changes nothing.",
                    mood: fails ? .red : .amber
                ) {}
            }
        }
        .padding(.top, 22)
    }

    // MARK: Checks

    private func checksSection(bad: [HealthCheck], checking: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !bad.isEmpty, !checking {
                SectionHead("Needs a look", count: "\(bad.count)").padding(.bottom, 4)
                VStack(spacing: 0) { ForEach(bad) { check in HealthRow(model: model, check: check, checking: false, first: false) } }
            }
            SectionHead(checking ? "Checks" : "Working", count: "\(checking ? safety.checks.count : safety.working.count)")
                .padding(.top, !bad.isEmpty && !checking ? 34 : 0)
                .padding(.bottom, 4)
            let shown = checking ? safety.checks : safety.working
            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, check in
                    HealthRow(model: model, check: check, checking: checking, first: index == 0)
                }
            }
        }
        .padding(.top, 34)
    }

    // MARK: Versions

    private var versions: some View {
        WatchSection("Versions") {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    WatchColumnTitle("Component")
                    WatchColumnTitle("Account", width: 130)
                    WatchColumnTitle("Version", width: 130)
                    WatchColumnTitle("Where")
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
                ForEach(safety.versions) { row in
                    HStack(spacing: 10) {
                        Text(row.component).frame(maxWidth: .infinity, alignment: .leading)
                        Group {
                            if let account = row.account {
                                HStack(spacing: 8) { model.avatar(account, size: 18); Text(model.accountLabel(account)) }
                            } else {
                                Text("All accounts").foregroundStyle(Tone.faint)
                            }
                        }
                        .frame(width: 130, alignment: .leading)
                        Text(row.version).monospacedDigit().frame(width: 130, alignment: .leading)
                        Text(row.location)
                            .font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Tone.faint)
                            .lineLimit(1).truncationMode(.tail).help(row.location)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 13.5))
                    .padding(.horizontal, 10).padding(.vertical, 11)
                    .overlay(alignment: .bottom) { Rectangle().fill(Tone.line).frame(height: 1) }
                }
            }
            .padding(.top, 6)
        }
    }

    // MARK: Diagnostics

    private var diagnostics: some View {
        let report = safety.supportReport(accountCount: model.accounts.count)
        return WatchSection("Diagnostics") {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("A report for support").font(.system(size: 14, weight: .semibold))
                    Text("Versions, the result of each check and the folder layout. It holds no conversations, no file contents, no email addresses and no sign-ins.")
                        .font(.system(size: 13.5)).foregroundStyle(Tone.soft).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { showReport.toggle() } label: { WatchActionLabel(symbol: showReport ? "eye.slash" : "eye", title: showReport ? "Hide it" : "Look at it") }
                    .buttonStyle(.line)
                Button { copy(report) } label: { WatchActionLabel(symbol: "square.on.square", title: "Copy a report for support") }
                    .buttonStyle(.line)
            }
            .padding(.horizontal, 10).padding(.vertical, 14)
            if showReport {
                ScrollView {
                    Text(report)
                        .font(.system(size: 12.5, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14).padding(.vertical, 12)
                }
                .frame(maxHeight: 230)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Tone.tile))
                .padding(.top, 12)
            }
        }
    }

    // MARK: Actions

    private func run() {
        Task {
            await model.runHealthChecks(refreshFirst: true)
            let bad = safety.problems.count
            model.notify(bad > 0 ? "Checks done. \(Words.plural(bad, "thing")) \(bad == 1 ? "needs" : "need") a look." : "Checks done. Everything is in order.")
        }
    }

    private func copy(_ report: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        model.notify("Report copied. Paste it into your message to support.")
    }
}

private struct HealthRow: View {
    let model: AppModel
    let check: HealthCheck
    let checking: Bool
    let first: Bool
    @State private var hovering = false

    var body: some View {
        let problem = check.status != .ok && !checking
        HStack(alignment: .top, spacing: 14) {
            Group {
                if checking {
                    ProgressView().controlSize(.small)
                } else {
                    Symbol(
                        check.status == .ok ? "checkmark.circle.fill" : check.status == .warn ? "exclamationmark.triangle" : "xmark",
                        size: 18
                    )
                    .foregroundStyle(check.status == .ok ? Tone.fine : check.status == .warn ? Tone.warn : Tone.danger)
                }
            }
            .frame(width: 20, height: 20).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(check.name).font(.system(size: 14, weight: .semibold))
                Text(checking ? "Checking" : check.text).font(.system(size: 13.5)).foregroundStyle(Tone.soft)
                    .fixedSize(horizontal: false, vertical: true)
                if problem, let fix = check.fix {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Symbol("lightbulb", size: 12)
                        Text(fix.does).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 12.5)).foregroundStyle(Tone.faint).padding(.top, 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if problem {
                HStack(spacing: 8) {
                    if let see = check.fix { Button(see.seeTitle) { model.selection = see.seeRoute }.buttonStyle(.quietSmall) }
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous)
                .fill(problem ? (check.status == .fail ? Tone.dangerWash : Tone.warnWash) : (hovering ? Tone.hover : Color.clear))
        )
        .overlay(alignment: .top) { if !first && !problem { Rectangle().fill(Tone.line).frame(height: 1).padding(.horizontal, 10) } }
        .padding(.bottom, problem ? 6 : 0)
        .onHover { hovering = $0 }
    }
}
