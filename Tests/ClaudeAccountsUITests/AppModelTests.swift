import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

@MainActor
@Suite struct AppModelTests {
    @Test func refreshMarksRunningCopy() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let lister = ProbeLister([
            "1 /usr/sbin/cfprefsd",
            box.processLine(for: box.beta),
            "43 /Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper --type=renderer --user-data-dir=\(box.alphaData.path)",
        ])
        let model = AppModel(dependencies: box.dependencies(lister: lister))

        await model.refresh()

        #expect(model.loadState == .ready)
        #expect(model.accounts.map(\.id) == ["alpha", "beta"])
        #expect(model.status["beta"]?.desktopRunning == true)
        #expect(model.status["alpha"]?.desktopRunning == false)

        lister.set(["1 /usr/sbin/cfprefsd"])
        await model.refresh()
        #expect(model.status["beta"]?.desktopRunning == false)
    }

    @Test func staleWarningWhenOtherCopyHasNewerConversation() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        // The same session in both copies; Alpha continued it, so Beta points at an older conversation.
        try box.addSession("s1", to: box.alphaSessions, activity: 2_000, cli: "cli-new")
        try box.addSession("s1", to: box.betaSessions, activity: 1_000, cli: "cli-old")
        let model = AppModel(dependencies: box.dependencies())

        await model.refresh()

        #expect(model.status["beta"]?.staleWarning == true)
        #expect(model.status["alpha"]?.staleWarning == false)
    }

    @Test func staleWarningWhenOtherCopyHasAdditionalSession() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        try box.addSession("s1", to: box.betaSessions)
        try box.addSession("s2", to: box.betaSessions)
        let model = AppModel(dependencies: box.dependencies())

        await model.refresh()

        #expect(model.status["alpha"]?.staleWarning == true)
        #expect(model.status["beta"]?.staleWarning == false)
    }

    @Test func noStaleWarningWhenCopiesMatch() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        try box.addSession("s1", to: box.betaSessions)
        let model = AppModel(dependencies: box.dependencies())

        await model.refresh()

        #expect(model.status["alpha"]?.staleWarning == false)
        #expect(model.status["beta"]?.staleWarning == false)
    }

    @Test func guardFailureSetsGuardOKFalse() async throws {
        // Beta is signed in but has no claude_desktop_config.json, which the guard reports as a problem.
        let box = try UIBox(betaLayout: false)
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())

        await model.refresh()

        #expect(model.status["beta"]?.guardOK == false)
        #expect(model.status["alpha"]?.guardOK == true)
        #expect(model.reports["beta"]?.problems.isEmpty == false)
    }

    /// Final review I3: the first run shows the old list read only and writes nothing until the owner imports it.
    @Test func firstRunShowsLegacyCopiesReadOnlyAndWritesNothing() async throws {
        let box = try UIBox(writeConfig: false)
        defer { box.cleanup() }
        let legacy = box.root.appendingPathComponent("copies.json")
        try UIBox.writeJSON([
            "copies": [
                ["name": "Main", "default": true, "data": box.alphaData.path],
                ["name": "Second", "default": false, "data": "~/Second", "layoutFrom": "Main"],
            ],
        ], to: legacy)
        let model = AppModel(dependencies: box.dependencies(legacyCopies: legacy))

        await model.refresh()

        #expect(model.loadState == .ready)
        #expect(model.legacyImportPending == true)
        #expect(model.accounts.map(\.label) == ["Main", "Second"])
        #expect(model.accounts.last?.dataDir == box.home.appendingPathComponent("Second").path)
        #expect(!FileManager.default.fileExists(atPath: box.configURL.path))
        // Every write in the window is refused until the import.
        #expect(model.writeGate.busyReason?.contains("Set up the app first") == true)
        var ran = false
        let refused = await model.writeGate.perform("Syncing") { ran = true }
        #expect(refused != nil)
        #expect(ran == false)
        await model.refresh()
        #expect(!FileManager.default.fileExists(atPath: box.configURL.path))
    }

    @Test func importingTheLegacySetupPreviewsFirstThenWritesTheConfig() async throws {
        let box = try UIBox(writeConfig: false)
        defer { box.cleanup() }
        let legacy = box.root.appendingPathComponent("copies.json")
        try UIBox.writeJSON(["copies": [["name": "Main", "default": true, "data": box.alphaData.path]]], to: legacy)
        var dependencies = box.dependencies(legacyCopies: legacy)
        // A stable engine link, as install-cli leaves it.
        let bin = box.home.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let engine = bin.appendingPathComponent("claude-accounts")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: engine)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.path)
        dependencies.context.binDir = bin
        let model = AppModel(dependencies: dependencies)
        await model.refresh()
        #expect(model.legacyImportPending)

        // Confirming without a preview does nothing.
        await model.confirmLegacyImport()
        #expect(!FileManager.default.fileExists(atPath: box.configURL.path))

        await model.previewLegacyImport()
        let preview = try #require(model.legacyImportPreview)
        #expect(preview.contains { $0.contains("would create \(box.configURL.path)") })
        #expect(!FileManager.default.fileExists(atPath: box.configURL.path))

        await model.confirmLegacyImport()
        #expect(model.legacyImportPreview == nil)
        #expect(try loadConfig(at: box.configURL).enginePath == engine.path)
        #expect(model.legacyImportPending == false)
        #expect(model.writeGate.busyReason == nil)
        #expect(model.legacyImportFailed == false)
        #expect(model.legacyImportMessage == "\(Brand.productName) is set up.")
    }

    @Test func emptyStateWhenNoConfig() async throws {
        let box = try UIBox(writeConfig: false)
        defer { box.cleanup() }
        let missing = box.root.appendingPathComponent("no-copies.json")
        let model = AppModel(dependencies: box.dependencies(legacyCopies: missing))

        await model.refresh()

        #expect(model.loadState == .empty)
        #expect(model.accounts.isEmpty)
        #expect(model.status.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: box.configURL.path))
    }

    @Test func unreadableConfigIsReportedAndKept() async throws {
        let box = try UIBox(writeConfig: false)
        defer { box.cleanup() }
        try FileManager.default.createDirectory(at: box.support, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: box.configURL)
        let model = AppModel(dependencies: box.dependencies())

        await model.refresh()

        guard case .failed = model.loadState else {
            Issue.record("expected a failed load state, got \(model.loadState)")
            return
        }
        #expect(try String(contentsOf: box.configURL, encoding: .utf8) == "not json")
    }

    @Test func statusComputedOffMainActor() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let lister = ProbeLister()
        let model = AppModel(dependencies: box.dependencies(lister: lister))

        await model.refresh()

        #expect(lister.callCount > 0)
        #expect(lister.callsOnMainThread == 0)
    }

    @Test func refreshLoopStopsWhenInactive() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let ticker = ManualTicker()
        let model = AppModel(dependencies: box.dependencies(sleep: { try await ticker.sleep($0) }))

        model.setActive(true)
        #expect(model.isRefreshLoopRunning)
        try await waitUntil("first refresh, then asleep") { model.refreshCount >= 1 && ticker.waitingCount == 1 }

        let before = model.refreshCount
        ticker.tick()
        try await waitUntil("a refresh per tick") { model.refreshCount > before && ticker.waitingCount == 1 }

        model.setActive(false)
        #expect(!model.isRefreshLoopRunning)
        try await waitUntil("sleep cancelled") { ticker.waitingCount == 0 }
        let stopped = model.refreshCount
        ticker.tick()
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.refreshCount == stopped)

        // Active again starts a new loop with an immediate refresh.
        model.setActive(true)
        try await waitUntil("refresh on reactivation") { model.refreshCount > stopped }
        model.setActive(false)
    }

    @Test func lastChangeIsNewestBackupThatTouchedTheAccount() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.writeBackup(stamp: "20261201-101500", added: [box.betaSessions.appendingPathComponent("local_x.json").path])
        try box.writeBackup(stamp: "20261205-080000-sync", added: [box.betaSessions.appendingPathComponent("local_y.json").path])
        try box.writeBackup(stamp: "20261203-120000", added: [box.alphaSessions.appendingPathComponent("local_z.json").path])
        // A crashed run without a manifest and a stray file are ignored.
        try FileManager.default.createDirectory(
            at: box.backups.appendingPathComponent("20261209-000000"), withIntermediateDirectories: true
        )
        let model = AppModel(dependencies: box.dependencies())

        await model.refresh()

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let betaExpected = calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 8))
        let alphaExpected = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 12))
        #expect(model.status["beta"]?.lastSync == betaExpected)
        #expect(model.status["alpha"]?.lastSync == alphaExpected)
    }

    @Test func lastChangeIsNilWithoutBackups() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())

        await model.refresh()

        #expect(model.status["alpha"]?.lastSync == nil)
    }

    @Test func homeIsSelectedAfterLoad() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())

        await model.refresh()

        #expect(model.selection == .home)
        model.selection = .backups
        await model.refresh()
        #expect(model.selection == .backups)
    }

    @Test func defaultLegacyLocation() {
        let env = ["CLAUDE_ACCOUNTS_HOME_OVERRIDE": "/tmp/h"]
        #expect(AppDependencies.live(environment: env).context.legacyCopies?.path == "/tmp/h/Personal/Projects/ClaudeAccounts/copies.json")
        let named = env.merging(["CLAUDE_ACCOUNTS_LEGACY_COPIES": "/x/copies.json"]) { $1 }
        #expect(AppDependencies.live(environment: named).context.legacyCopies?.path == "/x/copies.json")
    }
}

@MainActor
@Suite struct RefreshCoalescingTests {
    @Test func rapidRefreshesRunAtMostTwoFullPasses() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let lister = GatedLister()
        let model = AppModel(dependencies: box.dependencies(lister: lister))

        lister.holdNextCall()
        let first = Task { await model.refresh() }
        try await waitUntil("first pass in flight") { lister.callCount == 1 }
        #expect(model.isRefreshing)
        await model.refresh()
        await model.refresh()
        // The data changes while the first pass is still running; the queued pass must see it.
        lister.set([box.processLine(for: box.beta)])
        lister.release()
        await first.value

        #expect(lister.callCount == 2)
        #expect(model.fullPassCount == 2)
        #expect(model.status["beta"]?.desktopRunning == true)
        #expect(!model.isRefreshing)
    }

    @Test func supersededRunningResultIsDropped() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let lister = GatedLister()
        let model = AppModel(dependencies: box.dependencies(lister: lister))
        await model.refresh()
        #expect(model.status["beta"]?.desktopRunning == false)

        lister.holdNextCall()
        let stale = Task { await model.refreshRunning() }
        try await waitUntil("running pass in flight") { lister.callCount == 2 }
        lister.set([box.processLine(for: box.beta)])
        await model.refresh()
        #expect(model.status["beta"]?.desktopRunning == true)

        // The held pass now reads a list where nothing runs. Its generation is old, so it must be dropped
        // (applied, it would flip Beta to closed and trigger another full pass).
        lister.set(["1 /usr/sbin/cfprefsd"])
        lister.release()
        await stale.value

        #expect(model.status["beta"]?.desktopRunning == true)
        #expect(lister.callCount == 3)
        #expect(model.fullPassCount == 2)
    }

    @Test func runningStateChangeTriggersFullPass() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let ticker = ManualTicker()
        let lister = ProbeLister()
        let model = AppModel(dependencies: box.dependencies(lister: lister, sleep: { try await ticker.sleep($0) }))

        model.setActive(true)
        try await waitUntil("first full pass, then asleep") { model.fullPassCount == 1 && ticker.waitingCount == 1 }

        ticker.tick()
        try await waitUntil("running-only pass, no change") { model.refreshCount == 2 && ticker.waitingCount == 1 }
        #expect(model.fullPassCount == 1)

        lister.set([box.processLine(for: box.beta)])
        ticker.tick()
        try await waitUntil("change detected, full pass") { model.fullPassCount == 2 && ticker.waitingCount == 1 }
        #expect(model.status["beta"]?.desktopRunning == true)
        model.setActive(false)
    }
}

@MainActor
@Suite struct UnknownStateTests {
    @Test func failedProcessListIsRunningUnverified() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies(lister: FailingLister()))

        await model.refresh()

        for id in ["alpha", "beta"] {
            #expect(model.status[id]?.desktopRunning == true)
            #expect(model.status[id]?.runningUnverified == true)
        }
        #expect(model.summary(id: "alpha")?.stateWord == "Open, not verified")
    }

    @Test func readableProcessListIsVerified() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())

        await model.refresh()

        #expect(model.status["alpha"]?.runningUnverified == false)
    }

    @Test func noStatusYetIsCheckingNotClosed() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())
        let account = AccountCopy(id: "alpha", label: "Alpha", badge: "A", isDefault: false, dataDir: "")

        #expect(model.summary(for: account).stateWord == "Checking")
        #expect(model.summary(for: account).lineText == "Reading the account")
        #expect(model.summary(for: account).isChecked == false)

        await model.refresh()
        let checked = try #require(model.summary(id: "alpha"))
        #expect(checked.isChecked)
        #expect(checked.isOpen == false)
    }

    @Test func sessionsFolderTildeUsesContextHome() async throws {
        let box = try UIBox(writeConfig: false)
        defer { box.cleanup() }
        var alpha = box.alpha
        alpha.sessionsDir = "~/alpha-sessions"
        try saveConfig(AppConfig(accounts: [alpha, box.beta]), to: box.configURL)
        let expanded = box.home.appendingPathComponent("alpha-sessions").path
        try box.writeBackup(stamp: "20261204-090000", added: [expanded + "/local_q.json"])
        let model = AppModel(dependencies: box.dependencies())

        await model.refresh()

        #expect(model.accounts.first?.sessionsDir == expanded)
        #expect(model.status["alpha"]?.lastSync != nil)
    }
}

@Suite struct AccountColorTests {
    private func account(_ id: String, main: Bool = false) -> AccountCopy {
        AccountCopy(id: id, label: id, badge: "X", isDefault: main, dataDir: "")
    }

    @Test func mainIsCobaltAndOthersAreStable() {
        #expect(AccountColor.resolve(for: account("personal", main: true)) == .cobalt)
        for id in ["a", "second", "third", "work", ""] {
            let color = AccountColor.resolve(for: account(id))
            #expect(color == AccountColor.resolve(for: account(id)))
            #expect(color != .cobalt)
        }
    }

    @Test func pickUsesFnv1aSoItSurvivesARelaunch() {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in "second".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        let others: [AccountColor] = [.jade, .violet, .rose, .graphite]
        #expect(AccountColor.resolve(for: account("second")) == others[Int(hash % 4)])
    }
}

@Suite struct SelectionTests {
    @Test func storageValueRoundTrips() {
        for selection in [Selection.home, .overview, .sessions, .backups, .settings, .project("Atlas"), .account("second"), .account("a:b")] {
            #expect(Selection(storageValue: selection.storageValue) == selection)
        }
        #expect(Selection(storageValue: "") == nil)
        #expect(Selection(storageValue: "account:") == nil)
        #expect(Selection(storageValue: "other") == nil)
    }

    @MainActor
    @Test func rememberedAccountThatIsGoneFallsBackToOverview() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())
        model.selection = .account("removed")

        await model.refresh()

        #expect(model.selection == .overview)
    }
}

/// Final review I2: an active override is shown in the window, never silent.
@MainActor
@Suite struct OverrideBannerTests {
    @Test func noBannerWithoutOverrides() throws {
        let box = try UIBox()
        defer { box.cleanup() }
        #expect(AppModel(dependencies: box.dependencies()).overrideBanner == nil)
    }

    @Test func bannerNamesEveryActiveOverride() throws {
        let box = try UIBox()
        defer { box.cleanup() }
        var dependencies = box.dependencies()
        dependencies.context.testingOverrides = [RunnerContext.fakePsFileKey, Paths.supportOverrideKey]
        let banner = try #require(AppModel(dependencies: dependencies).overrideBanner)
        #expect(banner.contains("CLAUDE_ACCOUNTS_FAKE_PS_FILE"))
        #expect(banner.contains("CLAUDE_ACCOUNTS_HOME"))
    }
}

/// Final review I5: the app's write gate also takes the lock shared with launchers and the terminal.
@MainActor
@Suite struct WriteGateLockTests {
    @Test func aWriteInAnotherProcessRefusesTheGate() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gate-lock-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let holder = Process()
        let ready = dir.appendingPathComponent("ready")
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
        holder.arguments = ["-k", dir.appendingPathComponent(writeLockFileName).path, "/bin/sh", "-c", "touch \"$0\"; sleep 30", ready.path]
        try holder.run()
        defer { if holder.isRunning { holder.terminate(); holder.waitUntilExit() } }
        try await waitUntil("lock held elsewhere") { FileManager.default.fileExists(atPath: ready.path) }

        let gate = WriteGate(lockDirectory: dir)
        var ran = false
        let refused = await gate.perform("Syncing Beta") { ran = true }
        #expect(ran == false)
        #expect(refused?.contains("another write is running") == true)
        #expect(gate.isHeld == false)

        holder.terminate()
        holder.waitUntilExit()
        let again = await gate.perform("Syncing Beta") { ran = true }
        #expect(again == nil)
        #expect(ran)
    }
}
