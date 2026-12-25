import AppKit
import ClaudeAccountsCore

/// What the panel can do with a session.
enum PanelAction: Hashable, Sendable {
    /// Go where it is, or carry an old one on the way Settings says.
    case open
    /// The other way: Terminal for a session in the Claude app, the Claude app for one in a terminal.
    case other
    case transcript, pin, continueElsewhere, newSession, copy
}

struct PanelActionItem: Identifiable, Equatable {
    var action: PanelAction
    var label: String
    var symbol: String
    var keys: [String]
    /// Why it cannot be done now, or nil.
    var blocked: String?
    var id: PanelAction { action }
}

extension AppModel {
    /// The conversations that are not running, newest first.
    func panelEarlier(running: Set<String>) -> [PanelSession] {
        let now = now()
        return workspace.sessions.sessions
            .filter { !$0.cliId.isEmpty && !running.contains($0.cliId) }
            .sorted { $0.minutesAgo < $1.minutesAgo }
            .map { session in
                PanelSession(
                    id: session.cliId, title: session.title,
                    project: session.cwd.isEmpty ? (session.project.isEmpty ? "No project" : session.project) : PanelText.project(session.cwd),
                    folder: session.cwd, branch: session.branch, accountId: session.account, state: .closed,
                    since: now.addingTimeInterval(-Double(session.minutesAgo) * 60), line: PanelText.plain(session.prompt), host: nil,
                    pinned: session.pinned
                )
            }
    }

    /// The conversation the list has for a row, or one made from the row for a conversation too new to be listed.
    func panelWorkSession(_ session: PanelSession) -> WorkSession {
        if let listed = workspace.sessions.sessions.first(where: { $0.cliId == session.id }) { return listed }
        let account = session.accountId ?? panelMainId
        return WorkSession(
            id: session.id, title: session.title, project: session.project, account: account,
            minutesAgo: max(0, Int(now().timeIntervalSince(session.since) / 60)), minutes: 0, messages: 0, tokensK: 0, files: 0,
            commits: 0, model: "", branch: session.branch, prompt: "", changed: [], holders: [account], newerIn: nil, newerBy: nil,
            pinned: false, cliId: session.id, cwd: session.folder, bringable: false, hasTranscript: false
        )
    }

    /// The account a new session starts in: the one the list is kept to, else the one with most of its limit left.
    func panelNewAccount(filtered: String?) -> String {
        if let filtered { return filtered }
        let room = Dictionary(planCards.map { ($0.id, $0.room ?? -1) }, uniquingKeysWith: { first, _ in first })
        let able = accounts.filter { newSessionBlockedReason($0.id) == nil }
        return able.max { (room[$0.id] ?? -1) < (room[$1.id] ?? -1) }?.id ?? panelMainId
    }

    /// Starts a session with `task` as its first words, in the Claude app or Terminal as Settings says.
    func startTask(_ task: String, folder: String?, account: String) {
        guard opensSessionsInTerminal else {
            newDesktopSession(in: account, folder: folder, prompt: task)
            return
        }
        let command = shellCommand(for: account)
        guard !command.isEmpty else {
            notify("That account has no Terminal command, so nothing was opened.")
            return
        }
        openInTerminal(
            command: task.isEmpty ? command : "\(command) -- \(TerminalLauncher.quoteLine(task))",
            directory: folder, named: self.command(for: account)
        )
    }

    private var panelMainId: String { (accounts.first(where: \.isDefault) ?? accounts.first)?.id ?? "" }

    /// The account a conversation could go on in: the one with the most left that can take it.
    func continueTarget(_ work: WorkSession, from: String?) -> (id: String, bringsIn: Bool)? {
        let others = planCards
            .filter { $0.id != from && $0.room != 0 && !command(for: $0.id).isEmpty }
            .sorted { ($0.room ?? -1) > ($1.room ?? -1) }
        for card in others {
            if resumeBlockedReason(work, in: card.id) == nil { return (card.id, false) }
            if canBringIn(work, into: card.id),
               accountHoldsTranscript(cliId: work.cliId, account: card.account, home: dependencies.context.home) {
                return (card.id, true)
            }
        }
        return nil
    }

    func panelItems(for session: PanelSession) -> [PanelActionItem] {
        let work = panelWorkSession(session)
        let account = session.accountId ?? panelMainId
        let busy = session.state.needsYou || session.state.isRunning
        var items: [PanelActionItem] = []

        func claude(_ action: PanelAction, _ keys: [String], _ blocked: String?) -> PanelActionItem {
            PanelActionItem(action: action, label: "Open in Claude", symbol: "arrow.up.forward.app", keys: keys, blocked: blocked)
        }
        func terminal(_ action: PanelAction, _ keys: [String], _ blocked: String?) -> PanelActionItem {
            PanelActionItem(action: action, label: "Open in Terminal", symbol: "terminal", keys: keys, blocked: blocked)
        }

        switch session.host {
        case .desktop:
            items.append(claude(.open, ["↵"], nil))
            // A second Claude Code on a conversation that is working would write over the first.
            items.append(terminal(.other, ["⌘", "↵"], busy
                ? "It is busy in the Claude app. Open it in Terminal once it is done."
                : resumeBlockedReason(work, in: account)))
        case .terminal(let pid, _):
            let found = pid != nil || PanelText.terminalBundle(session.terminalProgram) != nil
            items.append(PanelActionItem(
                action: .open, label: "Show in \(PanelText.terminalName(session.terminalProgram))", symbol: "terminal", keys: ["↵"],
                blocked: found ? nil : "Its terminal window cannot be found from here."
            ))
            items.append(claude(.other, ["⌘", "↵"], busy
                ? "It is busy in the terminal. Open it in Claude once it is done."
                : desktopBlockedReason(work, in: account)))
        case nil:
            let inApp = claude(.open, ["↵"], desktopBlockedReason(work, in: account))
            let inTerminal = terminal(.open, ["↵"], resumeBlockedReason(work, in: account))
            if opensSessionsInTerminal {
                items.append(inTerminal)
                items.append(claude(.other, ["⌘", "↵"], inApp.blocked))
            } else {
                items.append(inApp)
                items.append(terminal(.other, ["⌘", "↵"], inTerminal.blocked))
            }
        }

        items.append(PanelActionItem(action: .transcript, label: "Read the transcript", symbol: "doc.text", keys: ["⌘", "Y"]))
        let listed = workspace.sessions.sessions.first { $0.cliId == session.id }
        items.append(PanelActionItem(
            action: .pin, label: listed?.pinned == true ? "Unpin" : "Pin to top",
            symbol: listed?.pinned == true ? "pin.slash" : "pin", keys: ["⌘", "⇧", "P"],
            blocked: listed == nil ? "It is not in your conversation list yet." : nil
        ))

        if accounts.count > 1 {
            let target = continueTarget(work, from: session.accountId)
            items.append(PanelActionItem(
                action: .continueElsewhere,
                label: target.map { "Continue in \(accountLabel($0.id))" } ?? "Continue elsewhere",
                symbol: "arrow.right.circle", keys: ["⌘", "⇧", "↵"],
                blocked: busy ? "It is busy now. Continue it in another account once it is done."
                    : target == nil ? "No other account can take this one right now." : nil
            ))
        }

        items.append(PanelActionItem(action: .newSession, label: "New session", symbol: "plus", keys: ["⌘", "N"]))
        items.append(PanelActionItem(
            action: .copy, label: "Copy resume command", symbol: "doc.on.doc", keys: ["⌘", "⇧", "C"],
            blocked: resumeLine(for: work, in: account) == nil ? "There is no Terminal command that resumes this conversation." : nil
        ))
        return items
    }

    func panelPerform(_ action: PanelAction, on session: PanelSession) {
        let work = panelWorkSession(session)
        let account = session.accountId ?? panelMainId
        switch action {
        case .open:
            switch session.host {
            case .desktop(let pid):
                // The app that runs it moves to it. A copy that cannot be told apart is only brought forward.
                if let id = session.accountId, let link = ClaudeLink.resume(session.id) {
                    openInDesktop(link, account: id)
                } else {
                    dependencies.desktop.activate(pid)
                }
            case .terminal(let pid, _):
                if let pid {
                    dependencies.desktop.activate(pid)
                } else if let bundle = PanelText.terminalBundle(session.terminalProgram),
                          let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
                    dependencies.openApplication(url)
                }
            case nil:
                resumePreferred(work, in: account)
            }
        case .other:
            switch session.host {
            case .desktop: resume(work, in: account)
            case .terminal: resumeInDesktop(work, in: account)
            case nil: if opensSessionsInTerminal { resumeInDesktop(work, in: account) } else { resume(work, in: account) }
            }
        case .transcript:
            MainWindow.open()
            // A conversation too new for the list has no row to show, only its transcript.
            if workspace.sessions.session(id: work.id) != nil { openSession(work.id) } else { selection = .sessions }
            presentTranscript(work)
        case .pin:
            if let listed = workspace.sessions.sessions.first(where: { $0.cliId == session.id }) {
                workspace.sessions.togglePin(listed.id)
            }
        case .continueElsewhere:
            guard let target = continueTarget(work, from: session.accountId) else { return }
            if target.bringsIn {
                bringInAndResume(work, in: target.id)
            } else {
                resumePreferred(work, in: target.id)
            }
        // The panel asks what, where and as whom first.
        case .newSession:
            break
        case .copy:
            var listed = work
            listed.account = account
            copyResumeCommand(listed)
        }
    }

    /// What the panel needs beyond what is running: the accounts, their limits and the older conversations.
    func refreshForPanel() async {
        if loadState == .loading { await refresh() } else { await refreshRunning() }
        async let usage: Void = usageFiles.reload(maxAge: 60)
        async let conversations: Void = sessionFiles.reload(maxAge: 30)
        _ = await (usage, conversations)
    }
}

extension AppModel {
    /// Sets up the shortcut and the count of waiting sessions. The app calls this once, at launch.
    public func startSessionPanel() {
        guard sessionPanel == nil else { return }
        let controller = SessionPanelController(app: self)
        sessionPanel = controller
        controller.start()
    }

    public func showSessionPanel() {
        startSessionPanel()
        sessionPanel?.show()
    }
}
