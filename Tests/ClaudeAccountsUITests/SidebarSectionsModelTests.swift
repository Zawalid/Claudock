import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

@MainActor
@Suite struct SidebarSectionsModelTests {
    @Test func settingTheModeWritesTheAccountListAndRefreshes() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        #expect(SidebarSectionsMode(for: try #require(model.account(id: "beta"))) == .never)

        await model.setSidebarSections(accountId: "beta", to: .always)

        let saved = try #require(try loadConfig(at: box.configURL).accounts.first { $0.id == "beta" })
        #expect(saved.layoutFrom == "Alpha" && saved.layoutAuto)
        #expect(SidebarSectionsMode(for: try #require(model.account(id: "beta"))) == .always)
    }

    @Test func theMainAccountIsRefusedWithAToastAndNothingChanges() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        let before = try Data(contentsOf: box.configURL)

        await model.setSidebarSections(accountId: "alpha", to: .ask)

        #expect(model.toast != nil)
        #expect(try Data(contentsOf: box.configURL) == before)
    }

    @Test func includeLayoutStartsOffAndResetsForAnotherAccount() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        let panel = model.syncPanel
        await panel.show(destination: "beta", accounts: model.accounts)
        #expect(panel.includeLayout == false)
        await panel.setIncludeLayout(true)
        #expect(panel.includeLayout)
        await panel.show(destination: "alpha", accounts: model.accounts)
        #expect(panel.includeLayout == false)
    }
}

@MainActor
@Suite struct SidebarSetupModelTests {
    @Test func theSetupNamesWhatTheAccountLacksAndTheMainAccountHasNone() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeSectionLayouts()
        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()

        let setup = try #require(await model.sidebarSetup(of: "beta"))

        #expect(setup.missing == ["Atlas"])
        #expect(await model.sidebarSetup(of: "alpha") == nil)
    }
}
