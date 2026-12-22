import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

@MainActor
@Suite struct RenameAccountModelTests {
    private func setup(
        running: (UIBox) -> [String] = { _ in ["1 /usr/sbin/cfprefsd"] }, builder: FakeLauncherBuilder = FakeLauncherBuilder()
    ) throws -> (UIBox, AppDependencies, URL, FakeLauncherBuilder) {
        let box = try UIBox()
        let apps = box.root.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        var deps = box.dependencies(lister: ProbeLister(running(box)), launcherLocator: LauncherLocator(applicationsFolder: apps, needsRepair: { _ in false }))
        deps.launcherBuilder = builder.building
        return (box, deps, apps, builder)
    }

    @Test func savingChangesTheListRebuildsTheLauncherAndTrashesTheOldOne() async throws {
        let (box, deps, apps, builder) = try setup()
        defer { box.cleanup() }
        let old = apps.appendingPathComponent(try LauncherNaming.bundleName(label: "Beta"), isDirectory: true)
        try writeLauncherPlist(accountId: "beta", in: old)
        let form = RenameAccountModel(account: box.beta, others: [box.alpha], dependencies: deps)
        form.label = "Studio"
        form.badge = "st"
        form.color = .rose

        await form.save()

        #expect(form.error == nil)
        #expect(form.savedMessage?.contains("Saved Studio") == true)
        let saved = try #require(try loadConfig(at: box.configURL).accounts.first { $0.id == "beta" })
        #expect(saved.label == "Studio" && saved.badge == "ST" && saved.color == "rose")
        #expect(builder.calls.map(\.account.label) == ["Studio"])
        #expect(builder.calls.first?.account.color == "rose")
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(box.trashedNames().contains(old.lastPathComponent))
    }

    @Test func anOpenAccountIsRefusedAndNothingChanges() async throws {
        let (box, deps, _, builder) = try setup(running: { ["42 \($0.betaDataPlaceholder)"] })
        defer { box.cleanup() }
        let before = try Data(contentsOf: box.configURL)
        let form = RenameAccountModel(account: box.beta, others: [box.alpha], dependencies: deps)
        form.label = "Studio"

        await form.save()

        #expect(form.savedMessage == nil)
        #expect(form.error?.contains("Quit Beta first") == true)
        #expect(builder.calls.isEmpty)
        #expect(try Data(contentsOf: box.configURL) == before)
    }

    @Test func aFailedBuildChangesNothing() async throws {
        let (box, deps, _, _) = try setup(builder: FakeLauncherBuilder(fails: true))
        defer { box.cleanup() }
        let before = try Data(contentsOf: box.configURL)
        let form = RenameAccountModel(account: box.beta, others: [box.alpha], dependencies: deps)
        form.label = "Studio"

        await form.save()

        #expect(form.savedMessage == nil)
        #expect(form.error?.contains("Nothing was changed") == true)
        #expect(try Data(contentsOf: box.configURL) == before)
    }

    @Test func aChangeOfCapitalsKeepsTheRebuiltLauncher() async throws {
        let (box, deps, apps, _) = try setup()
        defer { box.cleanup() }
        let old = apps.appendingPathComponent(try LauncherNaming.bundleName(label: "Beta"), isDirectory: true)
        try writeLauncherPlist(accountId: "beta", in: old)
        let form = RenameAccountModel(account: box.beta, others: [box.alpha], dependencies: deps)
        form.label = "BETA"

        await form.save()

        #expect(form.error == nil)
        let renamed = apps.appendingPathComponent(try LauncherNaming.bundleName(label: "BETA"), isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: renamed.path))
    }

    @Test func validationAndNoChange() throws {
        let (box, deps, _, _) = try setup()
        defer { box.cleanup() }
        let form = RenameAccountModel(account: box.beta, others: [box.alpha], dependencies: deps)
        #expect(form.saveDisabledReason == "Nothing has changed.")
        form.label = "alpha"
        #expect(form.validationMessage == "An account called alpha already exists.")
        form.label = "Beta"
        form.badge = "TOOL"
        #expect(form.validationMessage == "The badge is 1 to 3 letters or digits.")
        form.badge = "B2"
        #expect(form.validationMessage == nil)
        #expect(form.saveDisabledReason == nil)
    }

    @Test func theMainAccountCannotBeRenamed() throws {
        let (box, deps, _, _) = try setup()
        defer { box.cleanup() }
        let form = RenameAccountModel(account: box.alpha, others: [box.beta], dependencies: deps)
        #expect(form.nameIsLocked)
        #expect(form.lockedNameReason != nil)
    }
}

extension UIBox {
    /// A process line that makes the fake lister report Beta's data folder as in use.
    var betaDataPlaceholder: String { "/Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=\(betaData.path)" }
}
