import SwiftUI

/// The 360 pt panel at the right of the Sessions page: what a conversation was about, what it changed, where it
/// lives, and what can be done with it.
struct SessionDetailPanel: View {
    let model: AppModel
    var session: WorkSession
    var openMenu: (PopMenuSpec) -> Void

    private var store: SessionStore { model.workspace.sessions }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                actions
                if let by = session.newerBy {
                    ForEach(model.accounts.map(\.id).filter { session.isStale(in: $0) }, id: \.self) { into in newer(by: by, into: into) }
                }
                rule.padding(.top, 20)
                stats
                heading("Where it lives")
                lives
                heading("What was asked")
                Text(asked)
                    .font(.system(size: 13.5))
                    .foregroundStyle(session.prompt.isEmpty ? Tone.faint : Tone.text)
                    .lineSpacing(4.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if !session.changed.isEmpty {
                    heading("What it changed")
                    changed
                }
                rule.padding(.top, 22)
                more.padding(.top, 14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.top, 22)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.never)
    }

    private var asked: String {
        if !session.prompt.isEmpty { return session.prompt }
        if session.reading { return "Reading this conversation." }
        return session.hasTranscript ? "Nothing was typed in this conversation yet." : "The transcript of this conversation is not on this Mac."
    }

    private var rule: some View { Rectangle().fill(Tone.line).frame(height: 1) }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Tone.soft)
            .padding(.top, 22)
            .padding(.bottom, 9)
            .accessibilityAddTraits(.isHeader)
    }

    /// The project and branch in words over the title; the project name opens the project.
    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if session.project.isEmpty {
                    Label("No project", systemImage: "bubble.left").foregroundStyle(Tone.faint)
                } else if store.project(id: session.project) == nil {
                    Label("\(session.project) (folder gone)", systemImage: "folder").foregroundStyle(Tone.faint)
                    if let missing = model.missingProjectFolder(of: session) {
                        Button("Find the folder...") { Task { await model.chooseReconnect(for: missing) } }
                            .buttonStyle(.quietSmall)
                    }
                } else {
                    Button { model.selection = .project(session.project) } label: {
                        Label(session.project, systemImage: "folder")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Tone.soft)
                    .help("Open the project")
                }
                if !session.branch.isEmpty {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 10.5)).foregroundStyle(Tone.faint)
                    Text(session.branch).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Tone.faint).lineLimit(1)
                }
            }
            .font(.system(size: 12.5, weight: .medium))
            .labelStyle(.titleAndIcon)
            Text(session.title)
                .font(.system(size: 21, weight: .bold))
                .tracking(-0.3)
                .foregroundStyle(Tone.text)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var stats: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .leading), count: 3), alignment: .leading, spacing: 16) {
            fact(measured(Words.duration(session.minutes)), "First to last")
            fact(measured("\(session.messages)"), "Messages")
            fact(measured(Words.tokens(k: session.tokensK)), "Tokens")
            fact(measured("\(session.files)"), "Files written")
            fact(measured("\(session.commits)"), "Commits")
            VStack(alignment: .leading, spacing: 0) {
                Text(measured(session.model)).font(.system(size: 15, weight: .semibold)).frame(height: 23, alignment: .leading).lineLimit(1)
                Text("Model").font(.system(size: 12)).foregroundStyle(Tone.faint)
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.top, 18)
    }

    /// A number read from the transcript, or "Unknown" when there is no transcript to read it from.
    private func measured(_ value: String) -> String { session.hasTranscript ? value : session.reading ? "..." : "Unknown" }

    private func fact(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.system(size: 15, weight: .semibold).monospacedDigit()).foregroundStyle(Tone.text).frame(height: 23, alignment: .leading)
            Text(label).font(.system(size: 12)).foregroundStyle(Tone.faint)
        }
        .accessibilityElement(children: .combine)
    }

    private var actions: some View {
        WrapLayout(spacing: 8, rowSpacing: 8) {
            Button {
                openMenu(PopMenuSpec(anchor: "resume", entries: model.resumeMenuEntries(for: session), trailingEdge: false))
            } label: {
                HStack(spacing: 6) {
                    Text("Resume in \(model.accountLabel(session.account))")
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                }
            }
            .buttonStyle(.keySmall)
            .popAnchor("resume")
            if model.desktopLinksAvailable {
                Button {
                    model.resumeInDesktop(session, in: session.account)
                } label: {
                    HStack(spacing: 6) { Symbol("macwindow", size: 12); Text("Desktop app") }
                }
                .buttonStyle(.lineSmall)
            }
            Button {
                model.resume(session, in: session.account)
            } label: {
                HStack(spacing: 6) { Symbol("terminal", size: 12); Text("Terminal") }
            }
            .buttonStyle(.lineSmall)
            Button { model.presentTranscript(session) } label: {
                HStack(spacing: 6) { Symbol("text.alignleft", size: 11); Text("Read the transcript") }
            }
            .buttonStyle(.quiet)
            .padding(.leading, -10)
        }
        .padding(.top, 18)
    }

    private func newer(by: String, into: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Symbol(Glyph.warn, size: 15).foregroundStyle(Tone.warn).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text("Newer messages in \(model.accountLabel(by))").font(.system(size: 14, weight: .semibold)).foregroundStyle(Tone.text)
                Text("\(model.accountLabel(into)) has an older copy of this conversation.")
                    .font(.system(size: 13.5)).foregroundStyle(Tone.soft)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Refresh \(model.accountLabel(into))") { model.performBringIn([session.id], into: into) }
                    .buttonStyle(.keySmall)
                    .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Tone.warnWash))
        .padding(.top, 18)
    }

    private var lives: some View {
        VStack(spacing: 6) {
            ForEach(model.accounts, id: \.id) { account in
                let has = session.holders.contains(account.id)
                HStack(spacing: 10) {
                    Circle().fill(model.tint(account.id)).frame(width: 8, height: 8).frame(width: 18)
                    Text(account.label).font(.system(size: 13.5)).foregroundStyle(has ? Tone.text : Tone.faint)
                    Spacer(minLength: 8)
                    if session.isStale(in: account.id) {
                        StatusLabel("Older copy", mood: .amber)
                    } else if has {
                        // Only the latest activity is known, not where it began.
                        let only = session.latestAccounts == [account.id]
                        StatusLabel(only ? "Latest" : "Has it", mood: .green)
                    } else if model.canBringIn(session, into: account.id) {
                        Button("Bring in") { model.performBringIn([session.id], into: account.id) }
                            .buttonStyle(.lineSmall)
                    }
                }
                .frame(minHeight: 24)
            }
        }
    }

    private var changed: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(session.changed, id: \.self) { file in
                HStack(spacing: 8) {
                    Symbol("doc", size: 12).foregroundStyle(Tone.faint).frame(width: 12)
                    Text(file)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(Tone.soft)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.vertical, 4)
            }
            if session.files > session.changed.count {
                Text("and \(session.files - session.changed.count) more")
                    .font(.system(size: 12.5)).foregroundStyle(Tone.faint)
                    .padding(.top, 4)
            }
        }
    }

    private var more: some View {
        WrapLayout(spacing: 8, rowSpacing: 8) {
            Button {
                store.togglePin(session.id)
                model.notify(session.pinned ? "Unpinned" : "Pinned")
            } label: {
                HStack(spacing: 6) { Symbol(session.pinned ? "star.fill" : "star", size: 11); Text(session.pinned ? "Pinned" : "Pin") }
            }
            .buttonStyle(.capsuleSmall)
            Button {
                model.copyToPasteboard(session.cliId)
                model.notify("Copied the session id")
            } label: {
                HStack(spacing: 6) { Symbol(Glyph.copy, size: 11); Text("Copy id") }
            }
            .buttonStyle(.capsuleSmall)
            if !session.project.isEmpty, store.project(id: session.project) != nil {
                Button {
                    model.selection = .project(session.project)
                } label: {
                    HStack(spacing: 6) { Symbol("folder", size: 11); Text("Project") }
                }
                .buttonStyle(.capsuleSmall)
            }
        }
    }
}
