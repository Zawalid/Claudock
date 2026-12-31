import Foundation
import ClaudeAccountsCore

/// Turns the change journal (the backup folder of every write) into the entries Activity lists.
enum ActivityReal {
    /// How far back the log reaches.
    static let days = 90
    /// The most changes read at once.
    static let limit = 400

    static func entries(
        journal: [JournalEntry], accounts: [AccountCopy], home: URL, snapshots: [SnapshotRow], name: (String) -> String,
        renames: [RenameRecord] = [], since: Date = .distantPast
    ) -> [ActivityEntry] {
        // A change that failed before it wrote anything leaves an empty backup: there is nothing to show or undo.
        var result = journal.filter { !$0.paths.isEmpty }.map { entry(for: $0, accounts: accounts, home: home, name: name) }
        for snapshot in snapshots where snapshot.createdAt >= since {
            result.append(ActivityEntry(
                id: "snapshot-" + snapshot.stamp, date: snapshot.createdAt, account: nil, what: "Made a backup",
                detail: "\(Words.plural(snapshot.fileCount, "file")), \(ByteCountFormatter.string(fromByteCount: snapshot.totalBytes, countStyle: .file)).",
                kind: .backup, canUndo: false
            ))
        }
        // One that stopped part way is shown however old it is.
        for record in renames where record.state == .running || record.date >= since {
            result.append(entry(for: record))
        }
        return result.sorted { $0.date > $1.date }
    }

    private static func entry(forMany record: RenameRecord, _ batch: [RenameRequest]) -> ActivityEntry {
        var detail = switch record.state {
        case .running: "Stopped part way. Put it back to return everything to where it was."
        case .undone: "Undone."
        case .done: "Their conversations, memory and settings followed the folders."
        }
        detail += "\n" + batch.map { "\(($0.old as NSString).lastPathComponent) to \(($0.new as NSString).abbreviatingWithTildeInPath)" }
            .joined(separator: "\n")
        if let left = record.leftBehind, !left.isEmpty {
            detail += "\nNot moved, because the new place already had one by that name:\n\(left.joined(separator: "\n"))"
        }
        if let git = record.gitProblem { detail += "\nGit could not be told where the folders are now. In Terminal, run:\n\(git)" }
        return ActivityEntry(
            id: "rename-" + record.stamp, date: record.date, account: nil,
            what: "Reconnected \(Words.plural(batch.count, "folder"))", detail: detail, kind: .project,
            canUndo: record.state != .undone, undone: record.state == .undone,
            undoText: "Claude's records go back to the old paths, with any conversation started in these projects since. The folders on disk are not touched.",
            rename: record.stamp, interrupted: record.state == .running
        )
    }

    static func entry(for record: RenameRecord) -> ActivityEntry {
        if let batch = record.batch { return entry(forMany: record, batch) }
        let old = (record.request.old as NSString).lastPathComponent
        let new = (record.request.new as NSString).lastPathComponent
        let reconnect = record.request.kind == .reconnect
        var detail = switch record.state {
        case .running: "Stopped part way. Put it back to return everything to where it was."
        case .undone: "Undone."
        case .done: reconnect ? "Its conversations, memory and settings followed the folder." : "The folder, its conversations, memory and settings."
        }
        // What is left for the person to do is said here, where it stays.
        if let left = record.leftBehind, !left.isEmpty {
            detail += "\nStill holds the old path: \(left.joined(separator: ", "))"
        }
        if let git = record.gitProblem { detail += "\nGit could not be told where the folder is now. In Terminal, run:\n\(git)" }
        let undoText = record.state == .running
            ? "Everything it had changed goes back to the old name. Quit the Claude apps and sessions that use the folder first."
            : reconnect
            ? "What the reconnect moved goes back to the old name, with any conversation started there since. The folder on disk is not touched."
            : "The folder gets the name \(old) back, with everything made under \(new). Quit the Claude apps and sessions that use it first."
        return ActivityEntry(
            id: "rename-" + record.stamp, date: record.date, account: nil,
            what: reconnect ? "Reconnected \(old) to \(new)" : "Renamed \(old) to \(new)", detail: detail, kind: .project,
            canUndo: record.state != .undone, undone: record.state == .undone, undoText: undoText, rename: record.stamp,
            interrupted: record.state == .running
        )
    }

    /// Accounts whose folders hold any of the paths.
    static func owners(of paths: [String], accounts: [AccountCopy], home: URL) -> [AccountCopy] {
        accounts.filter { account in
            let roots = [account.dataDir, account.cliConfigDir].compactMap { $0 }.map { Paths.expandTilde($0, home: home) }
            return paths.contains { path in roots.contains { path == $0 || path.hasPrefix($0 + "/") } }
        }
    }

    static func entry(for item: JournalEntry, accounts: [AccountCopy], home: URL, name: (String) -> String) -> ActivityEntry {
        let paths = item.paths
        let owners = owners(of: paths, accounts: accounts, home: home)
        let who = owners.count == 1 ? owners[0] : nil
        let whoText = who.map { name($0.id) } ?? (owners.isEmpty ? nil : owners.map { name($0.id) }.joined(separator: " and "))
        let (kind, what) = describe(label: item.label, paths: paths, whoText: whoText, undoCopy: item.isUndoCopy)
        var detail = counts(item)
        if item.isUndoCopy { detail += " This is the copy of what the undo replaced, so those versions can be put back. Files the undo moved to the Trash stay there." }
        else if item.undone { detail += " Undone." }
        else if item.refreshed.isEmpty { detail += " Undoing it moves them to the Trash." }
        else { detail += " The old versions are in the backup folder of this change." }
        return ActivityEntry(
            id: item.stamp, date: item.date, account: who?.id, what: what, detail: detail, kind: kind,
            canUndo: !item.undone, undone: item.undone, journal: item.stamp,
            undoText: undoText(for: item, kind: kind, changedSince: changedSince(item))
        )
    }

    /// What undoing this change does, from what its backup holds.
    static func undoText(for item: JournalEntry, kind: ActivityKind, changedSince: Bool) -> String {
        var lines: [String] = []
        switch item.label {
        case "import-legacy": lines.append("The whole import of the old setup is reversed, the account list included.")
        case "install-shim", "install-cli": lines.append("The Terminal tool this set up is taken out again. Your shell file is not touched.")
        case "restore": lines.append("The files that were restored go back to how they were just before the restore.")
        case "plugins": lines.append("The plugin settings go back to how they were before this change.")
        case "retention": lines.append("How long Claude Code keeps conversations goes back to what it was.")
        default:
            if item.isUndoCopy { lines.append("The versions the undo replaced are put back.") }
            else if kind == .bring { lines.append("The conversations brought in are taken out again. Where they came from is not touched.") }
            else { lines.append("The files this change touched go back to how they were.") }
        }
        if !item.added.isEmpty {
            lines.append("\(Words.plural(item.added.count, "file")) it created \(item.added.count == 1 ? "goes" : "go") to the Trash.")
        }
        if !item.refreshed.isEmpty {
            lines.append("\(Words.plural(item.refreshed.count, "file")) it replaced \(item.refreshed.count == 1 ? "comes" : "come") back from the backup, after the current \(item.refreshed.count == 1 ? "version is" : "versions are") copied aside.")
        }
        if changedSince {
            lines.append("Some of these files changed after this, by Claude or by hand. Undoing takes those later edits away too.")
        }
        return lines.joined(separator: " ")
    }

    /// One of the files the change wrote has been written again since.
    private static func changedSince(_ item: JournalEntry) -> Bool {
        item.paths.contains { path in
            guard let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { return false }
            return date > item.date.addingTimeInterval(60)
        }
    }

    private static func counts(_ item: JournalEntry) -> String {
        var parts: [String] = []
        if !item.added.isEmpty { parts.append("Added \(Words.plural(item.added.count, "file"))") }
        if !item.refreshed.isEmpty { parts.append("replaced \(Words.plural(item.refreshed.count, "file"))") }
        guard !parts.isEmpty else { return "Nothing was written." }
        let text = parts.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst() + "."
    }

    /// The kind and the sentence for a change, from its folder name and the paths it touched.
    static func describe(label: String?, paths: [String], whoText: String?, undoCopy: Bool) -> (ActivityKind, String) {
        let on = whoText.map { " on \($0)" } ?? ""
        let to = whoText.map { " in \($0)" } ?? ""
        if undoCopy { return (kind(of: paths) ?? .settings, "Undid a change" + on) }
        switch label {
        case "import-legacy": return (.add, "Imported the old setup")
        case "install-shim", "install-cli": return (.terminal, "Set up the Terminal command")
        case "plugins": return (.plugin, "Changed plugins" + on)
        case "retention": return (.settings, "Changed how long conversations are kept" + on)
        case "restore": return (.backup, "Restored from a backup" + on)
        default: break
        }
        let sessions = paths.filter { $0.contains("/claude-code-sessions/") }.count
        if sessions > 0 { return (.bring, "Brought \(Words.plural(sessions, "conversation"))" + to) }
        let skills = items(in: paths, folder: "/skills/")
        let agents = items(in: paths, folder: "/agents/")
        let commands = items(in: paths, folder: "/commands/")
        if !skills.isEmpty || !agents.isEmpty || !commands.isEmpty {
            let parts = [
                skills.isEmpty ? nil : Words.plural(skills.count, "skill"),
                agents.isEmpty ? nil : Words.plural(agents.count, "agent"),
                commands.isEmpty ? nil : Words.plural(commands.count, "command"),
            ].compactMap { $0 }
            return (.library, "Changed " + parts.joined(separator: ", ") + on)
        }
        if paths.contains(where: { $0.hasSuffix("/CLAUDE.md") }) { return (.instructions, "Edited the instructions" + on) }
        if paths.contains(where: { $0.contains("/plugins/") }) { return (.plugin, "Changed plugins" + on) }
        if paths.contains(where: { $0.hasSuffix("/.claude.json") }) { return (.mcp, "Changed MCP servers" + on) }
        if paths.contains(where: { $0.hasSuffix("/claude_desktop_config.json") }) { return (.layout, "Changed the sidebar" + on) }
        if paths.contains(where: { $0.hasSuffix("/settings.json") || $0.hasSuffix("/settings.local.json") }) { return (.settings, "Changed the settings" + on) }
        return (.settings, "Changed \(Words.plural(paths.count, "file"))" + on)
    }

    private static func kind(of paths: [String]) -> ActivityKind? {
        describe(label: nil, paths: paths, whoText: nil, undoCopy: false).0 == .settings && paths.isEmpty ? nil : describe(label: nil, paths: paths, whoText: nil, undoCopy: false).0
    }

    /// The distinct item names under `folder`: `/skills/verify-ui/SKILL.md` and `/skills/verify-ui/x.md` are one skill.
    private static func items(in paths: [String], folder: String) -> Set<String> {
        var names = Set<String>()
        for path in paths {
            guard let range = path.range(of: folder) else { continue }
            let rest = path[range.upperBound...]
            if let first = rest.split(separator: "/").first { names.insert(String(first)) }
        }
        return names
    }
}

/// What the checks are made from: what the app already knows, read once, so the checks themselves are plain functions.
struct HealthInput {
    var accounts: [AccountCopy]
    var reports: [String: GuardReport]
    var launchers: [String: LauncherStatus]
    var claudeAppPath: String
    var claudeVersion: String?
    var zshrc: String?
    var zshrcPath: String
    var enginePath: String
    var engineFound: Bool
    var lastBackup: Date?
    var backupFolderChosen: Bool
    var backupCount: Int
    var setupPending: Bool
    /// Accounts whose open state could not be read, so every write is refused until it can.
    var unreadable: [String]
    var appVersion: String
    var appPath: String
    var now: Date
}

enum HealthReal {
    static func build(_ input: HealthInput) -> (checks: [HealthCheck], versions: [VersionRow]) {
        var checks: [HealthCheck] = []
        if input.setupPending {
            checks.append(HealthCheck(
                id: "setup", name: "Setup", status: .warn,
                text: "The old setup is not imported yet, so every change is refused until it is.",
                fix: HealthFix(does: "Import the old setup from Home. Nothing is lost.", seeTitle: "Go to Home", seeRoute: .home)
            ))
        }
        checks.append(claudeApp(input))
        checks.append(folders(input))
        checks.append(launchers(input))
        checks.append(terminal(input))
        checks.append(tool(input))
        checks.append(backups(input))
        if !input.unreadable.isEmpty {
            checks.append(HealthCheck(
                id: "running", name: "What is open", status: .warn,
                text: "Could not tell whether Claude is open for \(input.unreadable.joined(separator: ", ")). Changes to it are refused until it can."
            ))
        }
        return (checks, versions(input))
    }

    private static func claudeApp(_ input: HealthInput) -> HealthCheck {
        if let version = input.claudeVersion {
            return HealthCheck(id: "claude", name: "Claude app", status: .ok, text: "Version \(version) is installed in Applications.")
        }
        return HealthCheck(
            id: "claude", name: "Claude app", status: .fail,
            text: "The Claude app was not found at \(abbreviated(input.claudeAppPath)), so its version cannot be checked. Install it from claude.ai/download, then run the checks again."
        )
    }

    private static func folders(_ input: HealthInput) -> HealthCheck {
        if input.accounts.isEmpty {
            return HealthCheck(id: "folders", name: "Folders match the layout", status: .ok, text: "No account yet, so there are no folders to check.")
        }
        var problems: [String] = []
        var warnings: [String] = []
        var checked = 0
        for account in input.accounts {
            guard let report = input.reports[account.id] else { continue }
            if report.hasIdentity { checked += 1 }
            problems += report.problems.map { "\(account.label): \($0)" }
            warnings += report.warnings.map { "\(account.label): \($0)" }
        }
        if let first = problems.first {
            let more = problems.count > 1 ? " And \(problems.count - 1) more." : ""
            return HealthCheck(
                id: "folders", name: "Folders match the layout", status: .fail, text: sentence(first) + more,
                fix: HealthFix(does: "This app does not change these files. Open Claude on that account once so it writes them, then run the checks again.", seeTitle: "See accounts", seeRoute: .overview)
            )
        }
        if let first = warnings.first {
            return HealthCheck(id: "folders", name: "Folders match the layout", status: .warn, text: sentence(first) + (warnings.count > 1 ? " And \(warnings.count - 1) more." : ""))
        }
        let text = checked == 0
            ? "No account has signed in yet, so there is nothing to compare."
            : "Conversations, sidebar and settings are where this app expects them on \(Words.plural(checked, "account"))."
        return HealthCheck(id: "folders", name: "Folders match the layout", status: .ok, text: text)
    }

    private static func launchers(_ input: HealthInput) -> HealthCheck {
        var problems: [(AccountCopy, String)] = []
        var fine: [String] = []
        for account in input.accounts where !account.isDefault {
            switch input.launchers[account.id] {
            case .available: fine.append(account.label)
            case .missing: problems.append((account, "is not in Applications"))
            case .needsRepair: problems.append((account, "is incomplete"))
            default: break
            }
        }
        if let first = problems.first {
            let text = problems.map { "The app of \($0.0.label) \($0.1)." }.joined(separator: " ")
            return HealthCheck(
                id: "launchers", name: "Apps in Applications", status: .warn, text: text,
                fix: HealthFix(does: "Rebuild it on the account's page. The old one goes to the Trash.", seeTitle: "Open \(first.0.label)", seeRoute: .account(first.0.id))
            )
        }
        if input.accounts.isEmpty { return HealthCheck(id: "launchers", name: "Apps in Applications", status: .ok, text: "No account yet, so there is no app to check.") }
        if fine.isEmpty { return HealthCheck(id: "launchers", name: "Apps in Applications", status: .ok, text: "Only the main account, which opens the normal Claude app.") }
        return HealthCheck(id: "launchers", name: "Apps in Applications", status: .ok, text: "\(list(fine)) \(fine.count == 1 ? "has" : "have") an app in Applications that looks complete.")
    }

    private static func terminal(_ input: HealthInput) -> HealthCheck {
        let wanted = input.accounts.compactMap { account in aliasName(for: account).map { (account, $0) } }
        guard !wanted.isEmpty else {
            return HealthCheck(id: "terminal", name: "Terminal commands", status: .ok, text: "No extra account needs a command.")
        }
        guard let text = input.zshrc else {
            return HealthCheck(
                id: "terminal", name: "Terminal commands", status: .warn, text: "\(abbreviated(input.zshrcPath)) could not be read, so the commands cannot be checked.",
                fix: HealthFix(does: "Turn the commands on in Settings. The file is backed up before it is changed.", seeTitle: "Open Settings", seeRoute: .settings)
            )
        }
        // The app's own lines can outlive a move of the app: they then call a tool that is not there.
        if let block = managedBlockRange(in: text), !input.enginePath.contains("'") {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let body = lines.enumerated().filter { block.contains($0.offset + 1) }.map { String($0.element) }.joined(separator: "\n")
            if body.contains("ensure-cli"), !body.contains(input.enginePath) {
                return HealthCheck(
                    id: "terminal", name: "Terminal commands", status: .warn, text: "The lines in \(abbreviated(input.zshrcPath)) call a copy of the tool other than this app's.",
                    fix: HealthFix(does: "Update the lines in Settings, under Terminal. The file is backed up first.", seeTitle: "Open Settings", seeRoute: .settings)
                )
            }
        }
        let missing = wanted.filter { !text.contains("alias \($0.1)=") }.map(\.1)
        if missing.isEmpty {
            return HealthCheck(id: "terminal", name: "Terminal commands", status: .ok, text: "\(list(wanted.map(\.1))) \(wanted.count == 1 ? "is" : "are") in \(abbreviated(input.zshrcPath)).")
        }
        return HealthCheck(
            id: "terminal", name: "Terminal commands", status: .warn, text: "\(list(missing)) \(missing.count == 1 ? "is" : "are") not in \(abbreviated(input.zshrcPath)), so new Terminal windows do not find \(missing.count == 1 ? "it" : "them").",
            fix: HealthFix(does: "Turn the commands on in Settings. The file is backed up before it is changed.", seeTitle: "Open Settings", seeRoute: .settings)
        )
    }

    private static func tool(_ input: HealthInput) -> HealthCheck {
        if input.engineFound {
            return HealthCheck(id: "tool", name: "Command line tool", status: .ok, text: "The tool the Terminal commands call is at \(abbreviated(input.enginePath)).")
        }
        return HealthCheck(
            id: "tool", name: "Command line tool", status: .warn,
            text: "The tool the Terminal commands call is missing at \(abbreviated(input.enginePath)), so they would fail.",
            fix: HealthFix(does: "Turn the commands on again in Settings so they point at this app.", seeTitle: "Open Settings", seeRoute: .settings)
        )
    }

    private static func backups(_ input: HealthInput) -> HealthCheck {
        guard input.backupFolderChosen else {
            return HealthCheck(
                id: "backup", name: "Backups", status: .warn, text: "No folder is chosen for backups yet. Changes are still backed up first.",
                fix: HealthFix(does: "Choose a folder on the Backups page.", seeTitle: "See backups", seeRoute: .backups)
            )
        }
        guard let last = input.lastBackup else {
            return HealthCheck(
                id: "backup", name: "Backups", status: .warn, text: "No backup was found in the backup folder.",
                fix: HealthFix(does: "Press Back up now on the Backups page.", seeTitle: "See backups", seeRoute: .backups)
            )
        }
        let days = Int(input.now.timeIntervalSince(last) / 86_400)
        if days > 7 {
            return HealthCheck(
                id: "backup", name: "Backups", status: .warn, text: "The last backup is \(Words.plural(days, "day")) old.",
                fix: HealthFix(does: "Press Back up now on the Backups page.", seeTitle: "See backups", seeRoute: .backups)
            )
        }
        return HealthCheck(id: "backup", name: "Backups", status: .ok, text: "The last backup is \(days == 0 ? "from today" : Words.plural(days, "day") + " old"). \(Words.plural(input.backupCount, "backup")) kept.")
    }

    private static func versions(_ input: HealthInput) -> [VersionRow] {
        var rows = [
            VersionRow(id: "app", component: "This app", account: nil, version: input.appVersion, location: abbreviated(input.appPath)),
            VersionRow(id: "claude", component: "Claude app", account: nil, version: input.claudeVersion ?? "Not found", location: abbreviated(input.claudeAppPath)),
            VersionRow(id: "tool", component: "Command line tool", account: nil, version: input.engineFound ? "Found" : "Missing", location: abbreviated(input.enginePath)),
        ]
        for account in input.accounts where !account.isDefault {
            let state: String
            switch input.launchers[account.id] {
            case .available: state = "Complete"
            case .needsRepair: state = "Incomplete"
            default: state = "Missing"
            }
            rows.append(VersionRow(id: "launcher-" + account.id, component: "App in Applications", account: account.id, version: state, location: abbreviated(account.dataDir)))
        }
        return rows
    }

    /// The text with exactly one full stop at the end.
    private static func sentence(_ text: String) -> String { text.hasSuffix(".") ? text : text + "." }

    private static func list(_ names: [String]) -> String {
        names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "") : (names.first ?? "")
    }

    private static func abbreviated(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
}
