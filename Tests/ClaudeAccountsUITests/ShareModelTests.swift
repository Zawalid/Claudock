import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

@MainActor
@Suite struct ShareModelTests {
    private func isLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    @Test func showsStatesAndHidesForDefaultAndNoCLIFolder() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let share = ShareModel(dependencies: box.dependencies())

        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])
        #expect(share.availability == .ready)
        #expect(share.state(of: .claudeMD) == .fresh)
        #expect(share.state(of: .agents) == .shared)
        #expect(share.state(of: .projects) == .absent)
        #expect(share.skills.map(\.item) == [.skill("one"), .skill("two")])
        #expect(share.state(of: .skill("one")) == .shared)

        await share.show(account: "alpha", accounts: [cli.alpha, cli.beta])
        #expect(share.availability == .defaultAccount)

        await share.show(account: "beta", accounts: [cli.alpha, box.beta])
        #expect(share.availability == .noCLIFolder)
    }

    @Test func shareIsHiddenWithoutCLIFolder() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let share = ShareModel(dependencies: box.dependencies())

        await share.show(account: "beta", accounts: [cli.alpha, box.beta])

        #expect(share.availability == .noCLIFolder)
        #expect(share.isSectionVisible == false)
        await share.show(account: "alpha", accounts: [cli.alpha, cli.beta])
        #expect(share.isSectionVisible == false)
        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])
        #expect(share.isSectionVisible)
    }

    @Test func messageFromAnotherAccountIsDropped() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let share = ShareModel(dependencies: box.dependencies())
        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])
        let gate = DispatchSemaphore(value: 0)
        let once = OnceFlag()
        share.beforeEachCopiedItem = { if once.first() { gate.wait() } }

        await share.requestSwitch(.agents, shared: false)
        let running = Task { await share.confirmPending() }
        try await waitUntil("copy started") { share.isSwitching && once.wasUsed }
        await share.show(account: "alpha", accounts: [cli.alpha, cli.beta])
        gate.signal()
        await running.value

        #expect(share.accountId == "alpha")
        #expect(share.message == nil)
    }

    @Test func switchToSharedMovesOwnItemThroughInjectedRemover() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let share = ShareModel(dependencies: box.dependencies())
        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])

        await share.requestSwitch(.claudeMD, shared: true)
        let pending = try #require(share.pending)
        #expect(pending.movesToTrash?.hasSuffix("CLAUDE.md") == true)
        #expect(pending.plan.steps.isEmpty == false)
        // Nothing happens before the confirmation.
        #expect(!isLink(cli.copy.appendingPathComponent("CLAUDE.md")))

        await share.confirmPending()

        #expect(isLink(cli.copy.appendingPathComponent("CLAUDE.md")))
        #expect(box.trashedNames() == ["CLAUDE.md"])
        #expect(share.state(of: .claudeMD) == .shared)
        #expect(share.pending == nil)
    }

    /// Final review I4: a Claude Code session on the account's CLI folder blocks the switch.
    @Test func aRunningCLISessionBlocksTheSwitch() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let lister = ProbeLister(["1 /sbin/launchd", "77 claude --resume HOME=\(box.home.path) PATH=/usr/bin CLAUDE_CONFIG_DIR=\(cli.copy.path)"])
        let share = ShareModel(dependencies: box.dependencies(lister: lister))
        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])

        await share.requestSwitch(.claudeMD, shared: true)
        #expect(share.pending?.title.isEmpty == false)
        await share.confirmPending()

        #expect(!isLink(cli.copy.appendingPathComponent("CLAUDE.md")))
        #expect(box.trashedNames().isEmpty)
        #expect(share.message?.contains("Claude Code") == true)
    }

    @Test func switchingToFreshRequiresConfirmation() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        // A sparse file bigger than the confirmation threshold.
        let big = cli.main.appendingPathComponent("agents/big.bin")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(largeSwitchBytes) + 1024)
        try handle.close()
        let share = ShareModel(dependencies: box.dependencies())
        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])

        await share.requestSwitch(.agents, shared: false)
        let pending = try #require(share.pending)
        #expect(pending.requiresExplicitConfirm)
        #expect(share.canConfirmPending == false)

        // Confirming without the explicit acknowledgement changes nothing.
        await share.confirmPending()
        #expect(isLink(cli.copy.appendingPathComponent("agents")))

        share.largeSwitchAcknowledged = true
        #expect(share.canConfirmPending)
        await share.confirmPending()

        #expect(!isLink(cli.copy.appendingPathComponent("agents")))
        #expect(share.state(of: .agents) == .fresh)
    }

    @Test func smallFreshSwitchNeedsNoAcknowledgement() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let share = ShareModel(dependencies: box.dependencies())
        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])

        await share.requestSwitch(.agents, shared: false)
        #expect(share.pending?.requiresExplicitConfirm == false)
        #expect(share.canConfirmPending)
    }

    @Test func cancelDuringFreshCopyLeavesTheLink() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        for index in 0..<5 {
            try Data("x".utf8).write(to: cli.main.appendingPathComponent("agents/a\(index).md"))
        }
        let share = ShareModel(dependencies: box.dependencies())
        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])
        let gate = DispatchSemaphore(value: 0)
        let once = OnceFlag()
        share.beforeEachCopiedItem = {
            if once.first() { gate.wait() }
        }

        await share.requestSwitch(.agents, shared: false)
        let running = Task { await share.confirmPending() }
        try await waitUntil("copy started") { share.isSwitching && once.wasUsed }
        share.cancelSwitch()
        gate.signal()
        await running.value

        #expect(isLink(cli.copy.appendingPathComponent("agents")))
        #expect(share.state(of: .agents) == .shared)
        #expect(share.message?.contains("cancelled") == true)
        #expect(share.isSwitching == false)
    }

    @Test func blockedPlanHasNoConfirm() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        // A skill of Beta's own that the main folder does not have: it cannot be shared.
        try FileManager.default.createDirectory(at: cli.copy.appendingPathComponent("skills/mine"), withIntermediateDirectories: true)
        let share = ShareModel(dependencies: box.dependencies())
        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])

        await share.requestSwitch(.skill("mine"), shared: true)

        let pending = try #require(share.pending)
        #expect(pending.plan.blockedReason != nil)
        #expect(share.canConfirmPending == false)
        await share.confirmPending()
        #expect(share.state(of: .skill("mine")) == .fresh)
    }

    @Test func linkAllSkillsLinksMissingOnes() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let share = ShareModel(dependencies: box.dependencies())
        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])
        #expect(share.state(of: .skill("two")) == .absent)

        await share.linkAllSkills()

        #expect(share.state(of: .skill("two")) == .shared)
        #expect(share.message?.contains("Linked 1") == true)
    }

    @Test func staleTempItemsAreListed() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let leftover = ".agents.copying-\(UUID().uuidString)"
        try FileManager.default.createDirectory(at: cli.copy.appendingPathComponent(leftover), withIntermediateDirectories: true)
        let share = ShareModel(dependencies: box.dependencies())

        await share.show(account: "beta", accounts: [cli.alpha, cli.beta])

        #expect(share.staleItems.map { ($0 as NSString).lastPathComponent } == [leftover])
    }
}

/// True on the first call only; thread-safe.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    var wasUsed: Bool { lock.withLock { used } }
    func first() -> Bool {
        lock.withLock {
            defer { used = true }
            return !used
        }
    }
}

@Suite struct LauncherLocatorTests {
    @Test func launcherStates() throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let apps = box.home.appendingPathComponent("Applications", isDirectory: true)
        let healthy = LauncherLocator(applicationsFolder: apps, needsRepair: { _ in false })
        let broken = LauncherLocator(applicationsFolder: apps, needsRepair: { _ in true })

        #expect(healthy.status(for: box.alpha) == .notApplicable)
        guard case .missing(let expected) = healthy.status(for: box.beta) else {
            Issue.record("expected missing")
            return
        }
        #expect(expected.hasSuffix("Applications/Claude – Beta.app"))
        #expect(healthy.status(for: box.beta).isLaunchable == false)

        let bundle = apps.appendingPathComponent("Claude – Beta.app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        #expect(healthy.status(for: box.beta) == .available(bundle))
        #expect(healthy.status(for: box.beta).isLaunchable)
        #expect(broken.status(for: box.beta) == .needsRepair(bundle))
        #expect(broken.status(for: box.beta).isLaunchable == false)
        #expect(broken.status(for: box.beta).help.isEmpty == false)
    }
}
