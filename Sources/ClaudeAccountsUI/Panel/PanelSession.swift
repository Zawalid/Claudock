import Foundation
import ClaudeAccountsCore

// One row of the session panel, and the words it is written with. Pure: the same input gives the same row.

enum PanelState: Equatable, Sendable {
    case permission, question, working, background, finished, idle, closed

    var needsYou: Bool { self == .permission || self == .question }
    var isRunning: Bool { self == .working || self == .background }

    var group: PanelGroup {
        switch self {
        case .permission, .question: return .needsYou
        case .working, .background: return .working
        case .finished: return .finished
        case .idle: return .idle
        case .closed: return .earlier
        }
    }
}

enum PanelGroup: Int, CaseIterable, Sendable {
    case needsYou, pinned, working, finished, idle, earlier

    var title: String {
        switch self {
        case .needsYou: return "Needs you"
        case .pinned: return "Pinned"
        case .working: return "Working"
        case .finished: return "Finished"
        case .idle: return "Idle"
        case .earlier: return "Earlier"
        }
    }
}

/// How much a session's context holds.
struct PanelContext: Equatable, Sendable {
    var tokens: Int
    /// Nil when it cannot be told.
    var window: Int?

    var share: Double? { window.map { min(1, Double(tokens) / Double($0)) } }

    var words: String {
        if let window { return "\(max(1, min(100, tokens * 100 / window)))% full" }
        return "\(max(1, tokens / 1000))k tokens"
    }
}

struct PanelSession: Identifiable, Equatable, Sendable {
    /// The Claude Code conversation id, the one `--resume` takes.
    var id: String
    var title: String
    var project: String
    var folder: String
    var branch = ""
    var accountId: String?
    var state: PanelState
    /// Since when it has been this way; for a closed one, when it was last used.
    var since: Date
    /// The words in the accent colour that start the line, such as "Wants to run".
    var lead = ""
    var line = ""
    var command = ""
    var note = ""
    var question = ""
    var options: [String] = []
    /// The call that asks, when one press of a choice answers it; otherwise empty.
    var askId = ""
    var steps: [LiveTranscript.Step] = []
    var said = ""
    /// The last thing you asked, and what has been said since.
    var asked = ""
    var reply = ""
    var context: PanelContext?
    /// Nil when it is not running.
    var host: SessionHost?
    /// The terminal it runs in, by the name it gives itself.
    var terminalProgram: String?
    /// Kept at the top, as on the Sessions page.
    var pinned = false
    /// The files edited since you last asked for something.
    var edited: [String] = []

    /// Where it is listed. One that needs you stays with those, pinned or not.
    var group: PanelGroup { pinned && !state.needsYou ? .pinned : state.group }

    /// The step being worked on, counted from 1.
    var stepNumber: Int? { steps.firstIndex { $0.state == .current }.map { $0 + 1 } }
    /// "3/9" while it runs.
    var progress: String? { state.isRunning ? stepNumber.map { "\($0)/\(steps.count)" } : nil }
    /// How much of its ring is drawn: short of the whole, which would look finished.
    var ring: Double? { state.isRunning ? stepNumber.map { min(0.92, Double($0) / Double(steps.count)) } : nil }

    /// An answer is this recent to count as just finished.
    static let finishedFor: TimeInterval = 3600

    static func make(_ running: RunningSession, transcript: LiveTranscript?, title: String?, now: Date) -> PanelSession {
        let record = running.record
        let transcript = transcript ?? LiveTranscript()
        let live = liveState(status: record.status, waitingFor: record.waitingFor, transcript: transcript, runsShell: running.runsShell)
        let state: PanelState
        switch live {
        case .permission: state = .permission
        case .question: state = .question
        case .working: state = .working
        case .background: state = .background
        case .idle: state = !transcript.said.isEmpty && now.timeIntervalSince(record.since) < finishedFor ? .finished : .idle
        }
        let project = PanelText.project(record.cwd)
        let asked = transcript.prompt.split(whereSeparator: \.isNewline).first.map { String($0.prefix(70)) }
        let desktop = if case .desktop = running.host { true } else { false }
        var session = PanelSession(
            id: record.sessionId,
            // A terminal session's own title (the one /rename sets) is what its window shows; the list only has the
            // first thing asked. In the desktop app the list has the title the app shows.
            title: (desktop ? [title, transcript.title, asked] : [transcript.title, title, asked])
                .compactMap { $0 }.first { !$0.isEmpty } ?? (record.cwd as NSString).lastPathComponent,
            project: project, folder: record.cwd, branch: transcript.branch, accountId: running.accountId, state: state,
            since: record.since, steps: transcript.steps, said: transcript.said, host: running.host,
            terminalProgram: running.terminalProgram
        )
        session.asked = transcript.asked
        session.reply = transcript.reply
        session.edited = transcript.edited
        if transcript.contextTokens > 0 {
            session.context = PanelContext(
                tokens: transcript.contextTokens, window: contextWindow(model: transcript.model, used: transcript.contextTokens)
            )
        }
        // The plan's own calls are bookkeeping, not what it is doing or asking.
        let call = transcript.pending.last { !PanelText.isBookkeeping($0.name) }
        switch state {
        case .permission:
            (session.lead, session.line) = PanelText.permission(call)
            session.command = call?.command ?? ""
            session.note = call?.note ?? ""
        case .question:
            let asked = transcript.pending.last { $0.name == "AskUserQuestion" }
            session.question = asked?.question ?? ""
            session.options = asked?.options ?? []
            session.askId = asked?.oneAnswer == true ? asked?.id ?? "" : ""
            session.lead = session.question.isEmpty ? "Waits" : "Asks"
            session.line = session.question.isEmpty ? "for your answer" : session.question
        case .working:
            session.line = PanelText.activity(call)
            session.command = call?.name == "Bash" ? call?.command ?? "" : ""
        case .background:
            session.line = "Waiting on a command"
            session.command = transcript.background.last ?? ""
        case .finished, .idle, .closed:
            session.line = PanelText.plain(transcript.said)
        }
        return session
    }
}

enum PanelText {
    private static let edits: Set<String> = ["Edit", "MultiEdit", "NotebookEdit"]

    static func isBookkeeping(_ tool: String) -> Bool {
        ["TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet"].contains(tool)
            || tool.hasSuffix("__update_plan") || tool.hasSuffix("__wrap_up")
    }

    private static func file(_ path: String) -> String { (path as NSString).lastPathComponent }

    /// "create issue" for `mcp__github__create_issue`.
    private static func tool(_ name: String) -> String {
        guard name.hasPrefix("mcp__") else { return name }
        return (name.components(separatedBy: "__").last ?? name).replacingOccurrences(of: "_", with: " ")
    }

    static func permission(_ call: LiveTranscript.Call?) -> (lead: String, line: String) {
        guard let call else { return ("Wants", "your permission") }
        if call.name == "Bash" { return ("Wants to run", call.command) }
        if call.name == "ExitPlanMode" { return ("Has a plan", "for you to approve") }
        if edits.contains(call.name) { return ("Wants to edit", file(call.command)) }
        if call.name == "Write" { return ("Wants to write", file(call.command)) }
        if call.name == "Read" { return ("Wants to read", file(call.command)) }
        return ("Wants to use", tool(call.name))
    }

    /// What a working session is doing, from the call it is in.
    static func activity(_ call: LiveTranscript.Call?) -> String {
        guard let call else { return "Thinking" }
        if edits.contains(call.name) { return "Editing \(file(call.command))" }
        switch call.name {
        case "Write": return "Writing \(file(call.command))"
        case "Read": return "Reading \(file(call.command))"
        case "Grep", "Glob": return "Searching the code"
        case "Bash": return call.note.isEmpty ? call.command : call.note
        case "Agent", "Task": return call.note.isEmpty ? "Running a helper" : "Running a helper: \(call.note)"
        case "WebSearch", "WebFetch": return "Looking on the web"
        case "AskUserQuestion": return "Asking you"
        default: return "Using \(tool(call.name))"
        }
    }

    /// The folder a session was started for: the repository's for a worktree inside it.
    static func root(_ folder: String) -> String {
        var path = folder
        if let inside = path.range(of: "/.claude/worktrees/") { path = String(path[..<inside.lowerBound]) }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// The name of the project a folder belongs to: its own name, or the repository's for a worktree inside it.
    static func project(_ folder: String) -> String {
        if folder.contains("/scratch-workspaces/") { return "Scratch" }
        let path = root(folder)
        return path.isEmpty ? "No project" : (path as NSString).lastPathComponent
    }

    /// "now", "4 min", "2 h", "3 d".
    static func age(_ since: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(since) / 60))
        if minutes < 1 { return "now" }
        if minutes < 60 { return "\(minutes) min" }
        return minutes < 1440 ? "\(minutes / 60) h" : "\(minutes / 1440) d"
    }

    /// The terminals that name themselves in `TERM_PROGRAM`.
    private static let terminals: [String: (name: String, bundle: String)] = [
        "Apple_Terminal": ("Terminal", "com.apple.Terminal"),
        "iTerm.app": ("iTerm", "com.googlecode.iterm2"),
        "vscode": ("the editor", "com.microsoft.VSCode"),
        "ghostty": ("Ghostty", "com.mitchellh.ghostty"),
        "WezTerm": ("WezTerm", "com.github.wez.wezterm"),
        "WarpTerminal": ("Warp", "dev.warp.Warp-Stable"),
    ]

    static func terminalName(_ program: String?) -> String { program.flatMap { terminals[$0]?.name } ?? "Terminal" }

    static func terminalBundle(_ program: String?) -> String? { program.flatMap { terminals[$0]?.bundle } }

    /// A few lines for a small card: no empty lines, no heading or quote marks.
    static func excerpt(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") }
            .map { String($0.drop { "#>".contains($0) }).trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
    }

    /// A file as the panel writes it: from the session's folder when it is inside it, else its own name.
    static func fileName(_ path: String, in folder: String) -> String {
        let start = folder.hasSuffix("/") ? folder : folder + "/"
        guard !folder.isEmpty, path.hasPrefix(start) else { return file(path) }
        var inside = String(path.dropFirst(start.count))
        if inside.hasPrefix(".claude/worktrees/") { inside = inside.split(separator: "/").dropFirst(3).joined(separator: "/") }
        return inside
    }

    /// The first line of an answer without its markdown.
    static func plain(_ text: String) -> String {
        var line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        while let first = line.first, "#>-*".contains(first) {
            line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        line = line.replacing(/\[([^\]]*)\]\([^)]*\)/) { String($0.1) }
        line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        return String(line.prefix(200))
    }
}
