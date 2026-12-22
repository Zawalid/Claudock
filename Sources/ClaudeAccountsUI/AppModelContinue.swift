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
        var shortTitle: String {
            session.title.count > 44 ? String(session.title.prefix(43)) + "..." : session.title
        }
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
}
