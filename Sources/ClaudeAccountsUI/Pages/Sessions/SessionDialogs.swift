import AppKit
import SwiftUI
import ClaudeAccountsCore

// The dialogs and actions about conversations that other pages call: read a transcript, bring conversations into an
// account, resume.

extension AppModel {
    /// The Terminal command of an account: `claude`, `claude2` and so on. Empty when it has none: plain `claude`
    /// would run as the main account, so nothing stands in for it.
    func command(for account: String) -> String { summary(id: account)?.command ?? "" }

    /// Whether a conversation can be copied into an account. It is copied from the main account.
    func canBringIn(_ session: WorkSession, into id: String) -> Bool {
        guard let main = accounts.first(where: \.isDefault) ?? accounts.first else { return false }
        return session.bringable && id != main.id && session.holders.contains(main.id)
    }

    /// What Resume in Terminal would run, or nil when the account has no command or the conversation has no id.
    func resumeLine(for session: WorkSession, in account: String? = nil) -> String? {
        let command = command(for: account ?? session.account)
        let id = session.cliId
        guard !command.isEmpty, !id.isEmpty else { return nil }
        return "\(command) --resume \(id)"
    }

    /// A search of its own, for a list of conversations.
    func talkSearch() -> TalkSearch { sessionFiles.talkSearch() }

    /// Shows the Sessions page with one conversation chosen in its panel.
    func openSession(_ id: String) {
        workspace.sessions.selectedId = id
        selection = .sessions
    }

    func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Resume

    /// The folder a conversation was made in, when the project is known.
    func folder(of session: WorkSession) -> String? {
        if !session.cwd.isEmpty { return session.cwd }
        return workspace.sessions.projects.first { $0.id == session.project }.map { $0.full ?? $0.path }
    }

    /// Why `claude --resume` in `account` would not find this conversation, or nil when it would.
    func resumeBlockedReason(_ session: WorkSession, in account: String) -> String? {
        if resumeLine(for: session, in: account) == nil {
            return "\(accountLabel(account)) cannot resume this one: it has no Terminal command, or the conversation has no id."
        }
        if let folder = folder(of: session), !folderExists(folder) {
            return "The folder of this conversation is not on this Mac any more: \(folder)"
        }
        guard let target = self.account(id: account),
              accountHoldsTranscript(cliId: session.cliId, account: target, home: dependencies.context.home)
        else {
            return "\(accountLabel(account)) cannot resume this one: its history folder does not hold the conversation. Share conversation history with Main first."
        }
        return nil
    }

    func folderExists(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: resolvedPath(path), isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Resume in an account: opens Terminal in the conversation's folder with the account's command.
    func resume(_ session: WorkSession, in account: String) {
        if let reason = resumeBlockedReason(session, in: account) {
            notify(reason)
            return
        }
        guard let line = resumeLine(for: session, in: account) else { return }
        openInTerminal(command: runResumeLine(for: session, in: account), directory: folder(of: session), named: line)
    }

    /// The resume line as it runs: with the full command when the shell does not know the account's short one.
    private func runResumeLine(for session: WorkSession, in account: String) -> String {
        "\(shellCommand(for: account)) --resume \(session.cliId)"
    }

    /// The line to copy for Terminal, with the folder the conversation belongs to.
    func copyResumeCommand(_ session: WorkSession) {
        guard resumeLine(for: session) != nil else {
            notify("There is no Terminal command that resumes this conversation.")
            return
        }
        var line = runResumeLine(for: session, in: session.account)
        if let folder = folder(of: session) { line = "cd \(TerminalLauncher.quote(resolvedPath(folder))) && { \(line); }" }
        copyToPasteboard(line)
        notify("Copied the command that resumes it in \(accountLabel(session.account))")
    }

    /// The lines of the Resume menu: the accounts that hold the conversation, those that do not, and the command.
    func resumeMenuEntries(for session: WorkSession) -> [PopMenuEntry] {
        var entries: [PopMenuEntry] = []
        if desktopLinksAvailable {
            // The desktop app picks a conversation up from the history by itself, so every account is listed.
            entries.append(.head("Resume in the desktop app"))
            for account in accounts {
                var entry = PopMenuEntry(kind: .item, title: account.label, avatar: account.id)
                if desktopBlockedReason(session, in: account.id) != nil { entry.note = "cannot resume" }
                else if summary(id: account.id)?.isOpen == true { entry.note = "open" }
                entry.action = { [weak self] in self?.resumeInDesktop(session, in: account.id) }
                entries.append(entry)
            }
            entries.append(.rule)
        }
        entries.append(.head("Resume in Terminal"))
        for id in session.holders where !command(for: id).isEmpty {
            var entry = PopMenuEntry(kind: .item, title: accountLabel(id), avatar: id)
            if resumeBlockedReason(session, in: id) != nil { entry.note = "cannot resume" }
            else if summary(id: id)?.isOpen == true { entry.note = "open" }
            entry.action = { [weak self] in self?.resume(session, in: id) }
            entries.append(entry)
        }
        let missing = accounts.filter { !session.holders.contains($0.id) && !command(for: $0.id).isEmpty && canBringIn(session, into: $0.id) }
        if !missing.isEmpty {
            entries.append(.rule)
            entries.append(.head("Not there yet"))
            for account in missing {
                // Bringing in copies the app's record; `--resume` also needs the account to see the history.
                let resumes = accountHoldsTranscript(cliId: session.cliId, account: account, home: dependencies.context.home)
                var entry = PopMenuEntry(kind: .item, title: resumes ? "Bring into \(account.label) and resume" : "Bring into \(account.label)", avatar: account.id)
                entry.action = { [weak self] in
                    if resumes { self?.bringInAndResume(session, in: account.id) }
                    else { self?.performBringIn([session.id], into: account.id) }
                }
                entries.append(entry)
            }
        }
        entries.append(.rule)
        if resumeLine(for: session) != nil {
            var copy = PopMenuEntry(kind: .item, title: "Copy command for \(command(for: session.account))", symbol: "terminal")
            copy.action = { [weak self] in self?.copyResumeCommand(session) }
            entries.append(copy)
        }
        return entries
    }

    /// The lines of the New session menu: one per account, with its command.
    func newSessionEntries() -> [PopMenuEntry] {
        var entries: [PopMenuEntry] = []
        if desktopLinksAvailable {
            entries.append(.head("New session in the desktop app"))
            for account in accounts {
                var entry = PopMenuEntry(kind: .item, title: account.label, avatar: account.id)
                if desktopBlockedReason(in: account.id) != nil { entry.note = "cannot open" }
                entry.action = { [weak self] in self?.newDesktopSession(in: account.id) }
                entries.append(entry)
            }
            entries.append(.rule)
        }
        entries.append(.head(desktopLinksAvailable ? "New session in Terminal" : "Start a session as"))
        for account in accounts where !command(for: account.id).isEmpty {
            let command = command(for: account.id)
            var entry = PopMenuEntry(kind: .item, title: account.label, avatar: account.id, trailing: command)
            entry.action = { [weak self] in
                guard let self else { return }
                self.openInTerminal(command: self.shellCommand(for: account.id), named: command)
            }
            entries.append(entry)
        }
        return entries
    }

    // MARK: Bring in

    /// Copies the conversation into the account, then resumes it there once it has arrived.
    func bringInAndResume(_ session: WorkSession, in account: String) {
        Task {
            await sessionFiles.bringIn([session.id], into: account)
            if let now = workspace.sessions.session(id: session.id), now.holders.contains(account) { resumePreferred(now, in: account) }
        }
    }

    /// Brings conversations into an account, when at least one of them is missing there or older.
    func performBringIn(_ ids: Set<String>, into account: String) {
        let store = workspace.sessions
        let needed = ids.contains { id in store.session(id: id).map { !$0.holders.contains(account) || $0.isStale(in: account) } ?? false }
        guard needed else { return }
        Task { await sessionFiles.bringIn(ids, into: account) }
    }

    // MARK: Transcript

    /// The read only transcript of a conversation. With `find`, those words are marked and it opens at `line`.
    func presentTranscript(_ session: WorkSession, find: String = "", line: Int? = nil) {
        present { TranscriptSheet(model: self, session: session, find: find, line: line) }
    }
}

// MARK: Transcript sheet

private struct TranscriptSheet: View {
    let model: AppModel
    let session: WorkSession
    var find = ""
    var line: Int?

    @State private var loaded: [TranscriptMessage]?

    private var messages: [TranscriptMessage] { loaded ?? [] }

    private var target: Int? {
        line.flatMap { wanted in messages.first { $0.line == wanted && $0.speaker != .tools }?.id }
    }

    var body: some View {
        SheetFrame(
            symbol: "text.bubble",
            title: session.title,
            sub: "\(session.project.isEmpty ? "No project" : session.project)  ·  \(model.accountLabel(session.account))  ·  \(Words.ago(minutes: session.minutesAgo)). Read only.",
            scrollTo: target.map { AnyHashable($0) }
        ) {
            VStack(spacing: 0) {
                if loaded == nil {
                    Text("Reading the conversation").font(.system(size: 13.5)).foregroundStyle(Tone.faint).padding(.vertical, 20)
                } else if messages.isEmpty {
                    Text("The transcript of this conversation is not on this Mac.").font(.system(size: 13.5)).foregroundStyle(Tone.faint).padding(.vertical, 20)
                }
                ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                    if index > 0 { Rectangle().fill(Tone.line).frame(height: 1) }
                    messageView(message).id(message.id)
                }
            }
            .task {
                loaded = await model.sessionFiles.transcript(of: session, around: line)
            }
        } footer: {
            Text(session.hasTranscript ? "\(session.messages) messages, \(Words.tokens(k: session.tokensK)) tokens" : "")
                .font(.system(size: 12.5)).foregroundStyle(Tone.faint)
            Spacer(minLength: 8)
            Button("Close") { model.dismissCustom() }
                .buttonStyle(.capsuleSmall)
                .keyboardShortcut(.cancelAction)
            Button("Resume") {
                model.dismissCustom()
                model.resumePreferred(session, in: session.account)
            }
            .buttonStyle(.keySmall)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func messageView(_ message: TranscriptMessage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(message.speaker == .you ? "YOU" : "CLAUDE").tracking(0.5)
                if message.speaker == .tools { Symbol("wrench", size: 11) }
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Tone.faint)
            body(of: message)
                .font(.system(size: 14))
                .foregroundStyle(message.quiet ? Tone.soft : Tone.text)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
    }

    private func body(of message: TranscriptMessage) -> Text {
        var text = AttributedString()
        for piece in message.pieces {
            var part = AttributedString(piece.text)
            if piece.mono { part.font = .system(size: 13, design: .monospaced) }
            text.append(part)
        }
        TalkText.mark(&text, find)
        return Text(text)
    }
}
