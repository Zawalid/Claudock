import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

@MainActor
@Suite struct WindowSettingsTests {
    @Test func savedSettingsComeBackInANewModel() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let first = AppModel(dependencies: box.dependencies())
        first.workspace.settings.openAt = "sessions"
        first.workspace.settings.defaultAccount = "beta"
        first.workspace.settings.readOnly = true

        let second = AppModel(dependencies: box.dependencies())
        #expect(second.workspace.settings.openAt == "sessions")
        #expect(second.workspace.settings.defaultAccount == "beta")
        #expect(second.writeGate.pausedByUser)
        #expect(second.startPage(last: "") == .sessions)
    }

    @Test func readOnlyModeRefusesEveryWriteIncludingTheImport() async throws {
        let gate = WriteGate()
        gate.pausedByUser = true
        var ran = 0
        let plain = await gate.perform("Sync") { ran += 1 }
        let allowed = await gate.perform("Import", allowReadOnly: true) { ran += 1 }
        #expect(ran == 0 && plain != nil && allowed != nil && gate.isHeld)
        gate.pausedByUser = false
        await gate.perform("Sync") { ran += 1 }
        #expect(ran == 1 && !gate.isHeld)
    }

    @Test func theTerminalCommandsAreAddedAndRemovedWithABackup() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        let zshrc = box.home.appendingPathComponent(".zshrc")
        try "export EDITOR=vim\n".write(to: zshrc, atomically: true, encoding: .utf8)

        let before = model.shellProfile()
        #expect(!before.wanted.isEmpty && !before.isComplete && !before.preview.isEmpty)

        await model.writeShellProfile(add: true)
        #expect(model.shellProfile().isComplete)
        let added = try String(contentsOf: zshrc, encoding: .utf8)
        #expect(added.hasPrefix("export EDITOR=vim\n"))

        await model.writeShellProfile(add: false)
        let removed = try String(contentsOf: zshrc, encoding: .utf8)
        #expect(removed == "export EDITOR=vim\n")
        let kept = (try? FileManager.default.contentsOfDirectory(atPath: box.support.appendingPathComponent("zshrc-backups").path)) ?? []
        #expect(!kept.isEmpty)
    }

    @Test func readOnlyModeLeavesTheShellFileAlone() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        model.workspace.settings.readOnly = true
        await model.writeShellProfile(add: true)
        #expect(!FileManager.default.fileExists(atPath: box.home.appendingPathComponent(".zshrc").path))
    }

    @Test func aProjectWithNoSessionsOpensWithTheAccountChosenInSettings() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        model.workspace.settings.defaultAccount = "beta"
        #expect(model.workspace.sessions.fallbackAccount == "beta")
        model.workspace.settings.defaultAccount = "gone"
        #expect(model.workspace.sessions.fallbackAccount == nil)
    }
}
