import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

@Suite struct ActivityRealTests {
    private let home = URL(fileURLWithPath: "/Users/x")
    private var work: AccountCopy {
        var copy = AccountCopy(id: "work", label: "Work", badge: "W", isDefault: false, dataDir: "/Users/x/Library/Application Support/Claude-Work")
        copy.cliConfigDir = "/Users/x/.claude-work"
        return copy
    }

    private func entry(_ label: String?, _ added: [String] = [], _ refreshed: [String] = [], undone: Bool = false, stamp: String = "20261220-101500") -> ActivityEntry {
        let item = JournalEntry(stamp: stamp, date: Date(timeIntervalSince1970: 1_800_000_000), label: label, added: added, refreshed: refreshed, undone: undone)
        return ActivityReal.entry(for: item, accounts: [work], home: home) { $0.capitalized }
    }

    @Test func nameTheChangeFromWhatItTouched() {
        let skills = entry("library", ["/Users/x/.claude-work/skills/verify-ui/SKILL.md", "/Users/x/.claude-work/skills/verify-ui/notes.md"])
        #expect(skills.kind == .library && skills.what == "Changed 1 skill on Work" && skills.account == "work")
        let several = entry("library", ["/Users/x/.claude-work/skills/a/SKILL.md", "/Users/x/.claude-work/agents/b.md"])
        #expect(several.what == "Changed 1 skill, 1 agent on Work")
        let brought = entry(nil, ["/Users/x/Library/Application Support/Claude-Work/claude-code-sessions/a/b/local_1.json"])
        #expect(brought.kind == .bring && brought.what == "Brought 1 conversation in Work")
        let rules = entry("library-edit", [], ["/Users/x/.claude-work/CLAUDE.md"])
        #expect(rules.kind == .instructions && rules.what == "Edited the instructions on Work")
        let plugins = entry("plugins", [], ["/Users/x/.claude-work/settings.json"])
        #expect(plugins.kind == .plugin && plugins.what == "Changed plugins on Work")
        let imported = entry("import-legacy", ["/Users/x/Library/Application Support/Claude Accounts/config.json"])
        #expect(imported.kind == .add && imported.account == nil)
    }

    @Test func detailCountsFilesAndUndoStateFollowsTheFolder() {
        let done = entry("library", ["/Users/x/.claude-work/skills/a/SKILL.md"], ["/Users/x/.claude-work/skills/b/SKILL.md"], undone: true)
        #expect(done.detail.hasPrefix("Added 1 file, replaced 1 file."))
        #expect(done.undone && !done.canUndo)
        let live = entry("library", ["/Users/x/.claude-work/skills/a/SKILL.md"])
        #expect(live.canUndo && !live.undone && live.journal == "20261220-101500")
        let copy = entry("undo-20261220-101500", [], ["/Users/x/.claude-work/skills/a/SKILL.md"], stamp: "20261220-102000-undo-20261220-101500")
        #expect(copy.what == "Undid a change on Work")
    }

    @Test func aChangeAcrossTwoAccountsBelongsToNone() {
        var other = work
        other.id = "second"
        other.label = "Second"
        other.cliConfigDir = "/Users/x/.claude-second"
        other.dataDir = "/Users/x/Library/Application Support/Claude-Second"
        let item = JournalEntry(
            stamp: "20261220-101500", date: .now, label: "library",
            added: ["/Users/x/.claude-work/skills/a/SKILL.md", "/Users/x/.claude-second/skills/a/SKILL.md"], refreshed: [], undone: false
        )
        let result = ActivityReal.entry(for: item, accounts: [work, other], home: home) { $0.capitalized }
        #expect(result.account == nil && result.what == "Changed 1 skill on Work and Second")
    }
}

@Suite struct HealthRealTests {
    private func input(_ mutate: (inout HealthInput) -> Void = { _ in }) -> HealthInput {
        let main = AccountCopy(id: "main", label: "Main", badge: "M", isDefault: true, dataDir: "/d/main")
        var work = AccountCopy(id: "work", label: "Work", badge: "W", isDefault: false, dataDir: "/d/work")
        work.cliConfigDir = "/Users/x/.claude-account2"
        var base = HealthInput(
            accounts: [main, work],
            reports: ["main": GuardReport(claudeVersion: "1.4.2", hasIdentity: true), "work": GuardReport(claudeVersion: "1.4.2", hasIdentity: true)],
            launchers: ["main": .notApplicable, "work": .available(URL(fileURLWithPath: "/a/Claude – Work.app"))],
            claudeAppPath: "/Applications/Claude.app", claudeVersion: "1.4.2", zshrc: "alias claude2='x'\n", zshrcPath: "/Users/x/.zshrc",
            enginePath: "/Users/x/.local/bin/claude-accounts", engineFound: true, lastBackup: Date(timeIntervalSince1970: 1_800_000_000 - 3_600),
            backupFolderChosen: true, backupCount: 3, setupPending: false, unreadable: [], appVersion: "1.0", appPath: "/Applications/Claude Accounts.app",
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        mutate(&base)
        return base
    }

    private func status(_ id: String, _ checks: [HealthCheck]) -> CheckStatus? { checks.first { $0.id == id }?.status }

    @Test func everythingInPlaceGivesNoProblem() {
        let result = HealthReal.build(input())
        #expect(result.checks.allSatisfy { $0.status == .ok })
        #expect(result.checks.map(\.id) == ["claude", "folders", "launchers", "terminal", "tool", "backup"])
        #expect(result.versions.map(\.component) == ["This app", "Claude app", "Command line tool", "App in Applications"])
        #expect(result.versions.first { $0.id == "claude" }?.version == "1.4.2")
    }

    @Test func eachProblemNamesWhatIsWrongAndOnlyPointsToTheFix() {
        let result = HealthReal.build(input {
            $0.claudeVersion = nil
            $0.reports["work"] = GuardReport(problems: ["claude_desktop_config.json is missing or is not a JSON object."], layoutOK: false, hasIdentity: true)
            $0.launchers["work"] = .missing("/a/Claude – Work.app")
            $0.zshrc = "# nothing\n"
            $0.engineFound = false
            $0.lastBackup = Date(timeIntervalSince1970: 1_800_000_000 - 9 * 86_400)
            $0.unreadable = ["Work"]
            $0.setupPending = true
        })
        for id in ["claude", "folders", "launchers", "terminal", "tool", "backup", "setup", "running"] {
            #expect(status(id, result.checks) != .ok && status(id, result.checks) != nil, "\(id)")
        }
        #expect(status("claude", result.checks) == .fail && status("folders", result.checks) == .fail)
        #expect(result.checks.first { $0.id == "folders" }?.text.hasPrefix("Work: claude_desktop_config.json is missing or is not a JSON object.") == true)
        #expect(result.checks.first { $0.id == "terminal" }?.text.contains("claude2") == true)
        #expect(result.checks.first { $0.id == "backup" }?.text == "The last backup is 9 days old.")
        #expect(result.versions.first { $0.id == "launcher-work" }?.version == "Missing")
    }

    @Test func noBackupFolderAndNoBackupAreTwoDifferentNotes() {
        let none = HealthReal.build(input { $0.backupFolderChosen = false; $0.lastBackup = nil }).checks.first { $0.id == "backup" }
        #expect(none?.text.hasPrefix("No folder is chosen") == true)
        let never = HealthReal.build(input { $0.lastBackup = nil }).checks.first { $0.id == "backup" }
        #expect(never?.text == "No backup was found in the backup folder.")
    }
}

@MainActor @Suite struct SafetyFilesModelTests {
    /// Opening a page starts its own read in the background; wait until the newest read has been applied.
    private func settle(_ model: AppModel, until: () -> Bool = { true }) async {
        for _ in 0..<300 {
            if !model.safetyFiles.isLoading, model.workspace.safety.loaded, until() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func theLogIsReadFromTheBackupsOfEachChangeAndUndoPutsItBack() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let now = box.dependencies().now()
        // A change that added a skill to Beta, as the library does: a backup folder with a manifest.
        let skill = cli.copy.appendingPathComponent("skills/made/SKILL.md")
        try FileManager.default.createDirectory(at: skill.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("made\n".utf8).write(to: skill)
        let session = try BackupSession(root: box.backups, label: "library", now: now.addingTimeInterval(-600))
        session.recordAdded(skill)
        try session.finish()

        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        await model.safetyFiles.reload()
        await settle(model)
        let safety = model.workspace.safety
        #expect(safety.loaded)
        let entry = try #require(safety.entries.first { $0.id == session.stamp })
        #expect(entry.what == "Changed 1 skill on Beta" && entry.account == "beta" && entry.canUndo && entry.kind == .library)

        await model.safetyFiles.undo(entry)
        await settle(model) { model.workspace.safety.entries.first { $0.id == session.stamp }?.undone == true }
        #expect(!FileManager.default.fileExists(atPath: skill.path))
        #expect(box.trashedNames().contains("SKILL.md"))
        let after = try #require(model.workspace.safety.entries.first { $0.id == session.stamp })
        #expect(after.undone && !after.canUndo)
    }

    @Test func healthIsMeasuredOnThisMac() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        await model.runHealthChecks(refreshFirst: false)
        let safety = model.workspace.safety
        #expect(safety.loaded && !safety.isChecking)
        let ids = safety.checks.map(\.id)
        #expect(ids.contains("claude") && ids.contains("folders") && ids.contains("terminal") && ids.contains("backup"))
        // The box has no Claude app, no zshrc and no backup folder, so those are reported, not invented.
        #expect(safety.checks.first { $0.id == "claude" }?.status == .fail)
        #expect(safety.checks.first { $0.id == "terminal" }?.status == .warn)
        #expect(safety.checks.first { $0.id == "backup" }?.text.hasPrefix("No folder is chosen") == true)
        #expect(safety.supportReport(accountCount: 0).contains("[fail] Claude app"))
    }
}
