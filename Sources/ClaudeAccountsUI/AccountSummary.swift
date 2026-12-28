import Foundation
import ClaudeAccountsCore

/// What an account looks like to the person using the window, in the words the interface uses. Built from the
/// account list, the status and the guard report; holds no engine logic.
public struct AccountSummary: Equatable, Sendable {
    public var id: String
    public var label: String
    public var badge: String
    public var color: AccountColor
    public var isMain: Bool
    /// The terminal command that runs Claude Code in this account: `claude` for the main account, `claude2` and so on,
    /// or nil when the account has no command line folder (plain `claude` would use the main account, not this one).
    public var command: String?
    /// The first status pass has run.
    public var isChecked: Bool
    /// Claude desktop runs with this account (also true when the process list could not be read).
    public var isOpen: Bool
    public var openUnverified: Bool
    /// The guard report's reasons nothing is written into this account. Empty when it is recognised.
    public var problems: [String]
    /// The account has signed in at least once.
    public var isSignedIn: Bool
    public var waiting: [WaitingConversation]
    public var conversationCount: Int
    public var lastChange: Date?

    public var needsAttention: Bool { !problems.isEmpty }
    /// Why nothing can be brought in just now, or nil. Said next to the button, not only on hover.
    public var bringInReason: String? {
        isOpen ? "Quit \(label) first." : needsAttention ? "\(label) needs attention first." : nil
    }
    public var waitingCount: Int { waiting.count }
    public var waitingNew: Int { waiting.filter { !$0.isContinued }.count }
    public var waitingContinued: Int { waiting.filter(\.isContinued).count }

    /// "Open", "Closed", "Needs attention", "Not signed in yet": the state without the count.
    public var stateWord: String {
        if !isChecked { return "Checking" }
        if needsAttention { return "Needs attention" }
        if !isSignedIn { return "Not signed in yet" }
        if isOpen { return openUnverified ? "Open, not verified" : "Open" }
        return "Closed"
    }

    /// What the account is doing now, as a sentence.
    public var stateSentence: String {
        if !isChecked { return "Checking." }
        if needsAttention { return "Needs attention." }
        if !isSignedIn { return "Not signed in yet." }
        if isOpen { return openUnverified ? "Open, not verified." : "Open now." }
        return "Closed."
    }

    /// The state with the count: "Closed, 12 waiting", "Open", "Closed, up to date".
    public var stateText: String {
        guard isChecked, !needsAttention, isSignedIn else { return stateWord }
        if isOpen { return waitingCount > 0 ? "\(stateWord), \(waitingCount) waiting" : stateWord }
        return waitingCount > 0 ? "Closed, \(waitingCount) waiting" : "Closed, up to date"
    }

    /// One line under the state: what happens next.
    public var lineText: String {
        if !isChecked { return "Reading the account" }
        if needsAttention { return "Opens, but nothing is brought in" }
        if !isSignedIn { return "Open it once and sign in" }
        if isOpen { return waitingCount > 0 ? "Quit and reopen to get \(Self.conversations(waitingCount))" : "Nothing waiting" }
        return waitingCount > 0
            ? "\(Self.conversations(waitingCount)) \(waitingCount == 1 ? "comes" : "come") in when you open it" : "Everything is in"
    }

    /// "12 conversations", "1 conversation".
    public static func conversations(_ count: Int) -> String {
        count == 1 ? "1 conversation" : "\(count) conversations"
    }
}

extension AppModel {
    /// The summary of one account, or nil when it is not in the list.
    public func summary(id: String) -> AccountSummary? {
        account(id: id).map(summary(for:))
    }

    public func summary(for account: AccountCopy) -> AccountSummary {
        let status = status[account.id]
        let report = reports[account.id]
        return AccountSummary(
            id: account.id,
            label: account.label,
            badge: account.badge,
            color: AccountColor.resolve(for: account),
            isMain: account.isDefault,
            command: account.isDefault ? "claude" : aliasName(for: account),
            isChecked: status != nil && report != nil,
            isOpen: status?.desktopRunning ?? false,
            openUnverified: status?.runningUnverified ?? false,
            problems: report?.problems ?? [],
            isSignedIn: report?.hasIdentity ?? true,
            waiting: status?.waiting ?? [],
            conversationCount: report?.sessionCount ?? 0,
            lastChange: status?.lastSync
        )
    }

    /// Every account, in list order.
    public var summaries: [AccountSummary] { accounts.map(summary(for:)) }

    /// The main account, if the list has one.
    public var mainAccount: AccountCopy? { accounts.first(where: \.isDefault) }

}
