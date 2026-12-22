import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

@MainActor
@Suite struct AccountFactsTests {
    @Test func whoIsSignedInIsReadFromEachAccountsOwnFolder() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let folders = try box.writeCLIFolders()
        try Data(#"{"oauthAccount":{"emailAddress":"a@example.com","organizationType":"claude_max","organizationRateLimitTier":"default_claude_max_20x"}}"#.utf8)
            .write(to: box.home.appendingPathComponent(".claude.json"))
        try Data(#"{"oauthAccount":{"emailAddress":"b@example.com","organizationType":"claude_pro"}}"#.utf8)
            .write(to: folders.copy.appendingPathComponent(".claude.json"))

        #expect(readAccountIdentity(for: folders.alpha, home: box.home) == AccountIdentity(email: "a@example.com", plan: "Max 20x"))
        #expect(readAccountIdentity(for: folders.beta, home: box.home) == AccountIdentity(email: "b@example.com", plan: "Pro"))
        // An account without a folder of its own never borrows the main account's.
        var bare = folders.beta
        bare.cliConfigDir = nil
        #expect(readAccountIdentity(for: bare, home: box.home) == AccountIdentity())

        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        await model.loadAccountFacts()
        #expect(model.extra("beta").email == "b@example.com")
        #expect(model.extra("beta").plan == "Pro")
    }

    @Test func aFileThatSaysNothingGivesNothing() throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try Data("not json".utf8).write(to: box.home.appendingPathComponent(".claude.json"))
        #expect(readAccountIdentity(for: box.alpha, home: box.home) == AccountIdentity())
    }

    @Test func theBringInDialogNamesTheAccountThePlanIsFor() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        model.selection = .home
        model.presentRealBringIn(into: "beta")
        #expect(model.focusedAccount?.id == "beta")
        model.bringInAccountId = nil
        #expect(model.focusedAccount == nil)
    }
}
