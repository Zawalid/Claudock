import Foundation
import ClaudeAccountsCore

/// What the menu bar panel does with an account's Claude app, and what its Skills view lists.
extension AppModel {
    /// The account's own Claude app is running and can be told apart from the others.
    func isClaudeRunning(_ id: String) -> Bool {
        status[id]?.desktopRunning == true && status[id]?.runningUnverified == false
    }

    /// Brings the account's running Claude app forward. Changes nothing.
    func showClaude(_ id: String) async {
        guard let copy = account(id: id), let running = await Self.desktopProcesses(of: copy, lister: dependencies.context.lister),
              let pid = running.own.first
        else {
            await refreshRunning()
            return
        }
        dependencies.desktop.activate(pid)
    }

    /// Asks the account's Claude app to quit, as its own Quit menu does. Nothing is asked of any process when what is
    /// open cannot be read, so another account's app is never quit by mistake.
    func quitClaude(_ id: String) async {
        guard let copy = account(id: id) else { return }
        let lister = dependencies.context.lister
        guard let running = await Self.desktopProcesses(of: copy, lister: lister) else {
            notify("What is open could not be read, so nothing was quit.")
            return
        }
        let taken = running.own.map { dependencies.quitApplication($0) }
        if taken.contains(false) {
            notify("\(copy.label)'s Claude did not take the request to quit.")
        }
        // It closes in its own time, and may first ask about work that is still running.
        for _ in 0..<12 {
            if await Self.desktopProcesses(of: copy, lister: lister)?.own.isEmpty == true { break }
            do { try await dependencies.sleep(.milliseconds(500)) } catch { return }
        }
        await refreshRunning()
    }

    /// Why a new conversation cannot be started from the panel, or nil.
    func newSessionBlockedReason(_ id: String) -> String? {
        if opensSessionsInTerminal { return command(for: id).isEmpty ? "\(accountLabel(id)) has no Terminal command." : nil }
        return desktopBlockedReason(in: id)
    }

    /// A new conversation in the account, in the Claude app or Terminal as Settings says.
    func startSession(in id: String) {
        if opensSessionsInTerminal {
            openInTerminal(command: shellCommand(for: id), named: command(for: id))
        } else {
            newDesktopSession(in: id)
        }
    }

    // MARK: Skills

    /// One skill or plugin in the panel, for one account or for all of them.
    struct MenuBarSwitch: Identifiable, Equatable {
        enum Kind: Equatable { case skill, plugin }

        var kind: Kind
        /// The skill's folder name, or the plugin's id.
        var key: String
        var name: String
        var detail: String
        /// The accounts that have it, and those of them where it is on.
        var accounts: [String]
        var onIn: [String]
        var id: String { "\(kind == .skill ? "skill" : "plugin"):\(key)" }
        var isOn: Bool { !accounts.isEmpty && onIn.count == accounts.count }
    }

    /// The skills or plugins of `ids`, filtered by `query`.
    func menuBarSwitches(_ kind: MenuBarSwitch.Kind, of ids: [String], matching query: String = "") -> [MenuBarSwitch] {
        let all: [MenuBarSwitch]
        switch kind {
        case .skill:
            all = workspace.library.items(.skill).map { item in
                let holders = ids.filter { item.has[$0] != nil }
                return MenuBarSwitch(
                    kind: .skill, key: item.name, name: item.name, detail: item.desc, accounts: holders,
                    onIn: holders.filter { !(pluginFiles.skillsOff[$0]?.contains(item.name) ?? false) }
                )
            }
        case .plugin:
            all = workspace.library.plugins.filter { !$0.market }.map { plugin in
                let holders = ids.filter { plugin.present.contains($0) }
                return MenuBarSwitch(
                    kind: .plugin, key: plugin.id, name: plugin.name, detail: plugin.parts.isEmpty ? plugin.desc : plugin.parts,
                    accounts: holders, onIn: holders.filter { plugin.installedOn.contains($0) }
                )
            }
        }
        let needle = query.trimmingCharacters(in: .whitespaces)
        return all.filter { row in
            !row.accounts.isEmpty && (needle.isEmpty || row.name.localizedCaseInsensitiveContains(needle) || row.detail.localizedCaseInsensitiveContains(needle))
        }
    }

    /// Switches it in every account of the row that is not already that way, one after another.
    func flip(_ row: MenuBarSwitch, on: Bool) async {
        for id in row.accounts {
            // Read again each time: accounts with one settings file change together.
            guard let now = menuBarSwitches(row.kind, of: [id]).first(where: { $0.id == row.id }), now.isOn != on else { continue }
            switch row.kind {
            case .skill:
                await pluginFiles.setSkill(row.key, account: id, on: on)
            case .plugin:
                guard let plugin = workspace.library.plugins.first(where: { $0.id == row.key }) else { return }
                await pluginFiles.setEnabled(plugin, account: id, on: on)
            }
        }
    }

    /// Reads what the Skills view lists. Reads only.
    func refreshMenuBarSkills() async {
        async let library: Void = libraryFiles.reload()
        async let plugins: Void = pluginFiles.reload()
        _ = await (library, plugins)
    }
}

/// The numbers beside the icon, and carrying a conversation on in another account.
extension AppModel {
    struct MenuBarNumbers: Equatable {
        var account: String
        /// Nil when that limit has no number.
        var five: Int?
        var week: Int?
    }

    /// Nil when Settings says none, or nothing is known of the account.
    var menuBarNumbers: MenuBarNumbers? {
        let choice = workspace.settings.menuBarNumbers
        guard choice != "off" else { return nil }
        let cards = planCards.filter { card in card.meters.prefix(2).contains { $0.percent != nil } }
        let picked: PlanCard?
        if account(id: choice) != nil {
            picked = cards.first { $0.id == choice }
        } else {
            let open = cards.filter { status[$0.id]?.desktopRunning == true }
            picked = (open.isEmpty ? cards : open).min { ($0.room ?? 100) < ($1.room ?? 100) }
        }
        return picked.map { MenuBarNumbers(account: $0.account.label, five: $0.meters.first?.percent, week: $0.meters.dropFirst().first?.percent) }
    }

    /// One "Resume in" item of a session's menu.
    struct ResumeChoice: Identifiable, Equatable {
        var id: String
        var title: String
        var possible: Bool
    }

    /// The Claude app of each account, for a session's menu.
    func resumeChoices(_ session: WorkSession) -> [ResumeChoice] {
        accounts.map { account in
            let possible = desktopBlockedReason(session, in: account.id) == nil
            let setup = !possible && legacyImportPending && !isClaudeRunning(account.id)
            return ResumeChoice(id: account.id, title: "Resume in \(account.label)" + (setup ? " (finish setup first)" : ""), possible: possible)
        }
    }

    /// The account whose Terminal command would carry it on, the asked one first. Nil when none can.
    func terminalTarget(_ session: WorkSession, preferred: String?) -> String? {
        ([preferred, session.account].compactMap { $0 } + accounts.map(\.id)).first { resumeBlockedReason(session, in: $0) == nil }
    }

    /// The panel's advice when the account a session would open in is nearly full and another has room.
    struct MenuBarMove: Equatable {
        var session: WorkSession
        var from: String
        var to: String
        var words: String
        /// False while the setup still has to be finished before the other account can be opened.
        var possible: Bool
    }

    /// For the newest session, as pressed on the page of `preferred`.
    func menuBarMove(preferred: String?) -> MenuBarMove? {
        guard let session = menuBarRecent.first else { return nil }
        let from = menuBarTarget(session, preferred: preferred) ?? preferred ?? session.account
        let cards = planCards
        guard let current = cards.first(where: { $0.id == from }), let room = current.room, room <= 10,
              let other = cards.filter({ $0.id != from }).max(by: { ($0.room ?? 0) < ($1.room ?? 0) }),
              let otherRoom = other.room, otherRoom >= 30
        else { return nil }
        let blocked = opensSessionsInTerminal ? resumeBlockedReason(session, in: other.id) : desktopBlockedReason(session, in: other.id)
        // Advice that nothing can act on is left out.
        guard blocked == nil || legacyImportPending else { return nil }
        let five = current.meters.first?.percent ?? 0
        let week = current.meters.dropFirst().first?.percent ?? 0
        let window = week >= five ? "week" : "5 hours"
        return MenuBarMove(
            session: session, from: from, to: other.id,
            words: "\(current.account.label) has \(room)% of its \(window) left. \(other.account.label) has \(otherRoom)%.",
            possible: blocked == nil
        )
    }
}
