import Foundation
import Testing
@testable import ClaudeAccountsCore

/// Three accounts in a temp folder: Main and a second one with their own history, a third whose `projects` is a
/// link to Main's.
private struct ChoiceBox {
    let root: URL
    let home: URL
    let support: URL
    let drive: URL
    let main: AccountCopy
    let own: AccountCopy
    let linked: AccountCopy

    var accounts: [AccountCopy] { [main, own, linked] }
    var mainCLI: URL { home.appendingPathComponent(".claude", isDirectory: true) }
    var ownCLI: URL { home.appendingPathComponent(".claude-account2", isDirectory: true) }
    var linkedCLI: URL { home.appendingPathComponent(".claude-account3", isDirectory: true) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("choice-tests-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        support = root.appendingPathComponent("support", isDirectory: true)
        drive = root.appendingPathComponent("drive", isDirectory: true)
        func account(_ id: String, _ isDefault: Bool, _ cli: String, _ root: URL, _ home: URL) -> AccountCopy {
            AccountCopy(
                id: id, label: id, badge: "A", isDefault: isDefault,
                dataDir: root.appendingPathComponent("data-\(id)").path, cliConfigDir: home.appendingPathComponent(cli).path
            )
        }
        main = account("main", true, ".claude", root, home)
        own = account("own", false, ".claude-account2", root, home)
        linked = account("linked", false, ".claude-account3", root, home)

        try fill(mainCLI.appendingPathComponent("projects/p/main.jsonl"), "main talk")
        try fill(ownCLI.appendingPathComponent("projects/p/own.jsonl"), "own talk")
        try FileManager.default.createDirectory(at: linkedCLI, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: linkedCLI.appendingPathComponent("projects"), withDestinationURL: mainCLI.appendingPathComponent("projects")
        )
        for (copy, cli) in [(main, mainCLI), (own, ownCLI), (linked, linkedCLI)] {
            let sessions = URL(fileURLWithPath: copy.dataDir).appendingPathComponent("claude-code-sessions/acc/org")
            try fill(sessions.appendingPathComponent("local_\(copy.id).json"), copy.id)
            try fill(URL(fileURLWithPath: copy.dataDir).appendingPathComponent("claude_desktop_config.json"), "layout")
            try fill(cli.appendingPathComponent("settings.json"), "settings")
        }
        try fill(mainCLI.appendingPathComponent("CLAUDE.md"), "rules")
        try fill(mainCLI.appendingPathComponent("agents/reviewer.md"), "reviewer")
        try FileManager.default.createSymbolicLink(
            at: linkedCLI.appendingPathComponent("agents"), withDestinationURL: mainCLI.appendingPathComponent("agents")
        )
        try fill(ownCLI.appendingPathComponent("skills/mine/SKILL.md"), "mine")
        try fill(support.appendingPathComponent("config.json"), "app config")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
    }

    func fill(_ url: URL, _ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    func names(_ choice: BackupChoice) -> [String] {
        snapshotItems(for: accounts, supportDir: support, home: home, choice: choice).map(\.relativeName)
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: drive.appendingPathComponent(path).path) }

    @discardableResult
    func copyHistory(_ choice: BackupChoice = .everything) throws -> TranscriptResult {
        let plan = try planHistoryBackup(accounts: accounts, choice: choice, destination: drive, home: home)
        return try runHistoryBackup(plan, progress: { _, _ in }, isCancelled: { false })
    }
}

@Suite struct BackupChoiceTests {
    @Test func everythingTakesEveryAccountAndEveryKind() throws {
        let box = try ChoiceBox()
        defer { box.cleanup() }
        let names = box.names(.everything)
        #expect(names.contains("app/config.json"))
        #expect(names.contains("shared/CLAUDE.md"))
        #expect(names.contains("shared/agents/reviewer.md"))
        for id in ["main", "own", "linked"] {
            #expect(names.contains("accounts/\(id)/sessions/local_\(id).json"))
            #expect(names.contains("accounts/\(id)/desktop-config/claude_desktop_config.json"))
            #expect(names.contains("accounts/\(id)/cli/settings.json"))
        }
        #expect(names.contains("accounts/own/cli/skills/mine/SKILL.md"))
    }

    @Test(arguments: [
        (BackupKind.sessions, "/sessions/"), (.sidebar, "/desktop-config/"), (.library, "/agents/"),
        (.instructions, "CLAUDE.md"), (.settings, "settings.json"),
    ])
    func aKindLeftOutIsNotTaken(kind: BackupKind, marker: String) throws {
        let box = try ChoiceBox()
        defer { box.cleanup() }
        let all = box.names(.everything)
        let names = box.names(BackupChoice(excludedKinds: [kind]))
        #expect(all.contains { $0.contains(marker) })
        #expect(!names.contains { $0.contains(marker) })
        #expect(names.contains("app/config.json"))
        #expect(names.count < all.count)
    }

    @Test func anAccountLeftOutLosesItsOwnFilesOnly() throws {
        let box = try ChoiceBox()
        defer { box.cleanup() }
        let names = box.names(BackupChoice(excludedAccounts: ["own"]))
        #expect(!names.contains { $0.hasPrefix("accounts/own/") })
        #expect(names.contains("accounts/linked/sessions/local_linked.json"))
        #expect(names.contains("shared/agents/reviewer.md"))
    }

    @Test func leavingMainOutStillTakesWhatAChosenAccountReadsFromIt() throws {
        let box = try ChoiceBox()
        defer { box.cleanup() }
        let names = box.names(BackupChoice(excludedAccounts: ["main"]))
        #expect(!names.contains { $0.hasPrefix("shared/") || $0.hasPrefix("accounts/main/") })
        #expect(names.contains("accounts/linked/cli/agents/reviewer.md"))
    }

    @Test func historyFoldersGroupTheAccountsThatShareOne() throws {
        let box = try ChoiceBox()
        defer { box.cleanup() }
        let folders = historyFolders(accounts: box.accounts, home: box.home)
        #expect(folders.map(\.accountIds) == [["main", "linked"], ["own"]])
        #expect(folders.map(\.subfolder) == [[], ["accounts", "own"]])
    }

    @Test func historyOfEveryAccountIsCopiedOnce() throws {
        let box = try ChoiceBox()
        defer { box.cleanup() }
        let result = try box.copyHistory()
        #expect(result.copied == 2)
        #expect(result.failed == 0)
        #expect(box.exists("projects/p/main.jsonl"))
        #expect(box.exists("accounts/own/projects/p/own.jsonl"))
        #expect(!box.exists("accounts/linked"))
        #expect(try box.copyHistory().copied == 0)
    }

    @Test func aSharedHistoryIsTakenWhenAnyOfItsAccountsIsChosen() throws {
        let box = try ChoiceBox()
        defer { box.cleanup() }
        try box.copyHistory(BackupChoice(excludedAccounts: ["main", "own"]))
        #expect(box.exists("projects/p/main.jsonl"))
        #expect(!box.exists("accounts/own"))
    }

    @Test func aFolderThatDoesNotExistYetIsReportedAndTheOthersAreCopied() throws {
        let box = try ChoiceBox()
        defer { box.cleanup() }
        try FileManager.default.removeItem(at: box.ownCLI.appendingPathComponent("projects"))
        let plan = try planHistoryBackup(accounts: box.accounts, destination: box.drive, home: box.home)
        #expect(plan.missing.map(\.accountIds) == [["own"]])
        #expect(plan.newCount == 1)
    }

    @Test func noChosenFolderAtAllIsRefused() throws {
        let box = try ChoiceBox()
        defer { box.cleanup() }
        try FileManager.default.removeItem(at: box.ownCLI.appendingPathComponent("projects"))
        #expect(throws: TranscriptError.sourceMissing) {
            try planHistoryBackup(
                accounts: box.accounts, choice: BackupChoice(excludedAccounts: ["main", "linked"]),
                destination: box.drive, home: box.home
            )
        }
    }

    @Test func aDestinationInsideAnyHistoryIsRefusedEvenWhenThatAccountIsLeftOut() throws {
        let box = try ChoiceBox()
        defer { box.cleanup() }
        let inside = box.ownCLI.appendingPathComponent("projects/p", isDirectory: true)
        #expect(throws: TranscriptError.destinationInsideSource) {
            try planHistoryBackup(
                accounts: box.accounts, choice: BackupChoice(excludedAccounts: ["own"]), destination: inside, home: box.home
            )
        }
    }

    @Test func spaceIsCheckedForAllFoldersTogether() throws {
        let box = try ChoiceBox()
        defer { box.cleanup() }
        let margin: Int64 = 1024 * 1024 * 1024
        // Room for either folder alone ("main talk" is 9 bytes, "own talk" 8), not for both.
        #expect(throws: TranscriptError.notEnoughSpace(needed: margin + 17, available: margin + 10)) {
            try planHistoryBackup(accounts: box.accounts, destination: box.drive, home: box.home, availableSpace: { _ in margin + 10 })
        }
    }

    @Test func aLinkWhereAnAccountFolderGoesIsRefused() throws {
        let box = try ChoiceBox()
        defer { box.cleanup() }
        let elsewhere = box.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: box.drive.appendingPathComponent("accounts"), withDestinationURL: elsewhere)
        #expect(throws: TranscriptError.destinationNotWritable) { try box.copyHistory() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }
}
