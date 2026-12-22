import Foundation
import Testing
@testable import ClaudeAccountsCore

private final class BundleMarker {}

/// The built `claude-accounts` binary, which sits next to the test bundle in the build products folder.
private func binaryURL() throws -> URL {
    let products = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent()
    let binary = products.appendingPathComponent("claude-accounts")
    try #require(FileManager.default.isExecutableFile(atPath: binary.path), "no built binary at \(binary.path)")
    return binary
}

private struct CLIResult {
    var status: Int32
    var out: String
    var err: String
}

/// Runs the binary against a box with a minimal environment: the support folder, a fake home, a fake
/// process listing and a fake trash. Nothing of the real machine is read or written.
private func runCLI(_ args: [String], box: RunnerBox, psLines: [String] = ["1 /sbin/launchd"]) throws -> CLIResult {
    let psFile = box.root.appendingPathComponent("fake-ps.txt")
    try Data((psLines.joined(separator: "\n") + "\n").utf8).write(to: psFile)

    let process = Process()
    process.executableURL = try binaryURL()
    process.arguments = args
    process.environment = [
        Paths.supportOverrideKey: box.support.path,
        Paths.homeOverrideKey: box.home.path,
        RunnerContext.fakePsFileKey: psFile.path,
        RunnerContext.trashDirKey: box.root.appendingPathComponent("trash").path,
    ]
    // Output goes to files, so neither stream can fill a pipe and block the child.
    let outFile = box.root.appendingPathComponent("stdout.txt")
    let errFile = box.root.appendingPathComponent("stderr.txt")
    try Data().write(to: outFile)
    try Data().write(to: errFile)
    let outHandle = try FileHandle(forWritingTo: outFile)
    let errHandle = try FileHandle(forWritingTo: errFile)
    defer {
        try? outHandle.close()
        try? errHandle.close()
    }
    process.standardOutput = outHandle
    process.standardError = errHandle
    try process.run()
    process.waitUntilExit()
    let out = try Data(contentsOf: outFile)
    let err = try Data(contentsOf: errFile)
    return CLIResult(
        status: process.terminationStatus,
        out: String(decoding: out, as: UTF8.self),
        err: String(decoding: err, as: UTF8.self)
    )
}

@Suite struct CLITests {
    @Test func listPrintsAccounts() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        let result = try runCLI(["list"], box: box)
        #expect(result.status == 0)
        #expect(result.out == """
            alpha  Alpha  data=\(box.alphaData.path)  running=no  signedIn=yes
            beta  Beta  data=\(box.betaData.path)  running=no  signedIn=yes

            """)
        // Every override the helper sets is announced on stderr; stdout stays clean.
        #expect(result.err == """
            warning: testing override CLAUDE_ACCOUNTS_HOME is active
            warning: testing override CLAUDE_ACCOUNTS_HOME_OVERRIDE is active
            warning: testing override CLAUDE_ACCOUNTS_FAKE_PS_FILE is active
            warning: testing override CLAUDE_ACCOUNTS_TRASH_DIR is active

            """)
    }

    @Test func layoutNeedsADirection() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let result = try runCLI(["sync", "--dry-run", "--layout"], box: box)
        #expect(result.status == 0)
        #expect(result.out.contains("layout: no direction chosen, set layoutFrom or pass --target"))
    }

    @Test func syncDryRunWritesNothing() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let configBefore = try Data(contentsOf: box.betaConfig)
        let result = try runCLI(["sync", "--dry-run", "--layout", "--target", "beta"], box: box)
        #expect(result.status == 0)
        #expect(result.out.contains("Alpha -> Beta: 1 to add, 0 to refresh"))
        #expect(result.out.contains("Alpha -> Beta layout: 1 assignments changed"))
        #expect(try box.names(in: box.betaSessions).isEmpty)
        #expect(try Data(contentsOf: box.betaConfig) == configBefore)
        #expect(box.backupFolders().isEmpty)
    }

    @Test func syncRealThenUndoRestores() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let configBefore = try Data(contentsOf: box.betaConfig)

        let sync = try runCLI(["sync", "--layout", "--target", "beta"], box: box)
        #expect(sync.status == 0)
        #expect(try box.names(in: box.betaSessions) == ["local_one.json"])
        #expect(try box.betaAssignments()["code:local_one"] == "cg-b-work")
        let stamp = try #require(box.backupFolders().first)
        #expect(sync.out.contains("Undo with: claude-accounts undo \(stamp)"))

        let undone = try runCLI(["undo", stamp], box: box)
        #expect(undone.status == 0)
        #expect(try box.names(in: box.betaSessions).isEmpty)
        #expect(try Data(contentsOf: box.betaConfig) == configBefore)
        // The layout file it overwrote was backed up first, under its own undoable stamp.
        let safety = try #require(box.backupFolders().first { isUndoSafetyStamp($0) })
        #expect(undone.out.contains("to put it back: claude-accounts undo \(safety)"))

        // A second undo of the same run is refused and changes nothing.
        let again = try runCLI(["undo", stamp], box: box)
        #expect(again.status == 1)
        #expect(again.err.contains("already undone"))
        #expect(try Data(contentsOf: box.betaConfig) == configBefore)
    }

    @Test func runningDestinationFromTheFakeProcessListIsSkipped() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let line = "42 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=\(box.betaData.path)"
        let result = try runCLI(["sync"], box: box, psLines: [line])
        #expect(result.status == 0)
        #expect(result.out.contains("skipped, Beta is running"))
        #expect(try box.names(in: box.betaSessions).isEmpty)
    }

    @Test func unknownLayoutExitsTwo() throws {
        let box = try RunnerBox(withLayout: false)
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let result = try runCLI(["sync", "--layout", "--target", "beta"], box: box)
        #expect(result.status == 2)
        #expect(result.err.contains("layout"))
        let guardResult = try runCLI(["guard", "--target", "beta"], box: box)
        #expect(guardResult.status == 0)
        #expect(guardResult.out.contains("claude_desktop_config.json"))
    }

    @Test func ensureCliRelinksSkillsEndToEnd() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        let mainCLI = box.root.appendingPathComponent("main-cli", isDirectory: true)
        let betaCLI = box.root.appendingPathComponent(".claude-account2", isDirectory: true)
        let skill = mainCLI.appendingPathComponent("skills/alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        try Data("skill".utf8).write(to: skill.appendingPathComponent("SKILL.md"))
        try FileManager.default.createDirectory(at: betaCLI, withIntermediateDirectories: true)
        var alpha = box.alpha
        var beta = box.beta
        alpha.cliConfigDir = mainCLI.path
        beta.cliConfigDir = betaCLI.path
        try saveConfig(AppConfig(accounts: [alpha, beta]), to: box.support.appendingPathComponent("config.json"))

        let result = try runCLI(["ensure-cli", "beta"], box: box)
        #expect(result.status == 0)
        #expect(result.out == "linked 1, pruned 0, kept 0\n")
        let link = betaCLI.appendingPathComponent("skills/alpha")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "../../main-cli/skills/alpha")

        let quiet = try runCLI(["ensure-cli", "beta", "--quiet"], box: box)
        #expect(quiet.status == 0)
        #expect(quiet.out.isEmpty)

        let unknown = try runCLI(["ensure-cli", "nobody", "--quiet"], box: box)
        #expect(unknown.status == 1)
        #expect(unknown.err.contains("unknown account: nobody"))
    }

    @Test func backupCommandWritesSnapshot() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let drive = box.root.appendingPathComponent("drive", isDirectory: true)
        let transcripts = box.root.appendingPathComponent("transcripts-drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
        let copy = transcripts.appendingPathComponent("projects/p/cli-one.jsonl")

        let dry = try runCLI(["backup", "--to", drive.path, "--transcripts", transcripts.path, "--dry-run"], box: box)
        #expect(dry.status == 0)
        #expect(dry.out.contains("dry run: nothing written"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: drive.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: transcripts.path).isEmpty)

        let made = try runCLI(["backup", "--to", drive.path, "--transcripts", transcripts.path], box: box)
        #expect(made.status == 0)
        let snapshot = try #require(listSnapshots(in: drive).first?.folder)
        #expect(made.out.contains("snapshot: \(snapshot.path)"))
        #expect(made.out.contains("transcripts: copied 1, unchanged 0, failed 0"))
        #expect(try Data(contentsOf: copy) == Data("{}\n".utf8))

        let again = try runCLI(["backup", "--to", drive.path, "--transcripts", transcripts.path, "--quiet"], box: box)
        #expect(again.status == 0)
        #expect(again.out.contains("transcripts: nothing to copy, 1 unchanged"))
        #expect(listSnapshots(in: drive).count == 2)

        let missing = box.root.appendingPathComponent("not-mounted")
        let failed = try runCLI(["backup", "--to", drive.path, "--transcripts", missing.path], box: box)
        #expect(failed.status == 2)
        #expect(failed.err.contains("error:"))
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test func snapshotThenRestoreEndToEnd() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        let record = box.alphaSessions.appendingPathComponent("local_one.json")
        let original = try Data(contentsOf: record)
        let drive = box.root.appendingPathComponent("drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)

        let made = try runCLI(["snapshot", "--to", drive.path], box: box)
        #expect(made.status == 0)
        let snapshot = try #require(listSnapshots(in: drive).first?.folder)
        #expect(made.out.contains(snapshot.path))

        let listed = try runCLI(["snapshots", "--in", drive.path], box: box)
        #expect(listed.status == 0)
        #expect(listed.out.contains(snapshot.lastPathComponent))

        try Data("{\"edited\":true}".utf8).write(to: record)
        let dry = try runCLI(["restore", snapshot.path, "--dry-run"], box: box)
        #expect(dry.status == 0)
        #expect(dry.out.contains("replace \(record.path)"))
        #expect(try Data(contentsOf: record) == Data("{\"edited\":true}".utf8))
        #expect(box.backupFolders().isEmpty)

        // Alpha running: blocked only, exit 2, nothing written.
        let line = "42 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=\(box.alphaData.path)"
        let blocked = try runCLI(["restore", snapshot.path], box: box, psLines: [line])
        #expect(blocked.status == 2)
        #expect(try Data(contentsOf: record) == Data("{\"edited\":true}".utf8))

        let real = try runCLI(["restore", snapshot.path], box: box)
        #expect(real.status == 0)
        #expect(try Data(contentsOf: record) == original)
        let stamp = try #require(box.backupFolders().first)
        #expect(real.out.contains("done: 1 restored, 0 failed. Undo with: claude-accounts undo \(stamp)"))

        let undone = try runCLI(["undo", stamp], box: box)
        #expect(undone.status == 0)
        #expect(try Data(contentsOf: record) == Data("{\"edited\":true}".utf8))
    }

    @Test func badUsageExitsOneWithUsageOnStderr() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        let unknown = try runCLI(["frobnicate"], box: box)
        #expect(unknown.status == 1)
        #expect(unknown.err.contains("usage: claude-accounts"))
        #expect(unknown.out.isEmpty)
        let missing = try runCLI([], box: box)
        #expect(missing.status == 1)
        let noStamp = try runCLI(["undo"], box: box)
        #expect(noStamp.status == 1)
    }
}
