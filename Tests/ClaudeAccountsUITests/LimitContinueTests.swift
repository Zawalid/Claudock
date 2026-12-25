import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

private struct FakeProcesses: ProcessInspector {
    var all: [ProcessFacts]
    func facts(of pid: Int32) -> ProcessFacts? { all.first { $0.pid == pid } }
    func children(of pid: Int32) -> [ProcessFacts] { all.filter { $0.parent == pid } }
}

private let started = Date(timeIntervalSince1970: 1_800_000_000 - 600)
private let cut = "11111111-2222-3333-4444-555555555555"
private let other = "22222222-2222-3333-4444-555555555555"

/// The notification that an account ran out, and its button, against temp folders only: Alpha with a conversation
/// running in a terminal, Beta with its desktop app open and a shared history.
@MainActor
@Suite struct LimitContinueTests {
    actor Posted {
        private(set) var alerts: [LimitAlert] = []
        func add(_ alert: LimitAlert) { alerts.append(alert) }
    }

    final class Sent: @unchecked Sendable {
        var links: [URL] = []
    }

    @MainActor
    private struct Setup {
        let box: UIBox
        let app: AppModel
        let posted: Posted
        let sent: Sent
        let now: Date
        let dependencies: AppDependencies

        init() async throws {
            let box = try UIBox()
            let cli = try box.writeCLIFolders()
            try FileManager.default.createSymbolicLink(
                atPath: cli.copy.appendingPathComponent("projects").path, withDestinationPath: "../.claude/projects"
            )
            let project = box.home.appendingPathComponent("code/shop", isDirectory: true)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            // A conversation in the list that is newer than anything: it must not be chosen over the one that was running.
            try UIBox.writeJSON([
                "sessionId": "local_o", "cliSessionId": other, "cwd": project.path, "title": "Write the release notes",
                "isArchived": false, "lastActivityAt": 1_799_999_990_000,
            ], to: box.alphaSessions.appendingPathComponent("local_o.json"))
            let history = cli.main.appendingPathComponent("projects/p", isDirectory: true)
            try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
            for (id, title) in [(cut, "Fix the cart total"), (other, "Write the release notes")] {
                let lines: [[String: Any]] = [
                    ["type": "custom-title", "customTitle": title],
                    ["type": "user", "timestamp": "2027-01-15T07:00:00.000Z", "message": ["content": "Go"]],
                ]
                let text = try lines.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
                try Data((text.joined(separator: "\n") + "\n").utf8).write(to: history.appendingPathComponent("\(id).jsonl"))
            }
            try Self.record(box, cwd: project.path, status: "idle")

            let lister = ProbeLister()
            lister.set([box.processLine(for: box.beta, pid: 9)])
            var deps = box.dependencies(lister: lister, sleep: { _ in await Task.yield() })
            deps.processes = FakeProcesses(all: [
                ProcessFacts(pid: 7, parent: 1, executable: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", arguments: [], started: started),
                ProcessFacts(pid: 60, parent: 7, executable: "/usr/local/bin/claude", arguments: ["/usr/local/bin/claude"], started: started, terminal: "/dev/ttys001"),
            ])
            let sent = Sent()
            deps.desktop = DesktopLinker(
                installed: { _ in true },
                openOnly: { link, _ in sent.links.append(link) },
                send: { link, _ in sent.links.append(link) },
                isReady: { _ in true },
                activate: { _ in }
            )
            let posted = Posted()
            deps.notifier = LimitNotifier(authorize: { true }, post: { await posted.add($0) })
            let app = AppModel(dependencies: deps)
            await app.refresh()
            await app.sessionFiles.reload()
            self.box = box
            self.app = app
            self.posted = posted
            self.sent = sent
            now = deps.now()
            dependencies = deps
        }

        static func record(_ box: UIBox, cwd: String, status: String) throws {
            let folder = box.home.appendingPathComponent(".claude/sessions", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: [
                "pid": 60, "sessionId": cut, "cwd": cwd, "status": status,
                "startedAt": Int(started.timeIntervalSince1970 * 1000), "statusUpdatedAt": Int((1_800_000_000 - 30) * 1000),
            ]).write(to: folder.appendingPathComponent("60.json"))
        }

        func usage(alpha: Double, beta: Double) async throws {
            for (folder, percent) in [(box.alphaData, alpha), (box.betaData, beta)] {
                try JSONSerialization.data(withJSONObject: [
                    "version": 2,
                    "samples": [["t": (now.timeIntervalSince1970 - 300) * 1000, "org": "o", "u": ["fh": percent, "sd": 5]] as [String: Any]],
                ]).write(to: folder.appendingPathComponent("plan-usage-history.json"))
            }
            await app.usageFiles.reload(maxAge: 0)
            await app.checkLimitAlerts()
        }
    }

    private func withAlerts(_ body: () async throws -> Void) async throws {
        let before = UserDefaults.standard.object(forKey: LimitAlertPreference.key)
        defer {
            if let before { UserDefaults.standard.set(before, forKey: LimitAlertPreference.key) } else { UserDefaults.standard.removeObject(forKey: LimitAlertPreference.key) }
        }
        try await body()
    }

    @Test func theNotificationOffersTheConversationThatWasRunningInTheAccountWithRoom() async throws {
        try await withAlerts {
            let setup = try await Setup()
            defer { setup.box.cleanup() }
            await setup.app.setLimitAlerts(true)
            try await setup.usage(alpha: 60, beta: 10)
            try await setup.usage(alpha: 100, beta: 10)
            let alerts = await setup.posted.alerts
            let alert = try #require(alerts.last)
            #expect(alert.title == "Alpha is out of usage")
            #expect(alert.body == "5 hours is used up. Continue “Fix the cart total” in Beta?")
            #expect(alert.carry == LimitCarry(conversation: cut, from: "alpha", to: "beta", button: "Continue in Beta"))

            await setup.app.answer(LimitResponse(carry: try #require(alert.carry), pressedButton: true))
            await setup.app.desktopLinkTask?.value
            #expect(setup.sent.links.map(\.absoluteString) == ["claude://resume?session=\(cut)"])
        }
    }

    @Test func thereIsNoButtonWhenNoOtherAccountHasRoom() async throws {
        try await withAlerts {
            let setup = try await Setup()
            defer { setup.box.cleanup() }
            await setup.app.setLimitAlerts(true)
            try await setup.usage(alpha: 60, beta: 100)
            try await setup.usage(alpha: 100, beta: 100)
            let alert = try #require(await setup.posted.alerts.last)
            #expect(alert.title == "Alpha is out of usage")
            #expect(alert.body == "5 hours is used up.")
            #expect(alert.carry == LimitCarry(conversation: cut, from: "alpha", to: nil, button: nil))
        }
    }

    @Test func aConversationThatIsWorkingAgainIsNotStartedTwice() async throws {
        try await withAlerts {
            let setup = try await Setup()
            defer { setup.box.cleanup() }
            try Setup.record(setup.box, cwd: setup.box.home.path, status: "busy")
            let carry = LimitCarry(conversation: cut, from: "alpha", to: "beta", button: "Continue in Beta")
            await setup.app.answer(LimitResponse(carry: carry, pressedButton: true))
            #expect(setup.sent.links.isEmpty)
            #expect(setup.app.toast?.contains("working") == true)
        }
    }

    @Test func aClickThatStartsTheAppStillSeesThatTheConversationIsWorking() async throws {
        try await withAlerts {
            let setup = try await Setup()
            defer { setup.box.cleanup() }
            try Setup.record(setup.box, cwd: setup.box.home.path, status: "busy")
            // Nothing has been read yet: not even the accounts.
            let fresh = AppModel(dependencies: setup.dependencies)
            let carry = LimitCarry(conversation: cut, from: "alpha", to: "beta", button: "Continue in Beta")
            await fresh.answer(LimitResponse(carry: carry, pressedButton: true))
            await fresh.desktopLinkTask?.value
            #expect(setup.sent.links.isEmpty)
            #expect(fresh.toast?.contains("working") == true)
        }
    }

    @Test func thePanelCanBeOpenedOnAConversationThatIsNoLongerRunning() async throws {
        try await withAlerts {
            let setup = try await Setup()
            defer { setup.box.cleanup() }
            await setup.app.live.read()
            let state = SessionPanelModel(app: setup.app)
            state.opened()
            state.reveal(cut)
            #expect(state.selected?.id == cut && state.query.isEmpty)
            // One that ended lately is listed under what runs, so it is chosen without a search.
            state.reveal(other)
            #expect(state.selected?.id == other)
            #expect(state.query.isEmpty)
        }
    }
}
