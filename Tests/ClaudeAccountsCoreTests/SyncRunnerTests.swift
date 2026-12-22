import Foundation
import Testing
@testable import ClaudeAccountsCore

private func runningLine(_ copy: AccountCopy) -> FixedLister {
    FixedLister(output: ["42 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=\(copy.dataDir)"])
}

private struct BrokenLister: ProcessLister {
    struct Failure: Error {}
    func lines() throws -> [String] { throw Failure() }
}

@Suite struct ArgumentParsingTests {
    @Test func parsesCommandsAndFlags() throws {
        #expect(try parseArguments(["list"]) == .list)
        #expect(try parseArguments(["guard"]) == .guardCheck(target: nil))
        #expect(try parseArguments(["guard", "--target", "beta"]) == .guardCheck(target: "beta"))
        #expect(try parseArguments(["sync"]) == .sync(SyncOptions()))
        #expect(try parseArguments(["sync", "--dry-run", "--layout", "--quiet", "--target", "b"])
            == .sync(SyncOptions(dryRun: true, layout: true, target: "b", quiet: true)))
        #expect(try parseArguments(["undo", "20261211-101010"]) == .undo(stamp: "20261211-101010"))
    }

    @Test func rejectsBadInput() {
        #expect(throws: UsageError.self) { try parseArguments([]) }
        #expect(throws: UsageError.self) { try parseArguments(["frobnicate"]) }
        #expect(throws: UsageError.self) { try parseArguments(["undo"]) }
        #expect(throws: UsageError.self) { try parseArguments(["undo", "a", "b"]) }
        #expect(throws: UsageError.self) { try parseArguments(["sync", "--target"]) }
        #expect(throws: UsageError.self) { try parseArguments(["sync", "--nope"]) }
        #expect(throws: UsageError.self) { try parseArguments(["list", "extra"]) }
    }
}

@Suite struct SyncRunnerTests {
    // MARK: config, list, guard

    @Test func listPrintsOneLinePerAccount() throws {
        let box = try RunnerBox(betaSignedIn: false)
        defer { box.cleanup() }
        let log = Collected()
        let code = runCommand(.list, context: box.context(lister: runningLine(box.alpha)), output: log.output)
        #expect(code == 0)
        #expect(log.out == [
            "alpha  Alpha  data=\(box.alphaData.path)  running=yes  signedIn=yes",
            "beta  Beta  data=\(box.betaData.path)  running=no  signedIn=no",
        ])
    }

    @Test func missingConfigIsAnError() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        var context = box.context()
        context.supportDir = box.root.appendingPathComponent("nowhere", isDirectory: true)
        let log = Collected()
        #expect(runCommand(.list, context: context, output: log.output) == 1)
        #expect(log.errText.contains("config.json"))
    }

    @Test func importsLegacyCopiesWhenConfigIsMissing() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        let legacy = box.root.appendingPathComponent("copies.json")
        let body = #"{"copies":[{"name":"Main","default":true,"data":"~/Library/Application Support/Claude"}]}"#
        try Data(body.utf8).write(to: legacy)
        var context = box.context()
        context.supportDir = box.root.appendingPathComponent("fresh-support", isDirectory: true)
        context.legacyCopies = legacy
        let log = Collected()
        #expect(runCommand(.list, context: context, output: log.output) == 0)
        #expect(log.out.count == 1)
        #expect(log.out[0].hasPrefix("main  Main  data=\(box.home.path)/Library/Application Support/Claude  "))
        // The import is in memory only: nothing is written into the support folder.
        #expect(!FileManager.default.fileExists(atPath: context.supportDir.path))
    }

    @Test func guardReportsAndExitsZeroWhenSessionsAreFine() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let log = Collected()
        #expect(runCommand(.guardCheck(target: nil), context: box.context(), output: log.output) == 0)
        #expect(log.outText.contains("Alpha"))
        #expect(log.outText.contains("Beta"))
    }

    @Test func guardExitsTwoWhenRecordsAreBroken() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try Data(#"{"sessionId":"local_bad"}"#.utf8).write(to: box.betaSessions.appendingPathComponent("local_bad.json"))
        let log = Collected()
        #expect(runCommand(.guardCheck(target: nil), context: box.context(), output: log.output) == 2)
        #expect(log.outText.contains("cliSessionId"))
        // Only the broken copy is looked at when targeted.
        let ok = Collected()
        #expect(runCommand(.guardCheck(target: "alpha"), context: box.context(), output: ok.output) == 0)
        #expect(!ok.outText.contains("Beta"))
    }

    @Test func guardWithUnknownTargetIsAnError() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        let log = Collected()
        #expect(runCommand(.guardCheck(target: "nobody"), context: box.context(), output: log.output) == 1)
        #expect(log.errText.contains("nobody"))
    }

    // MARK: sessions

    @Test func dryRunWritesNothingAndSaysWhatWouldHappen() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        try box.addSession("two", to: box.alphaSessions)
        let log = Collected()
        let code = runCommand(.sync(SyncOptions(dryRun: true)), context: box.context(), output: log.output)
        #expect(code == 0)
        #expect(log.out.contains("Alpha -> Beta: 2 to add, 0 to refresh"))
        #expect(try box.names(in: box.betaSessions).isEmpty)
        #expect(box.backupFolders().isEmpty)
        #expect(!log.outText.contains("Undo with"))
    }

    @Test func dryRunMarksARunningDestination() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let log = Collected()
        let code = runCommand(
            .sync(SyncOptions(dryRun: true)), context: box.context(lister: runningLine(box.beta)), output: log.output
        )
        #expect(code == 0)
        #expect(log.out.contains("Alpha -> Beta: 1 to add, 0 to refresh (running now, a real run would skip it)"))
    }

    @Test func realRunWritesBacksUpAndNamesTheUndoStamp() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let log = Collected()
        let code = runCommand(.sync(SyncOptions()), context: box.context(), output: log.output)
        #expect(code == 0)
        #expect(try box.names(in: box.betaSessions) == ["local_one.json"])
        let folders = box.backupFolders()
        #expect(folders.count == 1)
        #expect(log.out.contains("Alpha -> Beta: 1 to add, 0 to refresh"))
        let last = try #require(log.out.last)
        #expect(last == "done: 1 written, 0 failed. Undo with: claude-accounts undo \(folders[0])")
    }

    @Test func realRunThatWritesNothingCreatesNoBackupFolder() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        // Nothing to sync in either direction.
        let log = Collected()
        #expect(runCommand(.sync(SyncOptions()), context: box.context(), output: log.output) == 0)
        #expect(box.backupFolders().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: box.backups.path))
        #expect(!log.outText.contains("Undo with"))
    }

    @Test func alreadyMirroredRunCreatesNoBackupFolder() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        #expect(runCommand(.sync(SyncOptions()), context: box.context(), output: Collected().output) == 0)
        let before = box.backupFolders()
        #expect(runCommand(.sync(SyncOptions()), context: box.context(), output: Collected().output) == 0)
        #expect(box.backupFolders() == before)
    }

    @Test func runningDestinationIsSkippedNotAnError() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let log = Collected()
        let code = runCommand(.sync(SyncOptions()), context: box.context(lister: runningLine(box.beta)), output: log.output)
        #expect(code == 0)
        #expect(log.outText.contains("skipped, Beta is running"))
        #expect(try box.names(in: box.betaSessions).isEmpty)
        #expect(box.backupFolders().isEmpty)
    }

    @Test func syncsBothDirections() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        try box.addSession("two", to: box.betaSessions)
        #expect(runCommand(.sync(SyncOptions()), context: box.context(), output: Collected().output) == 0)
        #expect(try box.names(in: box.betaSessions) == ["local_one.json", "local_two.json"])
        #expect(try box.names(in: box.alphaSessions) == ["local_one.json", "local_two.json"])
        // One backup folder for the whole run.
        #expect(box.backupFolders().count == 1)
    }

    @Test func targetRestrictsTheDestination() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        try box.addSession("two", to: box.betaSessions)
        #expect(runCommand(.sync(SyncOptions(target: "BETA")), context: box.context(), output: Collected().output) == 0)
        #expect(try box.names(in: box.betaSessions) == ["local_one.json", "local_two.json"])
        #expect(try box.names(in: box.alphaSessions) == ["local_one.json"])
    }

    @Test func unknownTargetIsAnError() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        let log = Collected()
        #expect(runCommand(.sync(SyncOptions(target: "nobody")), context: box.context(), output: log.output) == 1)
        #expect(log.errText.contains("nobody"))
    }

    @Test func quietPrintsNothingOnSuccess() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let log = Collected()
        #expect(runCommand(.sync(SyncOptions(quiet: true)), context: box.context(), output: log.output) == 0)
        #expect(log.out.isEmpty)
        #expect(log.err.isEmpty)
        #expect(try box.names(in: box.betaSessions) == ["local_one.json"])
    }

    @Test func brokenDestinationRecordsAreARefusalButTheOtherDirectionStillRuns() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        // Beta has one fine record and one broken one: it fails the sessions check as destination and as source.
        try box.addSession("fine", to: box.betaSessions)
        try Data(#"{"sessionId":"local_bad"}"#.utf8).write(to: box.betaSessions.appendingPathComponent("local_bad.json"))
        let log = Collected()
        let code = runCommand(.sync(SyncOptions()), context: box.context(), output: log.output)
        #expect(code == 2)
        #expect(log.errText.contains("Beta"))
        #expect(try box.names(in: box.betaSessions).contains("local_one.json") == false)
        #expect(box.backupFolders().isEmpty)
    }

    @Test func unsignedDestinationIsSkippedUnlessTargeted() throws {
        let box = try RunnerBox(betaSignedIn: false)
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let log = Collected()
        #expect(runCommand(.sync(SyncOptions()), context: box.context(), output: log.output) == 0)
        #expect(log.outText.contains("Beta is not signed in yet"))

        let targeted = Collected()
        #expect(runCommand(.sync(SyncOptions(target: "beta")), context: box.context(), output: targeted.output) == 2)
        #expect(targeted.errText.contains("Beta is not signed in yet"))
    }

    @Test func refreshesAreReportedAndApplied() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions, activity: 5_000, cli: "cli-new")
        try box.addSession("one", to: box.betaSessions, activity: 1_000, cli: "cli-old")
        let log = Collected()
        #expect(runCommand(.sync(SyncOptions()), context: box.context(), output: log.output) == 0)
        #expect(log.out.contains("Alpha -> Beta: 0 to add, 1 to refresh"))
        let refreshed = try RunnerBox.readJSON(box.betaSessions.appendingPathComponent("local_one.json"))
        #expect(refreshed["cliSessionId"] as? String == "cli-new")
    }

    // MARK: layout

    @Test func layoutDryRunPrintsThePlanAndWritesNothing() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        try box.addSession("two", to: box.alphaSessions)
        let before = try Data(contentsOf: box.betaConfig)
        let log = Collected()
        let code = runCommand(.sync(SyncOptions(dryRun: true, layout: true, target: "beta")), context: box.context(), output: log.output)
        #expect(code == 0)
        // The mirrored ids include the sessions the planned sync would add.
        let line = try #require(log.out.first { $0.hasPrefix("Alpha -> Beta layout:") })
        #expect(line.hasPrefix("Alpha -> Beta layout: 1 assignments changed, 1 pins added, "))
        #expect(line.hasSuffix("missing sections: Gone"))
        #expect(try Data(contentsOf: box.betaConfig) == before)
        #expect(box.backupFolders().isEmpty)
    }

    @Test func layoutRealRunAppliesAssignmentsInOneBackup() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let log = Collected()
        #expect(runCommand(.sync(SyncOptions(layout: true, target: "beta")), context: box.context(), output: log.output) == 0)
        #expect(try box.betaAssignments()["code:local_one"] == "cg-b-work")
        #expect(box.backupFolders().count == 1)
        #expect(try #require(log.out.last).hasPrefix("done: 2 written, 0 failed. Undo with: claude-accounts undo "))
    }

    @Test func layoutDoesNotRunWithoutTheFlagOrAutoSetting() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let log = Collected()
        #expect(runCommand(.sync(SyncOptions()), context: box.context(), output: log.output) == 0)
        #expect(try box.betaAssignments().isEmpty)
        #expect(!log.outText.contains("layout:"))
    }

    @Test func layoutAutoRunsForTheNamedSourceOnly() throws {
        let box = try RunnerBox(betaLayoutAuto: true)
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        #expect(runCommand(.sync(SyncOptions()), context: box.context(), output: Collected().output) == 0)
        #expect(try box.betaAssignments()["code:local_one"] == "cg-b-work")
    }

    @Test func layoutAutoIgnoresAnotherSource() throws {
        var box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        box.beta.layoutAuto = true
        box.beta.layoutFrom = "Somebody Else"
        try saveConfig(AppConfig(accounts: [box.alpha, box.beta]), to: box.support.appendingPathComponent("config.json"))
        #expect(runCommand(.sync(SyncOptions()), context: box.context(), output: Collected().output) == 0)
        #expect(try box.betaAssignments().isEmpty)
    }

    @Test func layoutAutoMatchesLabelCaseInsensitively() throws {
        var box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        box.beta.layoutAuto = true
        box.beta.layoutFrom = "ALPHA"
        try saveConfig(AppConfig(accounts: [box.alpha, box.beta]), to: box.support.appendingPathComponent("config.json"))
        #expect(runCommand(.sync(SyncOptions()), context: box.context(), output: Collected().output) == 0)
        #expect(try box.betaAssignments()["code:local_one"] == "cg-b-work")
    }

    @Test func unknownLayoutIsARefusalButSessionsStillSync() throws {
        // No claude_desktop_config.json in either copy: the layout check fails.
        let box = try RunnerBox(withLayout: false)
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let log = Collected()
        let code = runCommand(.sync(SyncOptions(layout: true, target: "beta")), context: box.context(), output: log.output)
        #expect(code == 2)
        #expect(log.errText.contains("layout"))
        #expect(try box.names(in: box.betaSessions) == ["local_one.json"])
    }

    @Test func layoutIntoARunningDestinationIsSkipped() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let before = try Data(contentsOf: box.betaConfig)
        let log = Collected()
        let code = runCommand(.sync(SyncOptions(layout: true, target: "beta")), context: box.context(lister: runningLine(box.beta)), output: log.output)
        #expect(code == 0)
        #expect(try Data(contentsOf: box.betaConfig) == before)
        #expect(log.outText.contains("layout: skipped, Beta is running"))
    }

    @Test func layoutFromOnTheDestinationGivesOneDirectionOnly() throws {
        let box = try RunnerBox(betaLayoutFrom: "Alpha")
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        try box.addSession("two", to: box.betaSessions)
        let log = Collected()
        let code = runCommand(.sync(SyncOptions(dryRun: true, layout: true)), context: box.context(), output: log.output)
        #expect(code == 0)
        let layoutLines = log.out.filter { $0.contains(" layout: ") }
        #expect(layoutLines.count == 1)
        #expect(layoutLines.first?.hasPrefix("Alpha -> Beta layout:") == true)
        #expect(!log.outText.contains("no direction chosen"))
    }

    @Test func layoutFromWithoutTheFlagOrAutoDoesNothing() throws {
        let box = try RunnerBox(betaLayoutFrom: "Alpha")
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let log = Collected()
        #expect(runCommand(.sync(SyncOptions(dryRun: true)), context: box.context(), output: log.output) == 0)
        #expect(!log.outText.contains(" layout: "))
    }

    @Test func layoutFlagWithoutDirectionPrintsANoteAndRunsNothing() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let log = Collected()
        let code = runCommand(.sync(SyncOptions(layout: true)), context: box.context(), output: log.output)
        #expect(code == 0)
        #expect(log.out.filter { $0.contains("no direction chosen") }
            == ["layout: no direction chosen, set layoutFrom or pass --target"])
        #expect(!log.out.contains { $0.contains(" layout: ") && $0.contains("->") })
        #expect(try box.betaAssignments().isEmpty)
        // Sessions still sync.
        #expect(try box.names(in: box.betaSessions) == ["local_one.json"])
    }

    @Test func layoutFlagWithTargetRunsFromEveryOtherAccount() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let log = Collected()
        #expect(runCommand(.sync(SyncOptions(dryRun: true, layout: true, target: "beta")), context: box.context(), output: log.output) == 0)
        #expect(log.out.contains { $0.hasPrefix("Alpha -> Beta layout:") })
        #expect(!log.outText.contains("no direction chosen"))
    }

    @Test func layoutFromNamingAnotherAccountNeverGetsLayoutFromThisSource() throws {
        // Three accounts; Gamma takes its layout from Beta, so Alpha must not be a layout source for Gamma.
        let box = try RunnerBox(betaLayoutFrom: "Alpha")
        defer { box.cleanup() }
        let gammaData = box.root.appendingPathComponent("Gamma", isDirectory: true)
        let gammaSessions = gammaData.appendingPathComponent("claude-code-sessions/accG/org", isDirectory: true)
        try FileManager.default.createDirectory(at: gammaSessions, withIntermediateDirectories: true)
        try RunnerBox.writeJSON(
            RunnerBox.destinationLayout(account: "accG"), to: gammaData.appendingPathComponent("claude_desktop_config.json")
        )
        var gamma = AccountCopy(id: "gamma", label: "Gamma", badge: "G", isDefault: false, dataDir: gammaData.path)
        gamma.layoutFrom = "beta"
        var alpha = box.alpha
        alpha.layoutFrom = nil
        var beta = box.beta
        beta.layoutFrom = nil
        try saveConfig(AppConfig(accounts: [alpha, beta, gamma]), to: box.support.appendingPathComponent("config.json"))
        try box.addSession("one", to: box.alphaSessions)
        try box.addSession("two", to: box.betaSessions)

        let log = Collected()
        let code = runCommand(.sync(SyncOptions(dryRun: true, layout: true)), context: box.context(), output: log.output)
        #expect(code == 0)
        let layoutLines = log.out.filter { $0.contains(" layout: ") }
        #expect(layoutLines.count == 1)
        #expect(layoutLines.first?.hasPrefix("Beta -> Gamma layout:") == true)
    }

    @Test func unreadableProcessListIsAnErrorNotARunningCopy() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let log = Collected()
        let code = runCommand(.sync(SyncOptions()), context: box.context(lister: BrokenLister()), output: log.output)
        #expect(code == 1)
        #expect(log.errText.contains("cannot tell whether Beta is running, skipped"))
        #expect(!log.outText.contains("skipped, Beta is running"))
        #expect(try box.names(in: box.betaSessions).isEmpty)
        #expect(box.backupFolders().isEmpty)
    }

    @Test func unreadableProcessListBlocksLayoutToo() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        let before = try Data(contentsOf: box.betaConfig)
        try box.addSession("one", to: box.alphaSessions)
        // The session add is skipped as well; nothing is written anywhere.
        let log = Collected()
        let code = runCommand(
            .sync(SyncOptions(layout: true, target: "beta")), context: box.context(lister: BrokenLister()), output: log.output
        )
        #expect(code == 1)
        #expect(log.errText.contains("layout: cannot tell whether Beta is running, skipped"))
        #expect(try Data(contentsOf: box.betaConfig) == before)
        #expect(box.backupFolders().isEmpty)
    }

    @Test func dryRunWithUnreadableProcessListSaysSo() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let log = Collected()
        let code = runCommand(.sync(SyncOptions(dryRun: true)), context: box.context(lister: BrokenLister()), output: log.output)
        #expect(code == 0)
        #expect(log.outText.contains("cannot tell whether Beta is running, a real run would skip it"))
    }

    @Test func testingOverridesAreWarnedAboutOnStderr() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        var context = box.context()
        context.testingOverrides = [RunnerContext.fakePsFileKey, RunnerContext.trashDirKey]
        let log = Collected()
        #expect(runCommand(.list, context: context, output: log.output) == 0)
        #expect(log.err == [
            "warning: testing override CLAUDE_ACCOUNTS_FAKE_PS_FILE is active",
            "warning: testing override CLAUDE_ACCOUNTS_TRASH_DIR is active",
        ])
        #expect(!log.outText.contains("warning"))
    }

    // MARK: undo

    @Test func undoRestoresARealRun() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let configBefore = try Data(contentsOf: box.betaConfig)
        #expect(runCommand(.sync(SyncOptions(layout: true, target: "beta")), context: box.context(), output: Collected().output) == 0)
        let folder = try #require(box.backupFolders().first)

        let trashed = Trashed()
        let log = Collected()
        let code = runCommand(.undo(stamp: folder), context: box.context(trashed: trashed), output: log.output)
        #expect(code == 0)
        #expect(try box.names(in: box.betaSessions).isEmpty)
        #expect(try Data(contentsOf: box.betaConfig) == configBefore)
        #expect(log.outText.contains("removed 1"))
        #expect(log.outText.contains("restored 1"))
    }

    @Test func undoWithUnknownStampIsAnError() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        let log = Collected()
        #expect(runCommand(.undo(stamp: "19990101-000000"), context: box.context(), output: log.output) == 1)
        #expect(!log.err.isEmpty)
    }

    @Test func undoRefusesWhileACopyIsRunning() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        #expect(runCommand(.sync(SyncOptions()), context: box.context(), output: Collected().output) == 0)
        let folder = try #require(box.backupFolders().first)
        let log = Collected()
        #expect(runCommand(.undo(stamp: folder), context: box.context(lister: runningLine(box.beta)), output: log.output) == 1)
        #expect(try box.names(in: box.betaSessions) == ["local_one.json"])
    }
}

@Suite struct EnvironmentContextTests {
    @Test func fakePsFileFeedsTheLister() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("fake-ps-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("1 /sbin/launchd\n42 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=/x/y\n".utf8).write(to: file)
        let context = RunnerContext.fromEnvironment([RunnerContext.fakePsFileKey: file.path])
        let lines = try context.lister.lines()
        #expect(lines.count == 2)
        #expect(RunningCopies(lister: context.lister).isRunning(
            AccountCopy(id: "x", label: "X", badge: "X", isDefault: false, dataDir: "/x/y")
        ))
    }

    @Test func unreadableFakePsFileFailsClosed() {
        let context = RunnerContext.fromEnvironment([RunnerContext.fakePsFileKey: "/no/such/file-\(UUID().uuidString)"])
        #expect(RunningCopies(lister: context.lister).isRunning(
            AccountCopy(id: "x", label: "X", badge: "X", isDefault: false, dataDir: "/x/y")
        ))
    }

    @Test func noOverridesWhenNothingIsSet() {
        #expect(RunnerContext.fromEnvironment([:]).testingOverrides.isEmpty)
        #expect(RunnerContext.fromEnvironment([RunnerContext.trashDirKey: ""]).testingOverrides.isEmpty)
    }

    /// Final review I2: the folder overrides still work in every build, but are announced like the others.
    @Test func folderOverridesAreAnnounced() {
        #expect(RunnerContext.fromEnvironment([Paths.homeOverrideKey: "/tmp/h"]).testingOverrides == [Paths.homeOverrideKey])
        #expect(RunnerContext.fromEnvironment([Paths.supportOverrideKey: "/tmp/s"]).testingOverrides == [Paths.supportOverrideKey])
    }

    /// Final review I2: a release build ignores the fake process list, fake trash and legacy list.
    @Test func releaseBuildsIgnoreTheTestingOnlyOverrides() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("fake-ps-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("1 /sbin/launchd\n".utf8).write(to: file)
        let context = RunnerContext.fromEnvironment([
            RunnerContext.fakePsFileKey: file.path, RunnerContext.trashDirKey: "/tmp/t",
            RunnerContext.legacyCopiesKey: "/tmp/copies.json", Paths.supportOverrideKey: "/tmp/s",
        ], allowTestingOverrides: false)
        #expect(context.lister is SystemProcessLister)
        #expect(context.legacyCopies == nil)
        #expect(context.testingOverrides == [Paths.supportOverrideKey])
        #expect(context.supportDir.path == "/tmp/s")
        #expect(RunnerContext.testingOverridesAllowed)
    }

    @Test func pathsFollowTheEnvironment() {
        let context = RunnerContext.fromEnvironment([
            Paths.homeOverrideKey: "/tmp/h", Paths.supportOverrideKey: "/tmp/s",
            RunnerContext.legacyCopiesKey: "/tmp/copies.json",
        ])
        #expect(context.home.path == "/tmp/h")
        #expect(context.supportDir.path == "/tmp/s")
        #expect(context.legacyCopies?.path == "/tmp/copies.json")
        #expect(context.testingOverrides == [Paths.supportOverrideKey, Paths.homeOverrideKey, RunnerContext.legacyCopiesKey])
    }
}
