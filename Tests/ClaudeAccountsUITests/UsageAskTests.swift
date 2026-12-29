import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// Stands in for Claude Code and remembers what it was run with. No test runs the real one.
private final class FakeClaude: @unchecked Sendable {
    private let lock = NSLock()
    private var runs: [[String: String]] = []
    private var answer = ClaudeOutput(status: 0, text: report)

    /// No days in the resets, so they are always still to come.
    static let report = """
    Current session: 12% used · 2h 25m of 5h · resets 3:20pm (UTC)
    Current week (all models): 64% used · day 6 of 7 · resets 9am (UTC)
    """

    var environments: [[String: String]] { lock.withLock { runs } }
    func say(_ output: ClaudeOutput) { lock.withLock { answer = output } }

    var asker: UsageAsker {
        UsageAsker(findClaude: { _ in "/fake/claude" }, run: { _, environment in
            self.lock.withLock {
                self.runs.append(environment)
                return self.answer
            }
        })
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date()

    var now: Date { lock.withLock { time } }
    func pass(minutes: Double) { lock.withLock { time += minutes * 60 } }
}

@MainActor
private func signIn(_ folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"{"oauthAccount":{"emailAddress":"someone@example.com"}}"#.utf8).write(to: folder.appendingPathComponent(".claude.json"))
}

@MainActor
private func model(_ box: UIBox, _ asker: UsageAsker) async -> AppModel {
    var dependencies = box.dependencies()
    dependencies.usage = asker
    let model = AppModel(dependencies: dependencies)
    await model.refresh()
    return model
}

@MainActor
@Suite struct UsageAskTests {
    @Test func askingPutsFreshNumbersOnEveryCard() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let folders = try box.writeCLIFolders()
        try signIn(folders.main)
        try signIn(folders.copy)
        let claude = FakeClaude()
        let model = await model(box, claude.asker)

        await model.usageFiles.ask()

        for card in model.planCards {
            #expect(card.meters.map(\.percent) == [12, 64])
            #expect(card.meters.allSatisfy { $0.endsAt != nil })
            #expect(card.footnote == "Read just now" && !card.refreshFailed)
        }
        // The main account's Claude Code names no folder; the other one's does.
        #expect(Set(claude.environments.map { $0["CLAUDE_CONFIG_DIR"] ?? "" }) == ["", folders.copy.path])
        #expect(model.usageFiles.canAsk && model.limitsRefreshWords == "Refreshed just now")
    }

    @Test func anAccountNobodySignedInToIsNotRunAndSaysWhatToDo() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let folders = try box.writeCLIFolders()
        try signIn(folders.main)
        let claude = FakeClaude()
        let model = await model(box, claude.asker)

        await model.usageFiles.ask()

        #expect(claude.environments.count == 1)
        let beta = try #require(model.planCards.last)
        #expect(beta.refreshFailed)
        #expect(beta.footnote == "To refresh here, type claude-beta in Terminal and sign in once.")
    }

    @Test func aRunThatFailsSaysWhyAndKeepsWhatWasThere() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let folders = try box.writeCLIFolders()
        try signIn(folders.main)
        let claude = FakeClaude()
        let model = await model(box, claude.asker)
        await model.usageFiles.ask()

        claude.say(ClaudeOutput(status: nil, text: "It took too long and was stopped."))
        await model.usageFiles.ask()

        let alpha = try #require(model.planCards.first)
        #expect(alpha.meters.first?.percent == 12)
        #expect(alpha.refreshFailed)
        #expect(alpha.footnote == "Read just now. Refresh failed. It took too long and was stopped. Type claude in Terminal to check it.")
    }

    @Test func askingAgainSoonDoesNotRunItTwice() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let folders = try box.writeCLIFolders()
        try signIn(folders.main)
        let claude = FakeClaude()
        let model = await model(box, claude.asker)

        await model.usageFiles.ask()
        await model.usageFiles.ask(maxAge: 120)
        #expect(claude.environments.count == 1)
        await model.usageFiles.ask()
        #expect(claude.environments.count == 2)
    }

    @Test func aLaterReadOfTheOldSavedFileDoesNotUndoWhatWasAsked() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let folders = try box.writeCLIFolders()
        try signIn(folders.main)
        let hourAgo = Int(Date().addingTimeInterval(-3600).timeIntervalSince1970 * 1000)
        try Data(#"{"version":2,"samples":[{"t":\#(hourAgo),"org":"o","u":{"fh":99,"sd":60}}]}"#.utf8)
            .write(to: box.alphaData.appendingPathComponent("plan-usage-history.json"))
        let claude = FakeClaude()
        let model = await model(box, claude.asker)

        await model.usageFiles.ask()
        await model.usageFiles.reload()

        #expect(model.planCards.first?.meters.map(\.percent) == [12, 64])
    }

    @Test func openingThePanelAsks() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let folders = try box.writeCLIFolders()
        try signIn(folders.main)
        let claude = FakeClaude()
        let model = await model(box, claude.asker)

        await model.refreshForMenuBar(panelOpened: true)
        #expect(claude.environments.count == 1)
    }

    @Test func leftAloneItAsksEveryQuarterOfAnHour() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let folders = try box.writeCLIFolders()
        try signIn(folders.main)
        let claude = FakeClaude()
        let clock = TestClock()
        var dependencies = box.dependencies()
        dependencies.usage = claude.asker
        dependencies.now = { clock.now }
        let model = AppModel(dependencies: dependencies)

        // The first pass after a launch asks; then nothing until fifteen minutes have gone by.
        await model.refreshForMenuBar(panelOpened: false)
        #expect(claude.environments.count == 1)
        clock.pass(minutes: 14)
        await model.refreshForMenuBar(panelOpened: false)
        #expect(claude.environments.count == 1)
        clock.pass(minutes: 1)
        await model.refreshForMenuBar(panelOpened: false)
        #expect(claude.environments.count == 2)
    }

    @Test func closeToTheWarningLevelItAsksEveryFiveMinutes() async throws {
        let alertsBefore = UserDefaults.standard.object(forKey: LimitAlertPreference.key)
        let levelBefore = UserDefaults.standard.object(forKey: LimitAlertLevel.key)
        defer {
            for (key, value) in [(LimitAlertPreference.key, alertsBefore), (LimitAlertLevel.key, levelBefore)] {
                if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
        let box = try UIBox()
        defer { box.cleanup() }
        let folders = try box.writeCLIFolders()
        try signIn(folders.main)
        let claude = FakeClaude()
        let clock = TestClock()
        var dependencies = box.dependencies()
        dependencies.usage = claude.asker
        dependencies.now = { clock.now }
        let model = AppModel(dependencies: dependencies)
        let settings = model.workspace.settings
        settings.limitAlerts = true
        settings.limitWarnAt = 90

        // The week is at 64%, more than twenty points under the level: every quarter of an hour.
        await model.refreshForMenuBar(panelOpened: false)
        clock.pass(minutes: 5)
        await model.refreshForMenuBar(panelOpened: false)
        #expect(claude.environments.count == 1)

        // Within twenty points of it: every five minutes.
        settings.limitWarnAt = 80
        await model.refreshForMenuBar(panelOpened: false)
        #expect(claude.environments.count == 2)
        clock.pass(minutes: 4)
        await model.refreshForMenuBar(panelOpened: false)
        #expect(claude.environments.count == 2)
        clock.pass(minutes: 1)
        await model.refreshForMenuBar(panelOpened: false)
        #expect(claude.environments.count == 3)

        // With the alerts off there is nothing to be early for.
        settings.limitAlerts = false
        clock.pass(minutes: 5)
        await model.refreshForMenuBar(panelOpened: false)
        #expect(claude.environments.count == 3)
    }

    @Test func withoutClaudeCodeThereIsNothingToPressAndNothingSaid() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = await model(box, .none)

        await model.usageFiles.ask()

        #expect(!model.usageFiles.canAsk)
        #expect(model.planCards.allSatisfy { !$0.refreshFailed })
    }
}
