import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

private func row(
    _ state: PanelState, id: String = "one", ago: TimeInterval = 0, lead: String = "", line: String = "", said: String = ""
) -> PanelSession {
    var session = PanelSession(
        id: id, title: "Fix the cart", project: "shop", folder: "/work/shop", accountId: "beta", state: state,
        since: Date(timeIntervalSince1970: 1_800_000_000 - ago)
    )
    session.lead = lead
    session.line = line
    session.said = said
    return session
}

private let asking = row(.permission, ago: 1, lead: "Wants to run", line: "git push")

@Suite struct SessionAlertTrackerTests {
    @Test func theFirstLookSaysNothing() {
        var tracker = SessionAlertTracker()
        #expect(tracker.alerts(for: [asking], choice: .all).isEmpty)
        #expect(tracker.alerts(for: [asking], choice: .all).isEmpty)
    }

    @Test func oneThatStartsToNeedYouIsSaidOnceAndAgainForSomethingElse() {
        var tracker = SessionAlertTracker()
        _ = tracker.alerts(for: [row(.working, ago: 9)], choice: .needs)
        let said = tracker.alerts(for: [asking], choice: .needs)
        #expect(said.map(\.title) == ["Fix the cart needs you"])
        #expect(said.first?.body == "shop: Wants to run git push")
        #expect(said.first?.id == "session-one")
        #expect(said.first?.carry == LimitCarry(conversation: "one", from: "beta"))
        #expect(tracker.alerts(for: [asking], choice: .needs).isEmpty)
        let next = row(.question, lead: "Asks", line: "Which colour?")
        #expect(tracker.alerts(for: [next], choice: .needs).map(\.body) == ["shop: Asks Which colour?"])
    }

    @Test func finishingIsOnlySaidWhenAskedFor() {
        let done = row(.finished, ago: 1, said: "All **done**.\nNothing else.")
        var quiet = SessionAlertTracker()
        _ = quiet.alerts(for: [row(.working, ago: 9)], choice: .needs)
        #expect(quiet.alerts(for: [done], choice: .needs).isEmpty)

        var tracker = SessionAlertTracker()
        _ = tracker.alerts(for: [row(.working, ago: 9)], choice: .all)
        let said = tracker.alerts(for: [done], choice: .all)
        #expect(said.map(\.title) == ["Fix the cart finished"])
        // The first line, without its markup, as in the panel's rows.
        #expect(said.first?.body == "shop: All done.")
        #expect(tracker.alerts(for: [done], choice: .all).isEmpty)
    }

    /// The first answer of a session can reach the transcript a moment after it stops being busy.
    @Test func anAnswerWrittenLateStillCounts() {
        var tracker = SessionAlertTracker()
        _ = tracker.alerts(for: [row(.working, ago: 9)], choice: .all)
        #expect(tracker.alerts(for: [row(.idle, ago: 2)], choice: .all).isEmpty)
        #expect(tracker.alerts(for: [row(.finished, ago: 2, said: "Done.")], choice: .all).count == 1)
    }

    @Test func aTurnThatStartsAndEndsBetweenTwoReadingsCounts() {
        var tracker = SessionAlertTracker()
        _ = tracker.alerts(for: [row(.finished, ago: 500, said: "Before.")], choice: .all)
        #expect(tracker.alerts(for: [row(.finished, ago: 1, said: "Again.")], choice: .all).count == 1)
    }

    @Test func aNewSessionThatAlreadyAsksIsSaidAndOneAlreadyDoneIsNot() {
        var tracker = SessionAlertTracker()
        _ = tracker.alerts(for: [], choice: .all)
        let done = row(.finished, id: "old", said: "Long ago.")
        #expect(tracker.alerts(for: [asking, done], choice: .all).map(\.id) == ["session-one"])
    }

    @Test func turnedOffItForgetsSoTurningItOnSaysNothingOld() {
        var tracker = SessionAlertTracker()
        _ = tracker.alerts(for: [row(.working)], choice: .needs)
        #expect(tracker.alerts(for: [asking], choice: .off).isEmpty)
        #expect(tracker.alerts(for: [asking], choice: .needs).isEmpty)
    }
}

private struct AlertProcesses: ProcessInspector {
    var all: [ProcessFacts]
    func facts(of pid: Int32) -> ProcessFacts? { all.first { $0.pid == pid } }
    func children(of pid: Int32) -> [ProcessFacts] { all.filter { $0.parent == pid } }
}

private let started = Date(timeIntervalSince1970: 1_800_000_000 - 600)

private actor Heard {
    private(set) var alerts: [LimitAlert] = []
    func add(_ alert: LimitAlert) { alerts.append(alert) }
}

@MainActor
@Suite(.serialized) struct SessionAlertAppTests {
    private func keepingChoice(_ body: () async throws -> Void) async throws {
        let before = UserDefaults.standard.object(forKey: SessionAlertPreference.key)
        defer {
            if let before { UserDefaults.standard.set(before, forKey: SessionAlertPreference.key) }
            else { UserDefaults.standard.removeObject(forKey: SessionAlertPreference.key) }
        }
        try await body()
    }

    private func record(_ status: String, waitingFor: String = "", in box: UIBox) throws {
        let sessions = box.home.appendingPathComponent(".claude/sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let record: [String: Any] = [
            "pid": 50, "sessionId": "aaaaaaaa-2222-3333-4444-555555555555", "cwd": "/work/shop", "status": status,
            "waitingFor": waitingFor, "startedAt": Int(started.timeIntervalSince1970 * 1000), "statusUpdatedAt": 1_800_000_000_000,
        ]
        try JSONSerialization.data(withJSONObject: record).write(to: sessions.appendingPathComponent("50.json"))
    }

    @Test func aSessionThatStartsWaitingIsNotifiedOnceTheAlertsAreOn() async throws {
        try await keepingChoice {
            let box = try UIBox()
            defer { box.cleanup() }
            _ = try box.writeCLIFolders()
            let heard = Heard()
            var deps = box.dependencies()
            deps.notifier = LimitNotifier(authorize: { true }, post: { await heard.add($0) })
            deps.processes = AlertProcesses(all: [
                ProcessFacts(pid: 50, parent: 1, executable: "/usr/local/bin/claude", arguments: ["claude"], started: started),
            ])
            let app = AppModel(dependencies: deps)
            await app.refresh()
            await app.setSessionAlerts(.needs)
            try record("busy", in: box)
            await app.live.read()
            try record("waiting", waitingFor: "permission prompt", in: box)
            await app.live.read()
            for _ in 0..<100 {
                if await !heard.alerts.isEmpty { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(await heard.alerts.map(\.id) == ["session-aaaaaaaa-2222-3333-4444-555555555555"])
            #expect(app.workspace.settings.sessionAlerts == .needs)
        }
    }

    @Test func theyStayOffWhenMacOSSaysNo() async throws {
        try await keepingChoice {
            let box = try UIBox()
            defer { box.cleanup() }
            var deps = box.dependencies()
            deps.notifier = LimitNotifier(authorize: { false }, post: { _ in })
            let app = AppModel(dependencies: deps)
            await app.setSessionAlerts(.all)
            #expect(app.workspace.settings.sessionAlerts == .off)
        }
    }
}
