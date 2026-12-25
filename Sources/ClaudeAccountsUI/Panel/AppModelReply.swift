import Foundation
import ClaudeAccountsCore

/// Replying to a session from the panel: which rows take it, the send itself, and why one did not go.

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
        guard case .desktop(let pid) = session.host, let id = session.accountId, let copy = account(id: id),
              let link = ClaudeLink.resume(session.id)
        else { return .failed(ReplyRefusal.gone.sentence) }
        let records = await Self.replyRecords(of: session.id, in: copy, home: dependencies.context.home)
        guard !records.isEmpty else {
            return .failed("\(Brand.productName) cannot tell which window shows this session yet. Reply in Claude.")
        }
        guard let running = await Self.desktopProcesses(of: copy, lister: dependencies.context.lister), running.own.contains(pid)
        else { return .failed("What is open could not be read, so nothing was sent.") }

        let file = await live.transcriptFile(of: session.id)
        let offset = file.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0
        let busy = session.state.isRunning
        let window = dependencies.claudeWindow
        let front = window.front()
        let note = OpenNote()
        let alone = running.all == 1
        let door = ReplyDoor(
            look: { await window.look(pid, records) },
            open: { [weak self] in
                let problem = await self?.hand(link, to: pid, alone: alone, label: copy.label)
                await MainActor.run {
                    note.opened = true
                    note.problem = problem
                }
            },
            write: { await window.write($0, pid, records) },
            press: { await window.press(pid, records) },
            check: { [weak self] in
                guard let self else { return .gone }
                return await replyStop(session.id)
            },
            arrived: { file.map { replyArrived(in: $0, since: offset, text: text, busy: busy) } ?? false },
            pause: dependencies.sleep
        )
        let outcome = await deliverReply(text, through: door)
        // Opening a session can bring Claude forward. The app that was in front goes back there.
        if note.opened, let front, front != pid, window.front() == pid { window.bringForward(front) }
        switch outcome {
        case .sent: return .sent
        case .unconfirmed: return .unconfirmed
        case .refused(.notShown): return .failed(note.problem ?? ReplyRefusal.notShown.sentence)
        case .refused(let why): return .failed(why.sentence)
        }
    }

    /// Why the session cannot take a message now, read again from what is running.
    private func replyStop(_ id: String) async -> ReplyRefusal? {
        await live.read()
        guard let now = live.sessions.first(where: { $0.id == id }) else { return .gone }
        return now.state.needsYou ? .asking : nil
    }

    @concurrent
    private nonisolated static func replyRecords(of cliId: String, in copy: AccountCopy, home: URL) async -> Set<String> {
        desktopRecordIds(of: cliId, account: copy, home: home)
    }
}
