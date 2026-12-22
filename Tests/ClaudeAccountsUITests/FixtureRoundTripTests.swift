import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// Adds `Test 3` and removes it again against a fixture made by `scripts/make-fixture.sh`, through the same models
/// the window uses and the live dependencies (real launcher builder, the fixture's trash folder and process list).
///
/// Off unless `CLAUDE_ACCOUNTS_FIXTURE_ROOT` names the fixture folder and `CLAUDE_ACCOUNTS_BUILD_DIR` the folder
/// holding the built `ClaudeLauncher` and `claude-accounts`. Every path it writes is checked to be inside the
/// fixture first. Claude itself (`/Applications/Claude.app`) is only read, for the launcher icon.
@MainActor
@Suite struct FixtureRoundTripTests {
    nonisolated static let environment = ProcessInfo.processInfo.environment

    @Test(.enabled(if: environment["CLAUDE_ACCOUNTS_FIXTURE_ROOT"] != nil && environment["CLAUDE_ACCOUNTS_BUILD_DIR"] != nil))
    func fixtureAddAndRemoveTest3() async throws {
        let root = URL(fileURLWithPath: try #require(Self.environment["CLAUDE_ACCOUNTS_FIXTURE_ROOT"]), isDirectory: true)
        let build = URL(fileURLWithPath: try #require(Self.environment["CLAUDE_ACCOUNTS_BUILD_DIR"]), isDirectory: true)
        var deps = AppDependencies.live(environment: [
            Paths.supportOverrideKey: root.appendingPathComponent("support").path,
            Paths.homeOverrideKey: root.appendingPathComponent("home").path,
            RunnerContext.trashDirKey: root.appendingPathComponent("trash").path,
            RunnerContext.fakePsFileKey: root.appendingPathComponent("ps.txt").path,
        ])
        for path in [deps.context.home.path, deps.context.supportDir.path, deps.zshrc.path, deps.zshrcBackupDir.path,
                     deps.launcherLocator.applicationsFolder.path] {
            try #require(path.hasPrefix(root.path + "/"), "\(path) is inside the fixture")
        }
        let remover = deps.context.remover
        let engine = build.appendingPathComponent("claude-accounts")
        deps.enginePath = engine.path
        deps.launcherBuilder = LauncherBuilding { account, folder in
            try buildLauncher(
                for: account, templateBinary: build.appendingPathComponent("ClaudeLauncher"), engine: engine,
                claudeApp: URL(fileURLWithPath: "/Applications/Claude.app", isDirectory: true), into: folder, remover: remover
            )
        }

        let add = AddAccountModel(dependencies: deps)
        await add.load()
        add.label = "Test 3"
        await add.showPreview()
        let plan = try #require(add.plan, "preview: \(add.refusal ?? "-")")
        print("PREVIEW cli=\(plan.cliFolder) data=\(plan.dataFolder) launcher=\(plan.launcherPath) alias=\(plan.aliasName)")
        for line in plan.aliasDiff where line.kind != .same { print("PREVIEW diff \(line.marked)") }
        await add.create()
        print("CREATE step=\(add.step) error=\(add.error ?? "-")")
        for line in add.log { print("CREATE \(line)") }
        #expect(add.step == .aliasReview)
        await add.applyAlias()
        #expect(add.step == .done)
        print("ALIAS applied=\(String(describing: add.aliasApplied)) \(add.finishText)")
        #expect(FileManager.default.fileExists(atPath: plan.launcherPath))
        #expect(launcherNeedsRepair(URL(fileURLWithPath: plan.launcherPath)) == false)

        let remove = RemoveAccountModel(dependencies: deps, accountId: plan.account.id)
        await remove.load()
        let removal = try #require(remove.plan)
        print("REMOVE plan launcher=\(removal.launcher ?? "-") links=\(removal.cliLinks) own=\(removal.cliOwnItems) data=\(removal.dataFolder ?? removal.dataNote ?? "-")")
        remove.alsoTrashData = true
        await remove.removeAccount()
        for line in remove.log { print("REMOVE \(line)") }
        print("REMOVE finished=\(remove.isFinished) error=\(remove.error ?? "-")")
        #expect(remove.isFinished)
        #expect(remove.error == nil)
    }
}
