import Foundation
import ClaudeAccountsCore

extension AppModel {
    /// What a page shows about an account beyond the list: only what was read from this Mac, and empty where nothing
    /// says.
    func extra(_ id: String) -> AccountExtra {
        var extra = workspace.accounts[id]
        guard account(id: id) != nil else { return extra }
        if let shared = sharing[id] {
            var shares: Set<ShareKind> = []
            if shared.transcripts == .shared { shares.insert(.history) }
            if shared.claudeMD == .shared { shares.insert(.instructions) }
            if shared.agents == .shared { shares.insert(.agents) }
            if shared.skillsShared > 0 { shares.insert(.skills) }
            extra.shares = shares
            extra.readsMainInstructions = shared.claudeMD == .shared
        }
        extra.minutesSinceUsed = workspace.sessions.sessions.filter { $0.account == id }.map(\.minutesAgo).min()
        return extra
    }

    /// Reads who is signed in and where each account's app is, away from the main thread.
    func loadAccountFacts() async {
        let accounts = accounts
        let home = dependencies.context.home
        let locator = dependencies.launcherLocator
        let claudeApp = dependencies.claudeApp
        let plist = dependencies.context.claudeAppPlist
        let facts = await Self.accountFacts(accounts: accounts, home: home, locator: locator, claudeApp: claudeApp, plist: plist)
        guard workspace.accounts.items != facts else { return }
        workspace.accounts.items = facts
    }

    @concurrent
    private nonisolated static func accountFacts(
        accounts: [AccountCopy], home: URL, locator: LauncherLocator, claudeApp: URL, plist: URL
    ) async -> [String: AccountExtra] {
        let version = plistVersion(plist)
        var result: [String: AccountExtra] = [:]
        for account in accounts {
            let identity = readAccountIdentity(for: account, home: home)
            var extra = AccountExtra(plan: identity.plan, email: identity.email)
            switch locator.status(for: account) {
            case .notApplicable:
                if FileManager.default.fileExists(atPath: claudeApp.path) {
                    extra.appPath = claudeApp.path
                    extra.appVersion = version
                }
            case .available(let url): extra.appPath = url.path
            case .missing, .needsRepair: break
            }
            result[account.id] = extra
        }
        return result
    }

    /// Asks for a folder and starts a Terminal session there, with the account for new projects. A folder shows up on
    /// the Projects page once it has a conversation.
    func startSessionInFolder() async {
        guard let account = workspace.sessions.fallbackAccount ?? mainAccount?.id,
              let folder = await dependencies.chooseFolder("Choose the folder to start a session in", nil)
        else { return }
        openInTerminal(command: shellCommand(for: account), directory: folder.path, named: command(for: account))
    }
}
