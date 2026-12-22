import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// Before the import the accounts can be opened and read, and nothing offers to write.
@MainActor
@Suite struct BeforeImportTests {
    private func legacyModel(_ box: UIBox) async throws -> AppModel {
        let legacy = box.root.appendingPathComponent("copies.json")
        try UIBox.writeJSON([
            "copies": [
                ["name": "Main", "default": true, "data": box.alphaData.path],
                ["name": "Second", "data": box.betaData.path],
            ],
        ], to: legacy)
        let model = AppModel(dependencies: box.dependencies(legacyCopies: legacy))
        await model.refresh()
        return model
    }

    @Test func anAccountCanBeLookedAtAndNothingOpensIt() async throws {
        let box = try UIBox(writeConfig: false)
        defer { box.cleanup() }
        let model = try await legacyModel(box)

        model.show(account: "second")

        #expect(model.selection == .account("second"))
        #expect(model.focusedAccount?.id == "second")
        for account in model.accounts {
            #expect(model.openKey(for: account).disabledReason?.contains("Set up the app first") == true)
        }
        #expect(!FileManager.default.fileExists(atPath: box.configURL.path))
    }

    @Test func anAccountWithoutACommandFolderHasNoCommand() async throws {
        let box = try UIBox(writeConfig: false)
        defer { box.cleanup() }
        let model = try await legacyModel(box)

        #expect(model.summary(id: "main")?.command == "claude")
        #expect(model.summary(id: "second")?.command == nil)
    }

    @Test func theExistingCommandOfTheOldSetupIsShown() async throws {
        let box = try UIBox(writeConfig: false)
        defer { box.cleanup() }
        try FileManager.default.createDirectory(
            at: box.home.appendingPathComponent(".claude-account2", isDirectory: true), withIntermediateDirectories: true
        )
        try Data("alias claude2='CLAUDE_CONFIG_DIR=~/.claude-account2 claude'\n".utf8)
            .write(to: box.home.appendingPathComponent(".zshrc"))

        let model = try await legacyModel(box)

        #expect(model.summary(id: "second")?.command == "claude2")
    }

    @Test func setupWaitsUntilTheAppIsSomewherePermanent() async throws {
        let box = try UIBox(writeConfig: false)
        defer { box.cleanup() }
        func model(appIn folder: URL) throws -> AppModel {
            let binary = folder.appendingPathComponent("Claude Accounts.app/Contents/MacOS/ClaudeAccountsApp")
            try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
            var deps = box.dependencies()
            deps.context.ownExecutable = binary
            return AppModel(dependencies: deps)
        }

        #expect(try model(appIn: box.root.appendingPathComponent("build")).setupLocationProblem != nil)
        #expect(try model(appIn: box.home.appendingPathComponent("Applications")).setupLocationProblem == nil)
    }
}
