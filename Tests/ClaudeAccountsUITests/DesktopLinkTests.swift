import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// What a desktop app link is and which copy gets it. Nothing is opened or sent: the linker is a recorder.
@MainActor
@Suite struct DesktopLinkTests {
    @MainActor private final class Sent {
        var opened: [URL] = []
        var sent: [(URL, Int32)] = []
        var launched: [URL] = []
    }

    private final class Failing: @unchecked Sendable {
        var error: NSError?
    }

    private func model(
        _ box: UIBox, lister: ProbeLister, record: Sent, failing: Failing = Failing(), onLaunch: @escaping @MainActor () -> Void = {}
    ) async throws -> AppModel {
        _ = try box.writeCLIFolders()
        try writeLauncherPlist(accountId: "beta", in: box.applications.appendingPathComponent("Claude – Beta.app", isDirectory: true))
        var deps = box.dependencies(
            lister: lister, sleep: { _ in await Task.yield() },
            launcherLocator: LauncherLocator(applicationsFolder: box.applications, needsRepair: { _ in false })
        )
        deps.openApplication = { url in
            record.launched.append(url)
            onLaunch()
        }
        deps.desktop = DesktopLinker(
            installed: { _ in true },
            openOnly: { link, _ in record.opened.append(link) },
            send: { link, pid in
                if let error = failing.error { throw error }
                await MainActor.run { record.sent.append((link, pid)) }
            },
            isReady: { _ in true },
            activate: { _ in }
        )
        let model = AppModel(dependencies: deps)
        await model.refresh()
        return model
    }

    private let link = URL(string: "claude://resume?session=3F2504E0-4F89-11D3-9A0C-0305E82C3301")!

    @Test func linksAreTheOnesTheDesktopAppTakes() {
        #expect(ClaudeLink.resume("3F2504E0-4F89-11D3-9A0C-0305E82C3301") == link)
        #expect(ClaudeLink.resume("not-an-id") == nil)
        #expect(ClaudeLink.resume("") == nil)
        #expect(ClaudeLink.newSession(folder: nil)?.absoluteString == "claude://code/new")
        #expect(ClaudeLink.newSession(folder: "/Users/me/My Projects/a+b&c")?.absoluteString
            == "claude://code/new?folder=/Users/me/My%20Projects/a%2Bb%26c")
    }

    @Test func theOnlyOpenCopyGetsTheLinkWithoutAskingMacOS() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let record = Sent()
        let lister = ProbeLister()
        lister.set([box.processLine(for: box.beta, pid: 42)])
        let model = try await model(box, lister: lister, record: record)

        await model.deliver(link, to: "beta")

        #expect(record.opened == [link])
        #expect(record.sent.isEmpty)
        #expect(record.launched.isEmpty)
    }

    @Test func withSeveralCopiesOpenTheLinkGoesToTheChosenOne() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let record = Sent()
        let lister = ProbeLister()
        lister.set([box.processLine(for: box.alpha, pid: 7), box.processLine(for: box.beta, pid: 42)])
        let model = try await model(box, lister: lister, record: record)

        await model.deliver(link, to: "beta")

        #expect(record.sent.map(\.1) == [42])
        #expect(record.opened.isEmpty)
    }

    @Test func aClosedCopyIsOpenedFirstAndThenGetsTheLink() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let record = Sent()
        let lister = ProbeLister()
        lister.set([box.processLine(for: box.alpha, pid: 7)])
        let started = [box.processLine(for: box.alpha, pid: 7), box.processLine(for: box.beta, pid: 99)]
        let model = try await model(box, lister: lister, record: record, onLaunch: { lister.set(started) })

        await model.deliver(link, to: "beta")

        #expect(record.launched.count == 1)
        #expect(record.sent.map(\.1) == [99])
    }

    @Test func nothingIsSentWhenTheCopyNeverStartsOrWhatIsOpenCannotBeRead() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let record = Sent()
        let lister = ProbeLister()
        let model = try await model(box, lister: lister, record: record)

        await model.deliver(link, to: "beta")
        #expect(record.launched.count == 1)
        #expect(record.sent.isEmpty && record.opened.isEmpty)
        #expect(model.toast == "Beta did not open, so nothing was sent to it.")

        lister.set([])
        await model.deliver(link, to: "beta")
        #expect(record.sent.isEmpty && record.opened.isEmpty)
    }

    @Test func aRefusalFromMacOSSaysWhereToAllowIt() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let record = Sent()
        let failing = Failing()
        failing.error = NSError(domain: NSOSStatusErrorDomain, code: -1743)
        let lister = ProbeLister()
        lister.set([box.processLine(for: box.alpha, pid: 7), box.processLine(for: box.beta, pid: 42)])
        let model = try await model(box, lister: lister, record: record, failing: failing)

        await model.deliver(link, to: "beta")

        #expect(model.toast?.contains("Automation") == true)
    }

    @Test func withoutTheDesktopAppNothingChanges() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()

        #expect(!model.desktopLinksAvailable)
        #expect(model.newSessionEntries().first?.title == "Start a session as")
        #expect(model.desktopBlockedReason(in: "beta") == "The Claude desktop app is not in Applications.")
    }
}

@Suite struct NewSessionLinkTests {
    @Test func theTaskGoesAsTheWordsToStartWith() {
        #expect(ClaudeLink.newSession(folder: "/w/a b", prompt: "a+b & c?")?.absoluteString
            == "claude://code/new?q=a%2Bb%20%26%20c%3F&folder=/w/a%20b")
        #expect(ClaudeLink.newSession(folder: nil, prompt: "")?.absoluteString == "claude://code/new")
    }

    /// Terminal runs one line from a script: the task has to arrive as one word, whatever it holds.
    @Test func theTaskReachesTheShellUnchanged() throws {
        for task in ["it's $HOME `x` \"y\" \\ !z *", "two\nlines, 'quoted', and a back\\slash\\n", "- a dash\r\nand a return"] {
            let quoted = TerminalLauncher.quoteLine(task)
            #expect(!quoted.contains("\n") && !quoted.contains("\r"))
            let shell = Process()
            let out = Pipe()
            shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
            shell.arguments = ["-f", "-c", "printf '%s' \(quoted)"]
            shell.standardOutput = out
            try shell.run()
            let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            shell.waitUntilExit()
            #expect(said == task.replacingOccurrences(of: "\r\n", with: "\n"))
        }
    }
}
