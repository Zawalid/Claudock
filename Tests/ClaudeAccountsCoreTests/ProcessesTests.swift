import Foundation
import Testing
@testable import ClaudeAccountsCore

private struct FakeLister: ProcessLister {
    var output: [String]
    func lines() throws -> [String] { output }
}

private struct FailingLister: ProcessLister {
    struct Failure: Error {}
    func lines() throws -> [String] { throw Failure() }
}

private let mainBinary = "/Applications/Claude.app/Contents/MacOS/Claude"
private let supportDir = "/Users/test/Library/Application Support"

private func copy(_ id: String, isDefault: Bool = false, dataDir: String) -> AccountCopy {
    AccountCopy(id: id, label: id, badge: "X", isDefault: isDefault, dataDir: dataDir)
}

@Suite struct ProcessesTests {
    private let defaultCopy = copy("default", isDefault: true, dataDir: "\(supportDir)/Claude")
    private let second = copy("second", dataDir: "\(supportDir)/Claude-Second")
    private let secondTwo = copy("second2", dataDir: "\(supportDir)/Claude-Second2")

    @Test func defaultCopyRunsWithoutUserDataDirArg() {
        let running = RunningCopies(lister: FakeLister(output: ["  101 \(mainBinary)"]))
        #expect(running.isRunning(defaultCopy))
        #expect(running.pid(of: defaultCopy) == 101)
        #expect(!running.isRunning(second))
    }

    @Test func defaultCopyIsNotRunningWhenOnlyOtherCopyRuns() {
        let line = "202 \(mainBinary) --user-data-dir=\(supportDir)/Claude-Second"
        let running = RunningCopies(lister: FakeLister(output: [line]))
        #expect(!running.isRunning(defaultCopy))
        #expect(running.pid(of: defaultCopy) == nil)
    }

    @Test func otherCopyMatchesExactDataDir() {
        let line = "303 \(mainBinary) --user-data-dir=\(supportDir)/Claude-Second2"
        let running = RunningCopies(lister: FakeLister(output: [line]))
        #expect(running.isRunning(secondTwo))
        #expect(running.pid(of: secondTwo) == 303)
        #expect(!running.isRunning(second))
        #expect(running.pid(of: second) == nil)
    }

    @Test func prefixDirDoesNotMatchLongerDir() {
        let line = "304 \(mainBinary) --user-data-dir=\(supportDir)/Claude-Second"
        let running = RunningCopies(lister: FakeLister(output: [line]))
        #expect(running.isRunning(second))
        #expect(!running.isRunning(secondTwo))
    }

    @Test func dataDirWithSpacesFollowedByOtherArgsMatches() {
        let line = "305 \(mainBinary) --user-data-dir=\(supportDir)/Claude-Second --lang=fr"
        let running = RunningCopies(lister: FakeLister(output: [line]))
        #expect(running.isRunning(second))
        #expect(running.pid(of: second) == 305)
    }

    @Test func tildeInDataDirIsExpanded() {
        let tilde = copy("tilde", dataDir: "~/Library/Application Support/Claude-Tilde")
        let expanded = Paths.expandTilde(tilde.dataDir)
        let line = "306 \(mainBinary) --user-data-dir=\(expanded)"
        let running = RunningCopies(lister: FakeLister(output: [line]))
        #expect(running.isRunning(tilde))
    }

    @Test func helperProcessesAreIgnored() {
        let helperBinary = "/Applications/Claude.app/Contents/Frameworks/Claude Helper (Renderer).app/Contents/MacOS/Claude Helper (Renderer)"
        let lines = [
            "401 \(helperBinary) --type=renderer",
            "402 \(mainBinary) --type=gpu-process",
            "403 \(mainBinary) --type=utility --user-data-dir=\(supportDir)/Claude-Second",
            "404 \(helperBinary) --user-data-dir=\(supportDir)/Claude-Second",
        ]
        let running = RunningCopies(lister: FakeLister(output: lines))
        #expect(!running.isRunning(defaultCopy))
        #expect(!running.isRunning(second))
        #expect(running.pid(of: defaultCopy) == nil)
    }

    @Test func notRunningWhenAbsent() {
        let lines = [
            "1 /sbin/launchd",
            "2 /usr/bin/vim Claude.app/Contents/MacOS/Claude.txt",
        ]
        let running = RunningCopies(lister: FakeLister(output: lines))
        #expect(!running.isRunning(defaultCopy))
        #expect(!running.isRunning(second))
        #expect(running.pid(of: second) == nil)
    }

    @Test func listerFailureCountsAsRunning() {
        // Fails closed: an unreadable listing must block writes, so it reports running with no pid.
        let running = RunningCopies(lister: FailingLister())
        #expect(running.isRunning(defaultCopy))
        #expect(running.isRunning(second))
        #expect(running.pid(of: defaultCopy) == nil)
        #expect(running.pid(of: second) == nil)
    }

    @Test func emptyListingThrows() {
        #expect(throws: SystemProcessLister.EmptyListing.self) {
            try SystemProcessLister.parse(Data())
        }
        #expect(throws: SystemProcessLister.EmptyListing.self) {
            try SystemProcessLister.parse(Data("\n  \n\t\n".utf8))
        }
    }

    @Test func parseKeepsNonBlankLines() throws {
        let lines = try SystemProcessLister.parse(Data("  1 /sbin/launchd\n\n  2 /bin/zsh\n".utf8))
        #expect(lines == ["  1 /sbin/launchd", "  2 /bin/zsh"])
    }

    @Test func emptyListerOutputCountsAsNotRunning() {
        // An injected lister returning no lines is a valid (empty) listing; only the system lister rejects it.
        let running = RunningCopies(lister: FakeLister(output: []))
        #expect(!running.isRunning(defaultCopy))
    }

    @Test func defaultCopyDetectedWithExplicitOwnDataDir() {
        let line = "501 \(mainBinary) --user-data-dir=\(supportDir)/Claude"
        let running = RunningCopies(lister: FakeLister(output: [line]))
        #expect(running.isRunning(defaultCopy))
        #expect(running.pid(of: defaultCopy) == 501)
        #expect(!running.isRunning(second))
    }

    @Test func trailingSlashAndDuplicateSlashesDoNotDefeatMatch() {
        let line = "601 \(mainBinary) --user-data-dir=\(supportDir)//Claude-Second/"
        let running = RunningCopies(lister: FakeLister(output: [line]))
        #expect(running.isRunning(second))
        #expect(!running.isRunning(secondTwo))
        let slashed = copy("slashed", dataDir: "\(supportDir)/Claude-Second/")
        let plain = RunningCopies(lister: FakeLister(output: ["602 \(mainBinary) --user-data-dir=\(supportDir)/Claude-Second"]))
        #expect(plain.isRunning(slashed))
    }

    @Test func dotSegmentsAreResolved() {
        let line = "603 \(mainBinary) --user-data-dir=\(supportDir)/./Other/../Claude-Second"
        let running = RunningCopies(lister: FakeLister(output: [line]))
        #expect(running.isRunning(second))
        #expect(!running.isRunning(secondTwo))
    }

    @Test func caseDifferenceStillMatches() {
        let line = "604 \(mainBinary) --user-data-dir=\(supportDir)/claude-second"
        let running = RunningCopies(lister: FakeLister(output: [line]))
        #expect(running.isRunning(second))
        #expect(!running.isRunning(secondTwo))
    }

    @Test func systemListerReturnsLines() throws {
        // Only checks that the real lister works, never what is running.
        let lines = try SystemProcessLister().lines()
        #expect(!lines.isEmpty)
    }
}

/// Final review I4: running Claude Code CLI sessions and the config folder each one uses.
@Suite struct RunningCLIsTests {
    private let home = URL(fileURLWithPath: "/Users/test", isDirectory: true)
    private let env = "HOME=/Users/test PATH=/usr/bin:/bin"

    private func clis(_ lines: [String]) -> RunningCLIs {
        RunningCLIs(lister: FakeLister(output: lines), home: home)
    }

    @Test func aSessionWithoutTheVariableUsesTheMainFolder() {
        let running = clis(["1 /sbin/launchd", "501 claude --resume \(env)"])
        #expect(running.isRunning(configDir: "/Users/test/.claude"))
        #expect(running.isRunning(configDir: "~/.claude/"))
        #expect(!running.isRunning(configDir: "/Users/test/.claude-account2"))
    }

    @Test func theVariableNamesTheFolder() {
        let running = clis(["502 /Users/test/.local/bin/claude \(env) CLAUDE_CONFIG_DIR=/Users/test/.claude-account2 TERM=xterm"])
        #expect(running.isRunning(configDir: "/Users/test/.claude-account2/"))
        #expect(running.isRunning(configDir: "~/.claude-account2"))
        #expect(!running.isRunning(configDir: "/Users/test/.claude"))
    }

    @Test func aFolderWithSpacesAndATildeIsRead() {
        let running = clis(["503 claude \(env) CLAUDE_CONFIG_DIR=~/My Folder/cli SHELL=/bin/zsh"])
        #expect(running.isRunning(configDir: "/Users/test/My Folder/cli"))
    }

    @Test func nodeAndVersionedInstallsCount() {
        let node = clis(["504 node /usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js \(env) CLAUDE_CONFIG_DIR=/x/a"])
        #expect(node.isRunning(configDir: "/x/a"))
        let native = clis(["505 /Users/test/.local/share/claude/versions/2.1.0 --continue \(env) CLAUDE_CONFIG_DIR=/x/b"])
        #expect(native.isRunning(configDir: "/x/b"))
    }

    @Test func theDesktopAppAndOtherProgramsAreNotSessions() {
        let running = clis([
            "42 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=/x \(env)",
            "43 /usr/bin/vim claude.txt \(env)",
            "44 /bin/zsh -c claude-accounts sync \(env)",
        ])
        #expect(!running.isRunning(configDir: "/Users/test/.claude"))
    }

    @Test func aSessionWhoseEnvironmentCannotBeReadFailsClosed() {
        let running = clis(["506 claude --resume"])
        #expect(running.isRunning(configDir: "/anything/at/all"))
    }

    @Test func anUnreadableListFailsClosed() {
        let running = RunningCLIs(lister: FailingLister(), home: home)
        #expect(running.isRunning(configDir: "/Users/test/.claude"))
    }

    @Test func aLinkedFolderMatchesItsTarget() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("clis-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let real = base.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let running = clis(["507 claude \(env) CLAUDE_CONFIG_DIR=\(link.path)"])
        #expect(running.isRunning(configDir: real.path))
    }
}
