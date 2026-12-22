import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

private final class Record: @unchecked Sendable {
    private let lock = NSLock()
    private var opened: [URL] = []
    private var quit: [Int32] = []
    func open(_ url: URL) { lock.withLock { opened.append(url) } }
    func quit(_ pid: Int32) { lock.withLock { quit.append(pid) } }
    var openedCount: Int { lock.withLock { opened.count } }
    var quitPids: [Int32] { lock.withLock { quit } }
}

@MainActor
@Suite(.serialized) struct OnboardingModelTests {
    /// The welcome over a box with Alpha as the main account, Beta beside it, and command line folders for both.
    private func start(
        _ box: UIBox, record: Record, lister: ProbeLister = ProbeLister(), quits: Bool = true
    ) async throws -> (app: AppModel, flow: OnboardingModel) {
        var deps = box.accountDependencies(builder: FakeLauncherBuilder(), lister: lister)
        deps.sleep = { _ in try await Task.sleep(for: .milliseconds(1)) }
        deps.openApplication = { record.open($0) }
        // The fake launcher has no program in it, which would count as broken.
        deps.launcherLocator = LauncherLocator(applicationsFolder: box.applications, needsRepair: { _ in false })
        deps.quitApplication = { pid in
            record.quit(pid)
            if quits { lister.set(["1 /usr/sbin/cfprefsd"]) }
            return true
        }
        deps.desktop = DesktopLinker(
            installed: { _ in true }, openOnly: { _, _ in }, send: { _, _ in }, isReady: { _ in false }, activate: { _ in }
        )
        let app = AppModel(dependencies: deps)
        await app.refresh()
        app.startOnboarding()
        let flow = try #require(app.onboarding)
        await flow.load()
        return (app, flow)
    }

    private func createWork(_ flow: OnboardingModel) async {
        flow.begin()
        flow.add.label = "Work"
        await flow.confirmName()
        await flow.create()
    }

    @Test func itReadsWhatIsThereAndCreatesTheAccountWithItsCommand() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        try Data("export EDITOR=vim\n".utf8).write(to: box.zshrc)
        let record = Record()
        let (app, flow) = try await start(box, record: record)
        defer { withExtendedLifetime(app) {} }

        let found = try #require(flow.found)
        #expect(found.claudeInstalled)
        #expect(found.accounts == 2)
        #expect(found.skills == 2)
        #expect(found.agents == 1)
        #expect(found.hasInstructions)

        flow.begin()
        flow.add.label = "Work"
        let before = treeListing(box.root)
        await flow.confirmName()
        #expect(flow.step == .setUp)
        #expect(flow.command?.name == "claude2")
        #expect(treeListing(box.root) == before, "looking at the change writes nothing")

        flow.shares.skills = false
        flow.shares.agents = false
        await flow.create()

        #expect(flow.step == .signIn)
        #expect(flow.commandAdded)
        let account = try #require(try loadConfig(at: box.configURL).accounts.last)
        #expect(account.label == "Work")
        #expect(account.keepsOwnSkills == true)
        let folder = URL(fileURLWithPath: try #require(account.cliConfigDir))
        #expect(box.isLink(folder.appendingPathComponent("projects")))
        #expect(box.isLink(folder.appendingPathComponent("CLAUDE.md")))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("agents").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("skills").path))
        #expect(try String(contentsOf: box.zshrc, encoding: .utf8).contains("alias claude2="))
    }

    @Test func theCommandIsNotWrittenWhenNotWanted() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        try Data("export EDITOR=vim\n".utf8).write(to: box.zshrc)
        let (app, flow) = try await start(box, record: Record())
        defer { withExtendedLifetime(app) {} }

        flow.begin()
        flow.add.label = "Work"
        await flow.confirmName()
        flow.wantsCommand = false
        await flow.create()

        #expect(flow.step == .signIn)
        #expect(!flow.commandAdded)
        #expect(flow.commandProblem == nil)
        #expect(try String(contentsOf: box.zshrc, encoding: .utf8) == "export EDITOR=vim\n")
    }

    @Test func theCommandIsNotWrittenWhenTheChangeIsNoLongerTheOneShown() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        try Data("export EDITOR=vim\n".utf8).write(to: box.zshrc)
        let (app, flow) = try await start(box, record: Record())
        defer { withExtendedLifetime(app) {} }

        flow.begin()
        flow.add.label = "Work"
        await flow.confirmName()
        // Someone defines the same command by hand between the look and the Create.
        let edited = "export EDITOR=vim\nalias claude2='mine'\n"
        try Data(edited.utf8).write(to: box.zshrc)
        await flow.create()

        #expect(flow.step == .signIn)
        #expect(!flow.commandAdded)
        #expect(try String(contentsOf: box.zshrc, encoding: .utf8) == edited)
    }

    /// Signs the new account in the way the desktop app does: a sessions folder and its settings file appear.
    private func signIn(_ box: UIBox) throws -> (copy: AccountCopy, sessions: URL) {
        let account = try #require(try loadConfig(at: box.configURL).accounts.last)
        let data = URL(fileURLWithPath: account.dataDir, isDirectory: true)
        let sessions = data.appendingPathComponent("claude-code-sessions/accW/org", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try UIBox.writeLayout(in: data)
        return (account, sessions)
    }

    @Test func bringingOverQuitsTheNewAccountThenCopiesAndReopens() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        try box.addSession("one", to: box.alphaSessions)
        let record = Record()
        let lister = ProbeLister()
        let (app, flow) = try await start(box, record: record, lister: lister)
        await createWork(flow)

        flow.openAccount()
        #expect(flow.signIn == .waiting)
        #expect(record.openedCount == 1)
        let new = try signIn(box)
        await flow.lookForSignIn()
        #expect(flow.signIn == .signedIn(seen: true))
        #expect(flow.bringable?.conversations == 1)

        lister.set([box.processLine(for: new.copy, pid: 4242)])
        await flow.bringOver()

        #expect(record.quitPids == [4242])
        #expect(flow.bring == .done(conversations: 1, pins: 0))
        #expect(box.records(in: new.sessions) == ["local_one.json"])
        #expect(record.openedCount == 2)
        app.endOnboarding()
        #expect(app.onboarding == nil)
        #expect(OnboardingPreference.isDone)
        OnboardingPreference.isDone = false
    }

    @Test func nothingIsCopiedWhileTheNewAccountStaysOpen() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        try box.addSession("one", to: box.alphaSessions)
        let record = Record()
        let lister = ProbeLister()
        let (app, flow) = try await start(box, record: record, lister: lister, quits: false)
        defer { withExtendedLifetime(app) {} }
        await createWork(flow)
        let new = try signIn(box)
        await flow.lookForSignIn()

        lister.set([box.processLine(for: new.copy, pid: 4242)])
        await flow.bringOver()

        #expect(flow.bring == .failed("Work is still open. Quit it yourself, then try again."))
        #expect(box.records(in: new.sessions) == [])
    }
}
