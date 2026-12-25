import Foundation
import ClaudeAccountsCore

/// Replying to a session and answering its question from the panel: which rows take it, the send itself, and why one
/// did not go.

enum ReplyReport: Equatable, Sendable {
    case sent, unconfirmed
    case failed(String)
}

extension ReplyRefusal {
    var sentence: String {
        switch self {
        case .empty: return "Write a message first."
        case .asking: return "It is asking you something now. Answer it in Claude."
        case .gone: return "That session is not running any more, so nothing was sent."
        case .unreadable: return "Claude's window could not be read, so nothing was sent."
        case .notShown: return "Claude did not show this session, so nothing was sent."
        case .noBox: return "Claude's message box was not found, so nothing was sent."
        case .sideBySide: return "Claude has two sessions side by side. Close one, then send again."
        case .draft: return "Claude already has words in that box. Send or clear them there first."
        case .notTaken: return "Claude's box does not hold your message as you wrote it, so nothing was sent. Look there."
        case .movedAway: return "Claude moved on before it could be sent. Your words may still be in that session's box."
        case .noSend: return "Claude's Send button was not found, so nothing was sent."
        case .notSent: return "Claude did not take it, so nothing was sent."
        }
    }
}

extension AnswerRefusal {
    var sentence: String {
        switch self {
        case .changed: return "It is asking something else now, so nothing was answered."
        case .gone: return "That session is not running any more, so nothing was answered."
        case .unreadable: return "Claude's window could not be read, so nothing was answered."
        case .notShown: return "Claude did not show this session, so nothing was answered."
        case .noCard: return "Claude's question was not found on screen, so nothing was answered."
        case .sideBySide: return "Claude shows two questions side by side. Answer in Claude."
        case .different: return "Claude's choices are not the ones shown here. Answer in Claude."
        case .begun: return "Something is already chosen or written in Claude. Finish it there."
        case .notSent: return "Claude did not take it, so nothing was answered."
        case .chosenNotSent: return "Your choice is marked in Claude but was not sent. Finish it there."
        }
    }
}

/// How the window of one session is reached: the copy that runs it and the ids that copy shows it under.
private struct ClaudeDoor {
    var pid: Int32
    var records: Set<String>
    var link: URL
    var label: String
    var alone: Bool
}

private struct DoorProblem: Error {
    var sentence: String
}

/// Whether the session had to be opened, and what that had to say, kept for the reason shown when it never appears.
@MainActor
private final class OpenNote {
    var opened = false
    var problem: String?
}

extension AppModel {
    /// The panel offers a box for a session in the Claude app that is not asking anything.
    func takesReply(_ session: PanelSession) -> Bool {
        guard case .desktop = session.host, session.accountId != nil else { return false }
        return !session.state.needsYou && session.state != .closed
    }

    /// Sends `text` into `session` through the copy of the app that runs it.
    func sendReply(_ text: String, to session: PanelSession) async -> ReplyReport {
        let way: ClaudeDoor
        switch await claudeDoor(for: session, gone: ReplyRefusal.gone.sentence, undone: "nothing was sent", instead: "Reply in Claude.") {
        case .success(let found): way = found
        case .failure(let problem): return .failed(problem.sentence)
        }
        let file = await live.transcriptFile(of: session.id)
        let offset = file.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0
        let busy = session.state.isRunning
        let window = dependencies.claudeWindow
        let front = window.front()
        let note = OpenNote()
        let door = ReplyDoor(
            look: { await window.look(way.pid, way.records) },
            open: opening(way, note),
            write: { await window.write($0, way.pid, way.records) },
            press: { await window.press(way.pid, way.records) },
            check: { [weak self] in
                guard let self else { return .gone }
                return await replyStop(session.id)
            },
            arrived: { file.map { replyArrived(in: $0, since: offset, text: text, busy: busy) } ?? false },
            pause: dependencies.sleep
        )
        let outcome = await deliverReply(text, through: door)
        giveBack(front, from: way.pid, note)
        switch outcome {
        case .sent: return .sent
        case .unconfirmed: return .unconfirmed
        case .refused(.notShown): return .failed(note.problem ?? ReplyRefusal.notShown.sentence)
        case .refused(let why): return .failed(why.sentence)
        }
    }

    /// The panel presses a choice for a session in the Claude app whose question takes one.
    func takesAnswer(_ session: PanelSession) -> Bool {
        guard case .desktop = session.host, session.accountId != nil else { return false }
        return session.state == .question && !session.askId.isEmpty
    }

    /// Presses choice `index` of the question `session` is asking, in the copy of the app that runs it.
    func sendAnswer(_ index: Int, to session: PanelSession) async -> ReplyReport {
        let way: ClaudeDoor
        switch await claudeDoor(for: session, gone: AnswerRefusal.gone.sentence, undone: "nothing was answered", instead: "Answer in Claude.") {
        case .success(let found): way = found
        case .failure(let problem): return .failed(problem.sentence)
        }
        let window = dependencies.claudeWindow
        let front = window.front()
        let note = OpenNote()
        let labels = session.options
        let door = AnswerDoor(
            look: { await window.question(way.pid, way.records) },
            open: opening(way, note),
            press: { await window.choose($0, labels, way.pid, way.records) },
            check: { [weak self] in
                guard let self else { return .gone }
                return await answerStop(session)
            },
            answered: { [weak self] in await self?.hasAnswered(session) ?? false },
            pause: dependencies.sleep
        )
        let outcome = await deliverAnswer(index, of: labels, through: door)
        giveBack(front, from: way.pid, note)
        switch outcome {
        case .answered: return .sent
        case .unconfirmed: return .unconfirmed
        case .refused(.notShown): return .failed(note.problem ?? AnswerRefusal.notShown.sentence)
        case .refused(let why): return .failed(why.sentence)
        }
    }

    private func claudeDoor(
        for session: PanelSession, gone: String, undone: String, instead: String
    ) async -> Result<ClaudeDoor, DoorProblem> {
        guard case .desktop(let pid) = session.host, let id = session.accountId, let copy = account(id: id),
              let link = ClaudeLink.resume(session.id)
        else { return .failure(DoorProblem(sentence: gone)) }
        let records = await Self.replyRecords(of: session.id, in: copy, home: dependencies.context.home)
        guard !records.isEmpty else {
            return .failure(DoorProblem(sentence: "\(Brand.productName) cannot tell which window shows this session yet. \(instead)"))
        }
        guard let running = await Self.desktopProcesses(of: copy, lister: dependencies.context.lister), running.own.contains(pid)
        else { return .failure(DoorProblem(sentence: "What is open could not be read, so \(undone).")) }
        return .success(ClaudeDoor(pid: pid, records: records, link: link, label: copy.label, alone: running.all == 1))
    }

    private func opening(_ way: ClaudeDoor, _ note: OpenNote) -> @Sendable () async -> Void {
        { [weak self] in
            let problem = await self?.hand(way.link, to: way.pid, alone: way.alone, label: way.label)
            await MainActor.run {
                note.opened = true
                note.problem = problem
            }
        }
    }

    /// Opening a session can bring Claude forward. The app that was in front goes back there.
    private func giveBack(_ front: Int32?, from pid: Int32, _ note: OpenNote) {
        let window = dependencies.claudeWindow
        if note.opened, let front, front != pid, window.front() == pid { window.bringForward(front) }
    }

    /// Why the session cannot take a message now, read again from what is running.
    private func replyStop(_ id: String) async -> ReplyRefusal? {
        await live.read()
        guard let now = live.sessions.first(where: { $0.id == id }) else { return .gone }
        return now.state.needsYou ? .asking : nil
    }

    /// Why the question can no longer be answered, read again from what is running.
    private func answerStop(_ session: PanelSession) async -> AnswerRefusal? {
        await live.read()
        guard let now = live.sessions.first(where: { $0.id == session.id }) else { return .gone }
        return now.state == .question && now.askId == session.askId && now.options == session.options ? nil : .changed
    }

    private func hasAnswered(_ session: PanelSession) async -> Bool {
        await live.read()
        guard let now = live.sessions.first(where: { $0.id == session.id }) else { return false }
        return now.askId != session.askId
    }

    @concurrent
    private nonisolated static func replyRecords(of cliId: String, in copy: AccountCopy, home: URL) async -> Set<String> {
        desktopRecordIds(of: cliId, account: copy, home: home)
    }
}
