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
}
