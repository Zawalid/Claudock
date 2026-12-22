import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

@MainActor
@Suite struct ToastUndoTests {
    @Test func theUndoButtonRunsTheUndoAndSaysSo() throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())
        var undone = false

        model.notify("Did something") { undone = true }
        #expect(model.toast == "Did something")
        #expect(model.toastAction?.label == "Undo")

        model.runToastAction()
        #expect(undone)
        #expect(model.toast == "Undone")
        #expect(model.toastAction == nil)
    }

    @Test func aPlainToastHasNoButtonAndClosingDropsTheButton() throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())

        model.notify("Plain")
        #expect(model.toastAction == nil)

        model.notify("With undo") {}
        model.dismissToast()
        #expect(model.toast == nil)
        #expect(model.toastAction == nil)
        // Nothing is left to run.
        model.runToastAction()
        #expect(model.toast == nil)
    }
}

@Suite struct TerminalLauncherTests {
    @Test func scriptChangesFolderThenRunsTheCommandAndKeepsTheShell() throws {
        let text = try #require(TerminalLauncher.script(command: "claude2 --resume abc", directory: "/Users/me/My Project"))
        #expect(text.hasPrefix("#!/bin/zsh -il\n"))
        #expect(text.contains("cd '/Users/me/My Project' || exit 1\n"))
        #expect(text.contains("\nclaude2 --resume abc\n"))
        #expect(text.hasSuffix("exec \"$SHELL\" -l\n"))
    }

    @Test func quotesInAFolderNameCannotEscapeTheQuoting() {
        #expect(TerminalLauncher.quote("a'b") == "'a'\\''b'")
        let text = TerminalLauncher.script(command: "claude", directory: "/tmp/x'; touch /tmp/pwned; '")
        #expect(text?.contains("cd '/tmp/x'\\''; touch /tmp/pwned; '\\''' || exit 1") == true)
    }

    @Test func aTildeFolderIsExpanded() throws {
        let text = try #require(TerminalLauncher.script(command: "claude", directory: "~/Projects"))
        #expect(!text.contains("'~"))
        #expect(text.contains(NSHomeDirectory() + "/Projects"))
    }

    @Test func noFolderMeansNoCd() throws {
        let text = try #require(TerminalLauncher.script(command: "claude", directory: nil))
        #expect(!text.contains("cd "))
    }

    @Test func anEmptyOrMultiLineCommandIsRefused() {
        #expect(TerminalLauncher.script(command: "  ", directory: nil) == nil)
        #expect(TerminalLauncher.script(command: "claude\nsecond line", directory: nil) == nil)
        #expect(TerminalLauncher.script(command: "claude\rsecond line", directory: nil) == nil)
    }

    @Test func theFileIsPrivateAndRunnable() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("terminal-launcher-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }

        let url = try TerminalLauncher.write(command: "claude", directory: nil, into: folder)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o700)
        #expect(url.pathExtension == "command")
        #expect(try String(contentsOf: url, encoding: .utf8).contains("claude"))
        #expect(throws: TerminalLauncher.Failure.emptyCommand) {
            try TerminalLauncher.write(command: "", directory: nil, into: folder)
        }
    }
}
