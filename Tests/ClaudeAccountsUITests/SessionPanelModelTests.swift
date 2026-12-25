import AppKit
import Foundation
import SwiftUI
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

private struct FakeProcesses: ProcessInspector {
    var all: [ProcessFacts]
    func facts(of pid: Int32) -> ProcessFacts? { all.first { $0.pid == pid } }
    func children(of pid: Int32) -> [ProcessFacts] { all.filter { $0.parent == pid } }
}

private let started = Date(timeIntervalSince1970: 1_800_000_000 - 600)
private let ask = "11111111-2222-3333-4444-555555555555"
private let work = "22222222-2222-3333-4444-555555555555"

private func process(_ pid: Int32, parent: Int32 = 1, _ executable: String, _ arguments: [String] = [], terminal: String? = nil) -> ProcessFacts {
    ProcessFacts(pid: pid, parent: parent, executable: executable, arguments: [executable] + arguments, started: started, terminal: terminal)
}

/// Two made-up running sessions in a box: one in Beta's desktop app that wants permission, one busy in a terminal.
@MainActor
private struct Panel {
    let box: UIBox
    let app: AppModel
    let state: SessionPanelModel
    let sent: Sent

    final class Sent: @unchecked Sendable {
        var links: [URL] = []
        var activated: [Int32] = []
        var closed = 0
    }

    init(claude: ClaudeWindow = .none) async throws {
        let box = try UIBox()
        _ = try box.writeCLIFolders()
        let config = box.home.appendingPathComponent(".claude", isDirectory: true)
        try Self.record(50, ask, in: config, cwd: box.home.path, status: "waiting", waitingFor: "permission prompt", ago: 300)
        try Self.record(60, work, in: config, cwd: box.home.path, status: "busy", ago: 60)
        try Self.transcript(ask, in: config, [
            ["type": "custom-title", "customTitle": "Fix the cart total"],
            ["type": "assistant", "message": ["id": "m", "content": [["type": "tool_use", "id": "t", "name": "Bash", "input": ["command": "git push"]]]]],
        ])

        let lister = ProbeLister()
        lister.set([box.processLine(for: box.beta, pid: 9)])
        var deps = box.dependencies(lister: lister, sleep: { _ in await Task.yield() })
        deps.processes = FakeProcesses(all: [
            process(9, "/Applications/Claude.app/Contents/MacOS/Claude", ["--user-data-dir=\(box.beta.dataDir)"]),
            process(50, parent: 9, "/x/claude.app/Contents/MacOS/claude"),
            process(7, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
            process(60, parent: 7, "/usr/local/bin/claude", terminal: "/dev/ttys001"),
            process(70, parent: 9, "/x/claude.app/Contents/MacOS/claude"),
            process(71, parent: 9, "/x/claude.app/Contents/MacOS/claude"),
        ])
        let sent = Sent()
        deps.desktop = DesktopLinker(
            installed: { _ in true },
            openOnly: { link, _ in sent.links.append(link) },
            send: { link, _ in sent.links.append(link) },
            isReady: { _ in true },
            activate: { sent.activated.append($0) }
        )
        deps.claudeWindow = claude
        let app = AppModel(dependencies: deps)
        await app.refresh()
        await app.live.read()
        let state = SessionPanelModel(app: app)
        state.dismiss = { sent.closed += 1 }
        state.opened()
        self.box = box
        self.app = app
        self.state = state
        self.sent = sent
    }

    static func record(
        _ pid: Int, _ session: String, in config: URL, cwd: String, status: String, waitingFor: String? = nil, ago: TimeInterval
    ) throws {
        let folder = config.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var object: [String: Any] = [
            "pid": pid, "sessionId": session, "cwd": cwd, "status": status,
            "startedAt": Int(started.timeIntervalSince1970 * 1000), "statusUpdatedAt": Int((1_800_000_000 - ago) * 1000),
        ]
        if let waitingFor { object["waitingFor"] = waitingFor }
        try JSONSerialization.data(withJSONObject: object).write(to: folder.appendingPathComponent("\(pid).json"))
    }

    static func transcript(_ session: String, in config: URL, _ lines: [[String: Any]]) throws {
        let folder = config.appendingPathComponent("projects/-tmp-shop", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = try lines.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }.joined(separator: "\n")
        try Data((text + "\n").utf8).write(to: folder.appendingPathComponent("\(session).jsonl"))
    }
}

@MainActor
@Suite struct SessionPanelModelTests {
    @Test func switchingGroupingRedrawsTheRowsOfAnOpenPanel() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        // A plan gives the working session a still ring in place of a spinner, so that two drawings can be compared.
        let steps = [["content": "Read it", "status": "completed"], ["content": "Change it", "status": "in_progress"]]
        try Panel.transcript(work, in: panel.box.home.appendingPathComponent(".claude", isDirectory: true), [
            ["type": "custom-title", "customTitle": "Add tests for checkout"],
            ["type": "assistant", "message": ["id": "p", "content": [["type": "tool_use", "id": "p", "name": "TodoWrite", "input": ["todos": steps]]]]],
        ])
        await panel.app.live.read()
        panel.state.opened()

        for (from, to) in [(PanelGrouping.project, PanelGrouping.status), (.status, .project)] {
            panel.state.group(by: from)
            let open = PanelDrawing(panel.state)
            let before = try await open.list()
            panel.state.group(by: to)
            let after = try await open.list()
            let fresh = try await PanelDrawing(panel.state).list()
            #expect(before != fresh, "the two groupings draw the same, so this shows nothing")
            #expect(after == fresh, "switching from \(from) to \(to) kept rows as they were")
        }
    }

    @Test func readsWhatIsRunningAndSelectsWhatWaits() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        #expect(panel.app.live.sessions.count == 2)
        #expect(panel.app.live.waiting == 1)
        #expect(panel.state.panel.order.map(\.id) == [ask, work])
        #expect(panel.state.selected?.title == "Fix the cart total")
        #expect(panel.state.selected?.accountId == "beta")
        #expect(panel.state.selected?.line == "git push")
    }

    @Test func returnOpensTheSessionInTheAppThatRunsIt() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        #expect(panel.state.handle(.run))
        await panel.app.desktopLinkTask?.value
        #expect(panel.sent.closed == 1)
        #expect(panel.sent.links.map(\.absoluteString) == ["claude://resume?session=\(ask)"])
    }

    @Test func returnOnATerminalSessionBringsItsTerminalForward() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        _ = panel.state.handle(.down)
        #expect(panel.state.items.first?.label == "Show in Terminal")
        _ = panel.state.handle(.run)
        #expect(panel.sent.activated == [7])
        #expect(panel.sent.links.isEmpty)
    }

    @Test func aBusySessionIsNotStartedASecondTime() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        _ = panel.state.handle(.terminal)
        #expect(panel.state.message?.contains("busy") == true)
        #expect(panel.sent.closed == 0)
        let other = panel.state.items.first { $0.action == .continueElsewhere }
        #expect(other?.blocked?.contains("busy") == true)
    }

    @Test func escapeStepsBack() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        panel.state.query = "cart"
        _ = panel.state.handle(.actions)
        #expect(panel.state.menu == .actions)
        _ = panel.state.handle(.back)
        #expect(panel.state.menu == nil)
        _ = panel.state.handle(.back)
        #expect(panel.state.query.isEmpty)
        #expect(panel.sent.closed == 0)
        _ = panel.state.handle(.back)
        #expect(panel.sent.closed == 1)
    }

    @Test func theMenuRunsWhatItsFieldFinds() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        _ = panel.state.handle(.actions)
        panel.state.menuQuery = "copy"
        #expect(panel.state.choices.map(\.action) == [.copy])
    }

    @Test func anAccountCanBeChosen() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        _ = panel.state.handle(.accounts)
        #expect(panel.state.menu == .accounts)
        // All accounts, Alpha, Beta.
        _ = panel.state.handle(.down)
        _ = panel.state.handle(.down)
        _ = panel.state.handle(.run)
        #expect(panel.state.panel.account == "beta")
        #expect(panel.state.panel.order.map(\.id) == [ask])
    }

    @Test func theListIsByProjectUntilToldOtherwiseAndRemembersIt() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        #expect(panel.state.panel.grouping == .project)
        #expect(panel.state.panel.order.map(\.heading.title) == ["Needs you", panel.box.home.lastPathComponent])
        _ = panel.state.handle(.down)
        _ = panel.state.handle(.group)
        #expect(panel.state.panel.grouping == .status)
        #expect(panel.state.panel.order.map(\.heading.title) == ["Needs you", "Working"])
        // The chosen row stays chosen.
        #expect(panel.state.panel.selected == work)
        panel.state.opened()
        #expect(panel.state.panel.grouping == .status)
        let again = WindowSettings()
        again.load(from: panel.app.dependencies.context.supportDir.appendingPathComponent("window-settings.json"))
        #expect(!again.panelByProject)
    }

    @Test func aNumberOpensThatRow() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        _ = panel.state.handle(.jump(2))
        #expect(panel.sent.activated == [7])
        _ = panel.state.handle(.jump(9))
        #expect(panel.sent.activated == [7])
    }
}

// MARK: Replying

private let done = "33333333-2222-3333-4444-555555555555"

/// A made-up Claude window for Beta's copy. Pressing Send writes the message to the session's file, as Claude does.
private final class FakeClaude: @unchecked Sendable {
    var screen = ReplyScreen(shows: true, boxes: 1, text: "", canSend: true)
    var trusted = true
    var front: Int32? = 500
    /// When set, the window shows the session only once this says the link has arrived, and Claude takes the front.
    var arrival: (() -> Bool)?
    var written: [String] = []
    var presses: [Int32] = []
    var records: Set<String> = []
    var broughtForward: [Int32] = []
    var onPress: (String) -> Void = { _ in }
    /// The question card on screen, and the choices pressed on it.
    var card = AnswerScreen(shows: true, cards: 1, choices: ["Keep it The one there now", "Replace it"])
    var picked: [Int] = []
    var onPick: (Int) -> Void = { _ in }

    var window: ClaudeWindow {
        ClaudeWindow(
            allowed: { self.trusted },
            look: { _, records in
                self.records = records
                if let arrival = self.arrival, arrival() {
                    self.arrival = nil
                    self.front = 9
                    self.screen = ReplyScreen(shows: true, boxes: 1, text: "", canSend: true)
                }
                return self.screen
            },
            write: { text, _, _ in
                self.written.append(text)
                self.screen.text = text
            },
            press: { pid, _ in
                self.presses.append(pid)
                self.onPress(self.screen.text)
                self.screen.text = ""
            },
            front: { self.front },
            bringForward: { self.broughtForward.append($0) },
            question: { _, records in
                self.records = records
                return self.card
            },
            choose: { index, _, _, _ in
                self.picked.append(index)
                self.onPick(index)
            }
        )
    }
}

/// The panel with one more session: finished, in Beta's Claude app, with a made-up window to reply into.
@MainActor
private func replying(_ claude: FakeClaude) async throws -> Panel {
    let panel = try await Panel(claude: claude.window)
    let config = panel.box.home.appendingPathComponent(".claude", isDirectory: true)
    try Panel.record(70, done, in: config, cwd: panel.box.home.path, status: "idle", ago: 30)
    try Panel.transcript(done, in: config, [
        ["type": "custom-title", "customTitle": "Release notes"],
        ["type": "assistant", "message": ["id": "d", "content": [["type": "text", "text": "Written."]]]],
    ])
    try panel.box.addSession("notes", to: panel.box.betaSessions, cli: done)
    let file = config.appendingPathComponent("projects/-tmp-shop/\(done).jsonl")
    claude.onPress = { text in
        let line: [String: Any] = ["type": "user", "message": ["content": text]]
        guard let data = try? JSONSerialization.data(withJSONObject: line), let handle = try? FileHandle(forWritingTo: file) else { return }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data + Data("\n".utf8))
        try? handle.close()
    }
    await panel.app.live.read()
    panel.state.opened()
    return panel
}

@MainActor
@Suite struct ReplyFromPanelTests {
    private func session(_ panel: Panel, _ id: String) throws -> PanelSession {
        try #require(panel.app.live.sessions.first { $0.id == id })
    }

    @Test func onlyASessionInTheClaudeAppThatIsNotAskingTakesAReply() async throws {
        let panel = try await replying(FakeClaude())
        defer { panel.box.cleanup() }
        #expect(panel.app.takesReply(try session(panel, done)))
        // One waits for permission, one runs in a terminal.
        #expect(!panel.app.takesReply(try session(panel, ask)))
        #expect(!panel.app.takesReply(try session(panel, work)))
    }

    @Test func aReplyGoesIntoThatSessionThroughItsOwnCopy() async throws {
        let claude = FakeClaude()
        let panel = try await replying(claude)
        defer { panel.box.cleanup() }
        let report = await panel.app.sendReply("Add the date too", to: try session(panel, done))
        #expect(report == .sent)
        #expect(claude.records == ["local_notes"])
        #expect(claude.written == ["Add the date too"])
        #expect(claude.presses == [9])
        #expect(panel.sent.links.isEmpty)
    }

    @Test func theSessionIsOpenedFirstAndTheAppInFrontStaysThere() async throws {
        let claude = FakeClaude()
        claude.screen = ReplyScreen(shows: false)
        let panel = try await replying(claude)
        defer { panel.box.cleanup() }
        let sent = panel.sent
        claude.arrival = { !sent.links.isEmpty }
        // This time the session's file never gets it.
        claude.onPress = { _ in }
        let report = await panel.app.sendReply("hi", to: try session(panel, done))
        #expect(sent.links.map(\.absoluteString) == ["claude://resume?session=\(done)"])
        #expect(claude.presses == [9])
        #expect(report == .unconfirmed)
        #expect(claude.broughtForward == [500])
    }

    @Test func goingToClaudeWhileItSendsIsNotUndone() async throws {
        let claude = FakeClaude()
        let panel = try await replying(claude)
        defer { panel.box.cleanup() }
        let write = claude.onPress
        claude.onPress = { text in
            claude.front = 9
            write(text)
        }
        #expect(await panel.app.sendReply("hi", to: try session(panel, done)) == .sent)
        #expect(claude.broughtForward.isEmpty)
    }

    @Test func wordsAlreadyInClaudesBoxAreLeftThere() async throws {
        let claude = FakeClaude()
        claude.screen.text = "half a thought"
        let panel = try await replying(claude)
        defer { panel.box.cleanup() }
        let report = await panel.app.sendReply("hi", to: try session(panel, done))
        #expect(report == .failed(ReplyRefusal.draft.sentence))
        #expect(claude.written.isEmpty)
        #expect(claude.presses.isEmpty)
    }

    @Test func aSessionWithNoDesktopRecordIsNotGuessedAt() async throws {
        let claude = FakeClaude()
        let panel = try await replying(claude)
        defer { panel.box.cleanup() }
        try FileManager.default.removeItem(at: panel.box.betaSessions.appendingPathComponent("local_notes.json"))
        guard case .failed = await panel.app.sendReply("hi", to: try session(panel, done)) else {
            Issue.record("sent without knowing which window shows it")
            return
        }
        #expect(claude.written.isEmpty)
    }
}

/// What the panel said once it was gone, and where it was opened again.
@MainActor
private final class After {
    var reopened: [String] = []
    var announced: [String] = []
}

@MainActor
@Suite struct ReplyBoxTests {
    private func open(_ claude: FakeClaude) async throws -> (Panel, After) {
        let panel = try await replying(claude)
        let after = After()
        panel.state.reopen = { id in
            after.reopened.append(id)
            panel.state.opened()
            panel.state.reveal(id)
        }
        panel.state.announce = { after.announced.append($0) }
        panel.state.select(done)
        return (panel, after)
    }

    @Test func tabIsTheKeyThatGoesIntoTheBox() {
        #expect(PanelKey.from(keyCode: 48, characters: "\t", command: false, shift: false) == .reply)
        #expect(PanelKey.from(keyCode: 48, characters: "\t", command: true, shift: false) == nil)
    }

    @Test func tabGoesInAndEscComesOutKeepingTheWords() async throws {
        let (panel, _) = try await open(FakeClaude())
        defer { panel.box.cleanup() }
        panel.state.handle(.reply)
        #expect(panel.state.replying)
        panel.state.draft = "Add the date"
        panel.state.handle(.back)
        #expect(!panel.state.replying)
        #expect(panel.state.draft == "Add the date")
        #expect(panel.sent.closed == 0)

        panel.state.handle(.reply)
        panel.state.select(ask)
        #expect(!panel.state.replying)
        // It waits for permission, so there is no box to go into.
        panel.state.handle(.reply)
        #expect(!panel.state.replying)
        panel.state.select(done)
        #expect(panel.state.draft == "Add the date")
    }

    @Test func returnSendsAndThePanelGetsOutOfTheWay() async throws {
        let claude = FakeClaude()
        let (panel, after) = try await open(claude)
        defer { panel.box.cleanup() }
        panel.state.handle(.reply)
        panel.state.draft = "Add the date\n"
        panel.state.handle(.run)
        #expect(panel.sent.closed == 1)
        await panel.state.delivery?.value
        #expect(claude.written == ["Add the date"])
        #expect(panel.state.drafts[done] == nil)
        #expect(panel.state.replyProblem == nil)
        #expect(after.reopened.isEmpty)
    }

    @Test func aReplyThatCannotGoBringsThePanelBackWithTheWordsAndTheReason() async throws {
        let claude = FakeClaude()
        claude.screen.text = "half a thought"
        let (panel, after) = try await open(claude)
        defer { panel.box.cleanup() }
        panel.state.handle(.reply)
        panel.state.draft = "hi"
        panel.state.handle(.run)
        await panel.state.delivery?.value
        #expect(after.reopened == [done])
        #expect(panel.state.draft == "hi")
        #expect(panel.state.replyProblem == ReplyRefusal.draft.sentence)
        panel.state.draft = "hi again"
        #expect(panel.state.replyProblem == nil)
    }

    @Test func anUnconfirmedReplyIsSaidAndKept() async throws {
        let claude = FakeClaude()
        let (panel, after) = try await open(claude)
        defer { panel.box.cleanup() }
        claude.onPress = { _ in }
        panel.state.handle(.reply)
        panel.state.draft = "hi"
        panel.state.handle(.run)
        await panel.state.delivery?.value
        #expect(after.announced.count == 1)
        #expect(after.reopened.isEmpty)
        #expect(panel.state.draft == "hi")
    }

    @Test func withoutThePermissionThePanelStaysAndSaysWhatToAllow() async throws {
        let claude = FakeClaude()
        claude.trusted = false
        let (panel, _) = try await open(claude)
        defer { panel.box.cleanup() }
        panel.state.handle(.reply)
        panel.state.draft = "hi"
        panel.state.handle(.run)
        #expect(panel.sent.closed == 0)
        #expect(panel.state.replyProblem?.contains("Accessibility") == true)
        #expect(claude.written.isEmpty)
    }

    @Test func aSecondReturnWhileOneIsGoingSendsNothingMore() async throws {
        let claude = FakeClaude()
        let (panel, _) = try await open(claude)
        defer { panel.box.cleanup() }
        panel.state.handle(.reply)
        panel.state.draft = "hi"
        panel.state.handle(.run)
        panel.state.handle(.reply)
        panel.state.handle(.run)
        await panel.state.delivery?.value
        #expect(claude.presses == [9])
    }

    @Test func aSessionThatEndsUnderTheBoxDoesNotHandTheKeyboardToAnother() async throws {
        let (panel, _) = try await open(FakeClaude())
        defer { panel.box.cleanup() }
        let other = "44444444-2222-3333-4444-555555555555"
        let config = panel.box.home.appendingPathComponent(".claude", isDirectory: true)
        try Panel.record(71, other, in: config, cwd: panel.box.home.path, status: "idle", ago: 60)
        await panel.app.live.read()
        panel.state.refreshed()
        panel.state.handle(.reply)
        try FileManager.default.removeItem(at: config.appendingPathComponent("sessions/70.json"))
        await panel.app.live.read()
        // With no line for it in the conversation list, it leaves the panel. Set after the wait: reading what runs
        // can set off a fresh read of the list.
        panel.app.workspace.sessions.sessions = []
        panel.state.refreshed()
        // The list moved on to the other one, which takes replies too.
        #expect(panel.state.panel.selected == other)
        #expect(!panel.state.replying)
    }

    @Test func aSessionThatEndsStaysChosenAmongTheRecentOnesWithoutABox() async throws {
        let (panel, _) = try await open(FakeClaude())
        defer { panel.box.cleanup() }
        panel.state.handle(.reply)
        panel.state.draft = "half"
        try FileManager.default.removeItem(at: panel.box.home.appendingPathComponent(".claude/sessions/70.json"))
        await panel.app.live.read()
        panel.app.workspace.sessions.sessions = [listedConversation(done, "notes", minutesAgo: 1)]
        panel.state.refreshed()
        #expect(panel.state.panel.selected == done)
        #expect(panel.state.selected?.state == .closed)
        #expect(!panel.state.replying)
        #expect(!panel.state.takesReply)
        #expect(panel.state.draft == "half")
    }

    @Test func aReplyToASessionThatStartedAskingSaysWhyWithoutABox() async throws {
        let claude = FakeClaude()
        let (panel, after) = try await open(claude)
        defer { panel.box.cleanup() }
        panel.state.handle(.reply)
        panel.state.draft = "hi"
        // It starts asking after the panel's last reading.
        try Panel.record(
            70, done, in: panel.box.home.appendingPathComponent(".claude", isDirectory: true), cwd: panel.box.home.path,
            status: "waiting", waitingFor: "permission prompt", ago: 1
        )
        panel.state.handle(.run)
        await panel.state.delivery?.value
        #expect(claude.written.isEmpty)
        #expect(after.reopened == [done])
        #expect(!panel.state.takesReply)
        #expect(panel.state.message == ReplyRefusal.asking.sentence)
        #expect(panel.state.draft == "hi")
    }

    @Test func aSessionThatStartsAskingTakesTheKeyboardBack() async throws {
        let (panel, _) = try await open(FakeClaude())
        defer { panel.box.cleanup() }
        panel.state.handle(.reply)
        try Panel.record(
            70, done, in: panel.box.home.appendingPathComponent(".claude", isDirectory: true), cwd: panel.box.home.path,
            status: "waiting", waitingFor: "permission prompt", ago: 1
        )
        await panel.app.live.read()
        panel.state.refreshed()
        #expect(!panel.state.replying)
    }
}

/// The panel drawn in a window that is never shown, to see where the keyboard really goes.
@MainActor
@Suite(.serialized) struct ReplyFocusTests {
    /// What the field with the keyboard holds, waiting a little for SwiftUI to move it where expected.
    private func typing(_ window: NSWindow, until expected: String) async throws -> String? {
        var held: String?
        for turn in 0..<60 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            held = (window.firstResponder as? NSTextView)?.string
            // A few turns first, so a keyboard that is about to move away is not counted.
            if turn >= 5, held == expected { break }
        }
        return held
    }

    /// Where the next letter goes: after the words, with none of them selected.
    private func cursor(_ window: NSWindow) -> NSRange? {
        (window.firstResponder as? NSTextView)?.selectedRange()
    }

    private func window(_ state: SessionPanelModel) -> NSWindow {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: SessionPanelView(state: state))
        host.frame = CGRect(origin: .zero, size: SessionPanelView.size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        return window
    }

    @Test func tabPutsTheKeyboardInTheBoxAndEscGivesItBack() async throws {
        let panel = try await replying(FakeClaude())
        defer { panel.box.cleanup() }
        panel.state.select(done)
        panel.state.draft = "a reply"
        let window = window(panel.state)
        #expect(try await typing(window, until: "") == "")
        panel.state.handle(.reply)
        #expect(try await typing(window, until: "a reply") == "a reply")
        #expect(panel.state.replying)
        #expect(cursor(window) == NSRange(location: 7, length: 0))
        panel.state.handle(.back)
        #expect(try await typing(window, until: "") == "")
    }

    /// It can come back seconds later, while something else is being typed: a Return meant for that must not send.
    @Test func aPanelThatComesBackLeavesTheKeyboardOnTheList() async throws {
        let panel = try await replying(FakeClaude())
        defer { panel.box.cleanup() }
        panel.state.select(done)
        panel.state.draft = "a reply"
        panel.state.opened()
        let window = window(panel.state)
        panel.state.reveal(done)
        #expect(try await typing(window, until: "") == "")
        #expect(!panel.state.replying)
        #expect(panel.state.draft == "a reply")
    }
}

/// One row of the conversation list, last used so many minutes ago.
private func listedConversation(_ cli: String, _ title: String, minutesAgo: Int) -> WorkSession {
    WorkSession(
        id: "local_\(title)", title: title, project: "shop", account: "beta", minutesAgo: minutesAgo, minutes: 5, messages: 2,
        tokensK: 1, files: 0, commits: 0, model: "", branch: "main", prompt: "Do \(title)", changed: [], holders: ["beta"],
        newerIn: nil, newerBy: nil, pinned: false, cliId: cli, cwd: "/tmp/shop"
    )
}

@MainActor
@Suite struct RecentSessionsTests {
    private let yesterday = "55555555-2222-3333-4444-555555555555"
    private let older = "66666666-2222-3333-4444-555555555555"

    private func history(_ panel: Panel) {
        panel.app.workspace.sessions.sessions = [
            listedConversation(older, "older", minutesAgo: 4000), listedConversation(yesterday, "yesterday", minutesAgo: 900),
        ]
    }

    /// As after a restart: the records of what ran are gone.
    private func stopEverything(_ panel: Panel) throws {
        let records = panel.box.home.appendingPathComponent(".claude/sessions", isDirectory: true)
        try FileManager.default.removeItem(at: records)
    }

    @Test func withNothingRunningTheRecentOnesAreThereAndTheFirstCanBeRead() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        try stopEverything(panel)
        try Panel.transcript(yesterday, in: panel.box.home.appendingPathComponent(".claude", isDirectory: true), [
            ["type": "assistant", "message": ["id": "y", "content": [["type": "text", "text": "The tax rules are in."]]]],
        ])
        await panel.app.live.read()
        history(panel)
        panel.state.opened()
        #expect(panel.state.panel.order.map(\.id) == [yesterday, older])
        #expect(panel.state.selected?.id == yesterday)
        for _ in 0..<100 where panel.state.looked[yesterday]?.said.isEmpty != false {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(panel.state.looked[yesterday]?.said == "The tax rules are in.")
    }

    @Test func whatStillRunsIsNotCalledRecentBeforeItHasBeenRead() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        // The app just started: what runs has not been read.
        let app = AppModel(dependencies: panel.app.dependencies)
        await app.refresh()
        app.workspace.sessions.sessions = [listedConversation(yesterday, "yesterday", minutesAgo: 900)]
        let state = SessionPanelModel(app: app)
        state.opened()
        #expect(state.panel.order.isEmpty)
        await app.live.read()
        app.workspace.sessions.sessions = [listedConversation(yesterday, "yesterday", minutesAgo: 900)]
        state.refreshed()
        #expect(state.panel.order.count == 3)
        #expect(state.panel.order.last?.id == yesterday)
        #expect(state.selected?.state.needsYou == true)
    }

    /// The first read of the list comes in two passes, and the panel does not wait for the slow one.
    @Test func whatTheListAlreadyHasShowsAtTheNextReadingOfWhatRuns() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        await panel.app.live.read()
        panel.app.workspace.sessions.sessions = []
        panel.state.opened()
        history(panel)
        panel.state.refreshed()
        #expect(panel.state.panel.order.map(\.id).suffix(2) == [yesterday, older])
    }

    @Test func oneTooOldToBeListedIsReachedBySearchingForIt() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        panel.app.workspace.sessions.sessions = (1...12).map { listedConversation("cli-\($0)", "talk \($0).", minutesAgo: $0 * 60) }
        panel.state.opened()
        #expect(panel.state.panel.order.count == 2 + SessionPanel.recentRows)
        panel.state.reveal("cli-12")
        #expect(panel.state.query == "talk 12.")
        #expect(panel.state.selected?.id == "cli-12")
    }

    @Test func theListArrivingWhileThePanelIsOpenAddsThemUnderneath() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        await panel.app.live.read()
        panel.state.opened()
        let running = panel.state.panel.order.map(\.id)
        let chosen = panel.state.panel.selected
        history(panel)
        panel.state.listed()
        #expect(panel.state.panel.order.map(\.id) == running + [yesterday, older])
        #expect(panel.state.panel.selected == chosen)
    }
}

@MainActor
@Suite struct PinAndQuickReplyTests {
    @Test func pinningKeepsThePanelOpenAndMovesTheRowUp() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        let cli = "77777777-2222-3333-4444-555555555555"
        panel.app.workspace.sessions.sessions = [listedConversation(cli, "older", minutesAgo: 4000)]
        panel.state.listed()
        panel.state.select(cli)
        #expect(panel.state.items.first { $0.action == .pin }?.label == "Pin to top")
        _ = panel.state.handle(.pin)
        #expect(panel.sent.closed == 0)
        #expect(panel.app.workspace.sessions.sessions.first?.pinned == true)
        #expect(panel.state.panel.selected == cli)
        #expect(panel.state.panel.order.first { $0.id == cli }?.heading == .state(.pinned))
        #expect(panel.state.items.first { $0.action == .pin }?.label == "Unpin")
    }

    @Test func oneTheListDoesNotHaveYetCannotBePinned() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        panel.app.workspace.sessions.sessions = []
        _ = panel.state.handle(.pin)
        #expect(panel.state.message == "It is not in your conversation list yet.")
        #expect(panel.sent.closed == 0)
    }

    @Test func commandAndANumberSendsAQuickReplyFromTheEmptyBox() async throws {
        let claude = FakeClaude()
        let panel = try await replying(claude)
        defer { panel.box.cleanup() }
        panel.state.select(done)
        _ = panel.state.handle(.reply)
        _ = panel.state.handle(.jump(2))
        await panel.state.delivery?.value
        #expect(claude.written == ["Commit and push"])
    }

    @Test func aQuickReplyDoesNotWriteOverWhatIsThere() async throws {
        let claude = FakeClaude()
        let panel = try await replying(claude)
        defer { panel.box.cleanup() }
        panel.state.select(done)
        _ = panel.state.handle(.reply)
        panel.state.draft = "Mine"
        _ = panel.state.handle(.jump(1))
        _ = panel.state.handle(.jump(5))
        await panel.state.delivery?.value
        #expect(claude.written.isEmpty)
        #expect(panel.state.draft == "Mine")
        #expect(panel.sent.closed == 0)
    }
}

@MainActor
@Suite struct NewSessionTests {
    @Test func commandNAsksWhatToDoWhereAndAsWhom() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        _ = panel.state.handle(.newSession)
        let composer = try #require(panel.state.composer)
        #expect(composer.folders.first == panel.box.home.path)
        #expect(panel.app.accounts.map(\.id).contains(composer.account))
        #expect(panel.sent.links.isEmpty && panel.sent.closed == 0)
    }

    @Test func returnOpensClaudeWithTheTaskFilledInForTheAccountChosen() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        _ = panel.state.handle(.newSession)
        panel.state.choose(account: panel.box.beta.id)
        panel.state.task = "Fix the tax\nand the total"
        _ = panel.state.handle(.run)
        await panel.app.desktopLinkTask?.value
        let link = try #require(panel.sent.links.last)
        let parts = try #require(URLComponents(url: link, resolvingAgainstBaseURL: false))
        #expect(parts.scheme == "claude" && parts.host == "code" && parts.path == "/new")
        #expect(parts.queryItems?.first { $0.name == "q" }?.value == "Fix the tax\nand the total")
        #expect(parts.queryItems?.first { $0.name == "folder" }?.value?.isEmpty == false)
        #expect(panel.sent.closed == 1)
        #expect(panel.state.composer == nil && panel.state.task.isEmpty)
    }

    @Test func escapeGoesBackToTheListAndKeepsWhatWasWritten() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        _ = panel.state.handle(.newSession)
        panel.state.task = "half"
        _ = panel.state.handle(.back)
        #expect(panel.state.composer == nil && panel.sent.closed == 0)
        panel.state.opened()
        _ = panel.state.handle(.newSession)
        #expect(panel.state.task == "half")
    }

    @Test func theAccountsMenuThereOffersAccountsOnlyAndLeavesTheListsFilterAlone() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        _ = panel.state.handle(.newSession)
        panel.state.choose(account: panel.app.accounts[0].id)
        _ = panel.state.handle(.accounts)
        #expect(panel.state.accountChoices == panel.app.accounts.map { Optional($0.id) })
        _ = panel.state.handle(.down)
        _ = panel.state.handle(.run)
        #expect(panel.state.menu == nil)
        #expect(panel.state.composer?.account == panel.app.accounts[1].id)
        #expect(panel.state.panel.account == nil)
    }

    @Test func foldersFromAListThatArrivesLateAreAddedUnderneath() async throws {
        let panel = try await Panel()
        defer { panel.box.cleanup() }
        let shop = panel.box.home.appendingPathComponent("shop", isDirectory: true)
        try FileManager.default.createDirectory(at: shop, withIntermediateDirectories: true)
        panel.app.workspace.sessions.sessions = []
        _ = panel.state.handle(.newSession)
        var earlier = listedConversation("88888888-2222-3333-4444-555555555555", "shop", minutesAgo: 60)
        earlier.cwd = shop.path
        panel.app.workspace.sessions.sessions = [earlier]
        panel.state.listed()
        #expect(panel.state.composer?.folders == [panel.box.home.path, shop.path])
        #expect(panel.state.composer?.folder == 0)
    }

    private func used(_ folder: String, ago: TimeInterval) -> PanelSession {
        PanelSession(id: folder, title: folder, project: "p", folder: folder, state: .closed, since: Date(timeIntervalSince1970: 1_800_000_000 - ago))
    }

    @Test func theFolderInHandComesFirstThenTheOnesUsedLately() {
        let sessions = [
            used("/w/a", ago: 500), used("/w/b", ago: 10), used("/w/b/.claude/worktrees/x-1", ago: 5), used("/gone", ago: 1),
            used("/s/scratch-workspaces/q", ago: 2), used("", ago: 3), used("/w/c", ago: 900),
        ]
        let folders = SessionPanelModel.projectFolders(preferred: "/w/a", sessions: sessions) { $0 != "/gone" }
        #expect(folders == ["/w/a", "/w/b", "/w/c"])
        let many = (1...20).map { used("/w/\($0)", ago: TimeInterval($0)) }
        #expect(SessionPanelModel.projectFolders(preferred: nil, sessions: many) { _ in true }.count == 12)
    }
}

// MARK: Answering

private let choosing = "44444444-2222-3333-4444-555555555555"

/// The panel with one more session, asking a question in Beta's Claude app, with a made-up card to answer on.
@MainActor
private func asking(_ claude: FakeClaude, several: Bool = false) async throws -> (Panel, After) {
    let panel = try await Panel(claude: claude.window)
    let config = panel.box.home.appendingPathComponent(".claude", isDirectory: true)
    try Panel.record(70, choosing, in: config, cwd: panel.box.home.path, status: "waiting", waitingFor: "your answer", ago: 30)
    var question: [String: Any] = ["question": "Keep the old file?", "options": [["label": "Keep it"], ["label": "Replace it"]]]
    question["multiSelect"] = several
    try Panel.transcript(choosing, in: config, [
        ["type": "custom-title", "customTitle": "Old file"],
        ["type": "assistant", "message": ["id": "q", "content": [["type": "tool_use", "id": "q1", "name": "AskUserQuestion", "input": ["questions": [question]]]]]],
    ])
    try panel.box.addSession("choosing", to: panel.box.betaSessions, cli: choosing)
    let file = config.appendingPathComponent("projects/-tmp-shop/\(choosing).jsonl")
    claude.onPick = { _ in
        let line: [String: Any] = ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "q1", "content": "ok"]]]]
        guard let data = try? JSONSerialization.data(withJSONObject: line), let handle = try? FileHandle(forWritingTo: file) else { return }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data + Data("\n".utf8))
        try? handle.close()
    }
    await panel.app.live.read()
    panel.state.opened()
    let after = After()
    panel.state.reopen = { id in
        after.reopened.append(id)
        panel.state.opened()
        panel.state.reveal(id)
    }
    panel.state.announce = { after.announced.append($0) }
    panel.state.select(choosing)
    return (panel, after)
}

@MainActor
@Suite struct AnswerFromPanelTests {
    @Test func onlyOneChoiceToMakeInTheClaudeAppIsAnsweredHere() async throws {
        let (panel, _) = try await asking(FakeClaude())
        defer { panel.box.cleanup() }
        #expect(panel.state.takesAnswer)
        #expect(!panel.state.takesReply)

        let (other, _) = try await asking(FakeClaude(), several: true)
        defer { other.box.cleanup() }
        #expect(!other.state.takesAnswer)
        _ = other.state.handle(.reply)
        #expect(!other.state.answering)
    }

    @Test func tabGoesToTheChoicesAndANumberAnswers() async throws {
        let claude = FakeClaude()
        let (panel, after) = try await asking(claude)
        defer { panel.box.cleanup() }
        _ = panel.state.handle(.reply)
        #expect(panel.state.answering && !panel.state.replying && claude.picked.isEmpty)
        panel.state.pick(1)
        await panel.state.delivery?.value
        #expect(claude.picked == [1])
        #expect(panel.sent.closed == 1)
        #expect(after.reopened.isEmpty && after.announced.isEmpty && !panel.state.answering)
    }

    @Test func theArrowsMoveAmongTheChoicesAndReturnAnswers() async throws {
        let claude = FakeClaude()
        let (panel, _) = try await asking(claude)
        defer { panel.box.cleanup() }
        _ = panel.state.handle(.reply)
        _ = panel.state.handle(.down)
        _ = panel.state.handle(.down)
        #expect(panel.state.answerIndex == 1 && panel.state.selected?.id == choosing)
        _ = panel.state.handle(.up)
        _ = panel.state.handle(.run)
        await panel.state.delivery?.value
        #expect(claude.picked == [0])
    }

    @Test func escLeavesTheChoicesAndNothingIsPressed() async throws {
        let claude = FakeClaude()
        let (panel, _) = try await asking(claude)
        defer { panel.box.cleanup() }
        _ = panel.state.handle(.reply)
        _ = panel.state.handle(.back)
        #expect(!panel.state.answering && panel.sent.closed == 0 && claude.picked.isEmpty)
        // A choice that is not there does nothing.
        panel.state.pick(2)
        #expect(panel.state.delivery == nil)
        // Choosing another row leaves them too.
        _ = panel.state.handle(.reply)
        panel.state.select(ask)
        #expect(!panel.state.answering)
    }

    @Test func otherChoicesInClaudeBringThePanelBackWithTheReason() async throws {
        let claude = FakeClaude()
        claude.card.choices = ["Keep it", "Delete it"]
        let (panel, after) = try await asking(claude)
        defer { panel.box.cleanup() }
        panel.state.pick(0)
        await panel.state.delivery?.value
        #expect(claude.picked.isEmpty)
        #expect(after.reopened == [choosing])
        #expect(panel.state.replyProblem == "Claude's choices are not the ones shown here. Answer in Claude.")
    }

    @Test func withoutAccessibilityItSaysWhereToAllowItAndStaysOpen() async throws {
        let claude = FakeClaude()
        claude.trusted = false
        let (panel, _) = try await asking(claude)
        defer { panel.box.cleanup() }
        panel.state.pick(0)
        #expect(panel.sent.closed == 0 && claude.picked.isEmpty)
        #expect(panel.state.replyProblem?.contains("Accessibility") == true)
    }
}
