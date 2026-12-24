import Foundation
import ClaudeAccountsCore

/// Carrying on elsewhere: when an account is at a limit, its newest conversation can go on in an account that has room.
extension AppModel {
    struct ContinueOffer {
        var session: WorkSession
        var target: AccountCopy
        /// The conversation has to be copied into the target first.
        var bringsIn: Bool

        /// "Continue in Beta".
        var button: String { "Continue in \(target.label)" }
        /// "Fix the cart total when a coupon is applied", cut to fit a sentence.
        var shortTitle: String { AppModel.shortTitle(session.title) }
    }

    nonisolated static func shortTitle(_ title: String) -> String {
        title.count > 44 ? String(title.prefix(43)) + "..." : title
    }

    /// The newest conversation of `id` that an account with room can pick up, or nil when `id` is not at a limit, no other
    /// account has room, or none of them can resume anything of it. Looks at the 12 newest conversations only.
    func continueOffer(from id: String) -> ContinueOffer? {
        let cards = planCards
        guard cards.first(where: { $0.id == id })?.room == 0 else { return nil }
        let now = now()
        let watch = workspace.watch
        let targets = cards
            .filter { $0.id != id && $0.room != 0 && !command(for: $0.id).isEmpty && watch.outNow($0.id, now: now) == nil }
            .sorted { ($0.room ?? -1) > ($1.room ?? -1) }
        let sessions = workspace.sessions.sessions
            .filter { $0.account == id && !$0.cliId.isEmpty }
            .sorted { $0.minutesAgo < $1.minutesAgo }
            .prefix(12)
        for target in targets {
            for session in sessions {
                if resumeBlockedReason(session, in: target.id) == nil {
                    return ContinueOffer(session: session, target: target.account, bringsIn: false)
                }
                if canBringIn(session, into: target.id),
                   accountHoldsTranscript(cliId: session.cliId, account: target.account, home: dependencies.context.home) {
                    return ContinueOffer(session: session, target: target.account, bringsIn: true)
                }
            }
        }
        return nil
    }

    func continueElsewhere(_ offer: ContinueOffer) {
        if offer.bringsIn {
            bringInAndResume(offer.session, in: offer.target.id)
        } else {
            resumePreferred(offer.session, in: offer.target.id)
        }
    }

    // MARK: From a notification

    /// The conversation that was running in `id` and changed last, else its newest one.
    func cutOffConversation(of id: String) -> WorkSession? {
        if let running = live.sessions.filter({ $0.accountId == id }).max(by: { $0.since < $1.since }) {
            return panelWorkSession(running)
        }
        return workspace.sessions.sessions.filter { $0.account == id && !$0.cliId.isEmpty }.min { $0.minutesAgo < $1.minutesAgo }
    }

    /// Adds to "out of usage" the conversation that was cut off and the account it can go on in.
    func addingContinue(to alert: LimitAlert) async -> LimitAlert {
        guard let from = alert.ranOut else { return alert }
        await live.read()
        await sessionFiles.reload(maxAge: 60)
        guard let work = cutOffConversation(of: from) else { return alert }
        var alert = alert
        var carry = LimitCarry(conversation: work.cliId, from: from)
        if let target = continueTarget(work, from: from) {
            let label = accountLabel(target.id)
            carry.to = target.id
            carry.button = "Continue in \(label)"
            let name = live.sessions.first { $0.id == work.cliId }?.title ?? work.title
            alert.body += " Continue “\(Self.shortTitle(name))” in \(label)?"
        }
        alert.carry = carry
        return alert
    }

    /// Takes clicks on those notifications. Call it at launch.
    public func listenForNotifications() {
        dependencies.notifier.listen { [weak self] response in
            Task { @MainActor in await self?.answer(response) }
        }
    }

    /// The button carries the conversation over; the notification itself opens the panel on it.
    func answer(_ response: LimitResponse) async {
        let carry = response.carry
        // The click may be what started the app, so the accounts come first and then what is running in them.
        await refreshForPanel()
        await live.read()
        guard response.pressedButton, let to = carry.to else {
            startSessionPanel()
            sessionPanel?.show(on: carry.conversation)
            return
        }
        let before = toast
        carryOver(carry.conversation, to: to)
        sessionPanel?.speak(since: before)
    }

    /// What was so when the notification was sent may not be now.
    private func carryOver(_ conversation: String, to: String) {
        let running = live.sessions.first { $0.id == conversation }
        if let running, running.state.needsYou || running.state.isRunning {
            notify("It is working again, so it was not continued in \(accountLabel(to)).")
            return
        }
        guard let work = running.map(panelWorkSession) ?? workspace.sessions.sessions.first(where: { $0.cliId == conversation }) else {
            notify("That conversation could not be found any more.")
            return
        }
        let blocked = resumeBlockedReason(work, in: to)
        if blocked == nil {
            resumePreferred(work, in: to)
        } else if canBringIn(work, into: to), let target = account(id: to),
                  accountHoldsTranscript(cliId: work.cliId, account: target, home: dependencies.context.home) {
            bringInAndResume(work, in: to)
        } else if let blocked {
            notify(blocked)
        }
    }
}
