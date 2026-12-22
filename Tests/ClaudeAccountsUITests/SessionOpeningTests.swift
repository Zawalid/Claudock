import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// Which of the Claude app and Terminal carries a conversation on. Only routes that end before Terminal are run:
/// Terminal is the real one.
@MainActor
@Suite struct SessionOpeningTests {
    private func session() -> WorkSession {
        WorkSession(
            id: "s", title: "Fix the cart", project: "shop", account: "alpha", minutesAgo: 1, minutes: 1, messages: 1, tokensK: 1,
            files: 0, commits: 0, model: "", branch: "", prompt: "", changed: [], holders: ["alpha"], newerIn: nil, newerBy: nil,
            pinned: false, cliId: "3F2504E0-4F89-11D3-9A0C-0305E82C3301", hasTranscript: true
        )
    }

    /// Alpha's app is open, Beta's is not installed. Alpha's history holds the conversation.
    private func model(_ box: UIBox) async throws -> AppModel {
        let cli = try box.writeCLIFolders()
        try FileManager.default.createDirectory(at: cli.main.appendingPathComponent("projects/p"), withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: cli.main.appendingPathComponent("projects/p/\(session().cliId).jsonl"))
        let lister = ProbeLister()
        lister.set([box.processLine(for: box.alpha, pid: 7)])
        var deps = box.dependencies(lister: lister, launcherLocator: LauncherLocator(applicationsFolder: box.applications, needsRepair: { _ in false }))
        deps.desktop = DesktopLinker(installed: { _ in true }, openOnly: { _, _ in }, send: { _, _ in }, isReady: { _ in true }, activate: { _ in })
        let model = AppModel(dependencies: deps)
        await model.refresh()
        return model
    }

    @Test func theClaudeAppIsTheDefaultAndNeverGivesWayToTerminal() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = try await model(box)
        #expect(model.workspace.settings.sessionsIn == .app)
        #expect(!model.opensSessionsInTerminal)

        model.resumePreferred(session(), in: "beta")
        #expect(model.toast == "Its app is not in Applications. Rebuild it on this account's page.")
    }

    @Test func thePanelTakesAnAccountThatCanOpenIt() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = try await model(box)
        #expect(model.menuBarTarget(session(), preferred: "beta") == "alpha")
        #expect(model.menuBarTarget(session(), preferred: "alpha") == "alpha")
    }

    @Test func theChoiceIsKept() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let file = box.root.appendingPathComponent("window-settings.json")
        try Data(#"{"openAt":"home","defaultAccount":"","readOnly":false}"#.utf8).write(to: file)
        let settings = WindowSettings()
        settings.load(from: file)
        #expect(settings.sessionsIn == .app && !settings.readOnly)

        settings.sessionsIn = .terminal
        let again = WindowSettings()
        again.load(from: file)
        #expect(again.sessionsIn == .terminal)
    }
}
