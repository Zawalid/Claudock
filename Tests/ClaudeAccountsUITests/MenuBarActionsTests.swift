import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

private final class Quits: @unchecked Sendable {
    private let lock = NSLock()
    private var pids: [Int32] = []
    func add(_ pid: Int32) { lock.withLock { pids.append(pid) } }
    var all: [Int32] { lock.withLock { pids } }
}

@MainActor
@Suite struct MenuBarActionsTests {
    private let claude = "/Applications/Claude.app/Contents/MacOS/Claude"

    @Test func quittingAsksOnlyThatAccountsClaude() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let alpha = "101 \(claude)"
        let beta = "202 \(claude) --user-data-dir=\(box.betaData.path)"
        let lister = ProbeLister([alpha, beta])
        let quits = Quits()
        var deps = box.dependencies(lister: lister, sleep: { _ in })
        deps.quitApplication = { pid in
            quits.add(pid)
            lister.set([alpha])
            return true
        }
        let model = AppModel(dependencies: deps)
        await model.refresh()
        #expect(model.isClaudeRunning("beta"))

        await model.quitClaude("beta")

        #expect(quits.all == [202])
        #expect(!model.isClaudeRunning("beta") && model.isClaudeRunning("alpha"))
    }

    @Test func theSkillsViewSwitchesASkillAndReadsItBack() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        await model.refreshMenuBarSkills()

        let row = try #require(model.menuBarSwitches(.skill, of: ["alpha"], matching: "one").first)
        #expect(row.isOn && row.accounts == ["alpha"])
        await model.flip(row, on: false)

        #expect(model.menuBarSwitches(.skill, of: ["alpha"], matching: "one").first?.isOn == false)
        #expect(readSkillsOff(for: cli.alpha, home: box.home) == ["one"])
        // Beta has its own settings, and was not asked about.
        #expect(readSkillsOff(for: cli.beta, home: box.home).isEmpty)
        #expect(model.menuBarSwitches(.skill, of: ["alpha", "beta"], matching: "one").first?.onIn == ["beta"])
    }

    /// Alpha is open and nearly out of its week; Beta is closed, can be opened, and has room.
    private func nearlyFull(_ box: UIBox) async throws -> AppModel {
        let cli = try box.writeCLIFolders()
        let id = "3F2504E0-4F89-11D3-9A0C-0305E82C3301"
        try FileManager.default.createDirectory(at: cli.main.appendingPathComponent("projects/p"), withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: cli.main.appendingPathComponent("projects/p/\(id).jsonl"))
        try UIBox.writeJSON(
            ["sessionId": "local_a", "cliSessionId": id, "cwd": box.home.path, "title": "Fix the cart", "isArchived": false, "lastActivityAt": 1_800_000_000_000],
            to: box.alphaSessions.appendingPathComponent("local_a.json")
        )
        let now = box.dependencies().now()
        for (folder, week) in [(box.alphaData, 94.0), (box.betaData, 42.0)] {
            try UIBox.writeJSON(
                ["version": 2, "samples": [["t": (now.timeIntervalSince1970 - 180) * 1000, "org": "o", "u": ["fh": 1, "sd": week]]]],
                to: folder.appendingPathComponent("plan-usage-history.json")
            )
        }
        try FileManager.default.createDirectory(
            at: box.applications.appendingPathComponent(try LauncherNaming.bundleName(label: "Beta")), withIntermediateDirectories: true
        )
        var deps = box.dependencies(
            lister: ProbeLister([box.processLine(for: box.alpha, pid: 7)]),
            launcherLocator: LauncherLocator(applicationsFolder: box.applications, needsRepair: { _ in false })
        )
        deps.desktop = DesktopLinker(installed: { _ in true }, openOnly: { _, _ in }, send: { _, _ in }, isReady: { _ in true }, activate: { _ in })
        let model = AppModel(dependencies: deps)
        await model.refresh()
        await model.usageFiles.reload()
        model.sessionFiles.defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)") ?? .standard
        await model.sessionFiles.reload()
        return model
    }

    @Test func theNumbersByTheIconFollowTheSetting() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = try await nearlyFull(box)
        // The open one, though the other has more room.
        #expect(model.menuBarNumbers == .init(account: "Alpha", five: 1, week: 94))
        model.workspace.settings.menuBarNumbers = "beta"
        #expect(model.menuBarNumbers == .init(account: "Beta", five: 1, week: 42))
        model.workspace.settings.menuBarNumbers = "off"
        #expect(model.menuBarNumbers == nil)
    }

    @Test func aNearlyFullAccountOffersTheOtherOne() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = try await nearlyFull(box)
        let move = try #require(model.menuBarMove(preferred: "alpha"))
        #expect(move.from == "alpha" && move.to == "beta" && move.possible)
        #expect(move.words == "Alpha has 6% of its week left. Beta has 58%.")
        // Already going to the one with room: nothing to say.
        #expect(model.menuBarMove(preferred: "beta") == nil)

        let session = try #require(model.menuBarRecent.first)
        #expect(model.resumeChoices(session).map(\.title) == ["Resume in Alpha", "Resume in Beta"])
        #expect(model.resumeChoices(session).map(\.possible) == [true, true])
    }

    @Test func theLookIsKeptAndAnythingUnknownStaysAsItComes() throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let file = box.root.appendingPathComponent("window-settings.json")
        try Data(#"{"openAt":"home","defaultAccount":"","readOnly":false,"menuBar":{"style":"bars","limits":"monthly","tokens":false}}"#.utf8).write(to: file)
        let settings = WindowSettings()
        settings.load(from: file)
        #expect(settings.menuBar.style == .bars && !settings.menuBar.tokens)
        #expect(settings.menuBar.limits == .both && settings.menuBar.sessions && settings.menuBar.sessionCount == 3)
        #expect(!settings.readOnly)

        settings.menuBar.countsLeft = true
        let again = WindowSettings()
        again.load(from: file)
        #expect(again.menuBar == settings.menuBar)
    }

    @Test func theIconIsAsWideAsWhatItSays() {
        let numbers = AppModel.MenuBarNumbers(account: "Alpha", five: 1, week: 94)
        func width(_ change: (inout MenuBarLook) -> Void) -> CGFloat {
            var look = MenuBarLook()
            change(&look)
            return MenuBarSpark.image(atLimit: false, numbers: numbers, look: look).size.width
        }
        #expect(MenuBarSpark.image(atLimit: false).size.width == 18)
        #expect(width { $0.style = .bars } == 44)
        // One line holds both side by side, so it is the widest.
        #expect(width { $0.style = .line } > width { _ in })
        #expect(width { $0.style = .line; $0.limits = .week } < width { $0.style = .line })
    }
}
