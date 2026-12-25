import Foundation
import Testing
@testable import ClaudeAccountsCore

/// A made-up desktop window: what it shows changes the way the real one does.
private final class FakeWindow: @unchecked Sendable {
    var screen = ReplyScreen(shows: true, boxes: 1, text: "", canSend: true)
    var readable = true
    /// What opening the session makes of the window.
    var opened: ReplyScreen?
    /// What the box holds after a write, when the app changes the text.
    var rewrites: String?
    var stops: [ReplyRefusal?] = []
    var takes = true
    var records = true
    /// A busy session's file gains a queued line that is not this message.
    var noise = false
    /// The window goes to another session once something is written.
    var leaves = false
    /// How long reading the window takes.
    var slow: Duration?
    private(set) var looks = 0
    private(set) var written: [String] = []
    private(set) var presses = 0
    private(set) var opens = 0
    private var has = false

    var door: ReplyDoor {
        ReplyDoor(
            look: {
                self.looks += 1
                if let slow = self.slow { try? await Task.sleep(for: slow) }
                return self.readable ? self.screen : nil
            },
            open: {
                self.opens += 1
                if let next = self.opened { self.screen = next }
            },
            write: { text in
                self.written.append(text)
                self.screen.text = text.isEmpty ? "" : self.rewrites ?? text
                if self.leaves { self.screen = ReplyScreen(shows: false) }
            },
            press: {
                self.presses += 1
                guard self.takes else { return }
                self.screen.text = ""
                self.has = self.records
            },
            check: { self.stops.isEmpty ? nil : self.stops.removeFirst() },
            arrived: { self.has || self.noise },
            pause: { _ in await Task.yield() }
        )
    }
}

@Suite struct ReplyTests {
    @Test func sendsIntoASessionAlreadyOnScreen() async {
        let window = FakeWindow()
        #expect(await deliverReply("Run the tests\nthen commit", through: window.door) == .sent)
        #expect(window.written == ["Run the tests\nthen commit"])
        #expect(window.presses == 1)
        #expect(window.opens == 0)
    }

    @Test func opensTheSessionWhenAnotherIsShown() async {
        let window = FakeWindow()
        window.screen = ReplyScreen(shows: false)
        window.opened = ReplyScreen(shows: true, boxes: 1, text: "", canSend: true)
        #expect(await deliverReply("hi", through: window.door) == .sent)
        #expect(window.opens == 1)
    }

    @Test func nothingIsWrittenWhenNothingShouldBeSent() async {
        let cases: [(ReplyRefusal, (FakeWindow) -> Void)] = [
            (.asking, { $0.stops = [.asking] }),
            (.gone, { $0.stops = [.gone] }),
            (.unreadable, { $0.readable = false }),
            (.notShown, { $0.screen = ReplyScreen(shows: false) }),
            (.noBox, { $0.screen = ReplyScreen(shows: true, boxes: 0) }),
            (.sideBySide, { $0.screen = ReplyScreen(shows: true, boxes: 2, text: "", canSend: true) }),
            (.draft, { $0.screen.text = "half a thought" }),
        ]
        for (refusal, arrange) in cases {
            let window = FakeWindow()
            arrange(window)
            #expect(await deliverReply("hi", through: window.door) == .refused(refusal), "\(refusal)")
            #expect(window.written.isEmpty, "\(refusal)")
            #expect(window.presses == 0, "\(refusal)")
        }
        let window = FakeWindow()
        #expect(await deliverReply(" \n ", through: window.door) == .refused(.empty))
        #expect(window.written.isEmpty)
    }

    @Test func wordsThatAreNotTheMessageAreLeftInTheBox() async {
        // They may be Claude's rewording, or what was typed there at that moment: neither is emptied.
        let changed = FakeWindow()
        changed.rewrites = "something else"
        #expect(await deliverReply("hi", through: changed.door) == .refused(.notTaken))
        #expect(changed.written == ["hi"])
        #expect(changed.presses == 0)

        let gone = FakeWindow()
        gone.leaves = true
        #expect(await deliverReply("hi", through: gone.door) == .refused(.movedAway))
        #expect(gone.written == ["hi"])
        #expect(gone.presses == 0)
    }

    @Test func theMessageIsTakenBackOutWhenItCannotBeSent() async {
        let noButton = FakeWindow()
        noButton.screen.canSend = false
        #expect(await deliverReply("hi", through: noButton.door) == .refused(.noSend))
        #expect(noButton.written == ["hi", ""])

        // It starts asking between the writing and the pressing.
        let asks = FakeWindow()
        asks.stops = [nil, .asking]
        #expect(await deliverReply("hi", through: asks.door) == .refused(.asking))
        #expect(asks.written == ["hi", ""])
        #expect(asks.presses == 0)
    }

    @Test func aBoxThatSpacesParagraphsItsOwnWayStillCounts() async {
        let window = FakeWindow()
        window.rewrites = "one\n\n\ntwo"
        #expect(await deliverReply("one\ntwo", through: window.door) == .sent)
    }

    @Test func aPressThatDoesNothingIsNotCalledSent() async {
        let window = FakeWindow()
        window.takes = false
        #expect(await deliverReply("hi", through: window.door) == .refused(.notSent))
        #expect(window.presses == 1)
        #expect(window.written == ["hi", ""])
    }

    @Test func anotherQueuedLineIsNotTakenForThisMessage() async {
        let window = FakeWindow()
        window.takes = false
        window.noise = true
        #expect(await deliverReply("hi", through: window.door) == .refused(.notSent))
        #expect(window.presses == 1)
    }

    @Test func aMessageTheSessionNeverShowsIsUnconfirmedAndNotRetried() async {
        let window = FakeWindow()
        window.records = false
        #expect(await deliverReply("hi", through: window.door) == .unconfirmed)
        #expect(window.presses == 1)
    }

    @Test func aWindowThatIsSlowToReadIsNotWaitedOnForEver() async {
        let window = FakeWindow()
        window.screen = ReplyScreen(shows: false)
        window.slow = .milliseconds(40)
        #expect(await deliverReply("hi", through: window.door, patience: .milliseconds(100)) == .refused(.notShown))
        #expect(window.looks < 8)
        #expect(window.written.isEmpty)
    }

    // MARK: The session's file

    private func file(_ lines: [[String: Any]]) throws -> (url: URL, before: Int) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("reply-\(UUID().uuidString).jsonl")
        let old = #"{"type":"user","message":{"content":"run it again"}}"# + "\n"
        var text = old
        for line in lines { text += String(decoding: try JSONSerialization.data(withJSONObject: line), as: UTF8.self) + "\n" }
        try Data(text.utf8).write(to: url)
        return (url, old.utf8.count)
    }

    @Test func theSessionFileHasTheMessageInWhicheverShapeItIsWritten() throws {
        let message = "Add \"retry\" to a/b\néchéance"
        let shapes: [[String: Any]] = [
            ["type": "user", "message": ["content": message]],
            ["type": "user", "message": ["content": [["type": "text", "text": "<system-reminder>x</system-reminder>\n\n" + message]]]],
            ["type": "queue-operation", "operation": "enqueue", "content": message],
            ["type": "attachment", "attachment": ["type": "queued_command", "prompt": message]],
        ]
        for shape in shapes {
            let (url, before) = try file([shape])
            #expect(replyArrived(in: url, since: before, text: message, busy: false), "\(shape["type"] ?? "")")
            try FileManager.default.removeItem(at: url)
        }
    }

    @Test func oldLinesAndClaudeSayingItBackDoNotCount() throws {
        let (url, before) = try file([["type": "assistant", "message": ["content": "run it again"]]])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(!replyArrived(in: url, since: before, text: "run it again", busy: false))
        #expect(replyArrived(in: url, since: 0, text: "run it again", busy: false))
    }

    @Test func aBusySessionNeedOnlyQueueIt() throws {
        let (url, before) = try file([["type": "queue-operation", "operation": "enqueue"]])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(replyArrived(in: url, since: before, text: "hi", busy: true))
        #expect(!replyArrived(in: url, since: before, text: "hi", busy: false))
    }

    // MARK: Which window shows it

    @Test func aWindowShowsASessionByItsAddress() {
        let ids: Set<String> = ["local_abc"]
        #expect(showsSession(URL(string: "https://claude.ai/epitaxy/local_abc")!, among: ids))
        #expect(showsSession(URL(string: "https://claude.ai/epitaxy/local_abc?tab=diff")!, among: ids))
        #expect(!showsSession(URL(string: "https://claude.ai/epitaxy/local_abcd")!, among: ids))
        #expect(!showsSession(URL(string: "https://claude.ai/chat/local_abc")!, among: ids))
        #expect(!showsSession(URL(string: "https://claude.ai/epitaxy/new")!, among: []))
    }

    @Test func theDesktopRecordsOfAConversationAreThoseOfThatCopy() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("reply-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Beta/claude-code-sessions/acc/org", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, cli) in [("one", "c-1"), ("two", "c-2"), ("three", "c-1")] {
            let record: [String: Any] = ["sessionId": "local_\(name)", "cliSessionId": cli, "cwd": "/w"]
            try JSONSerialization.data(withJSONObject: record).write(to: folder.appendingPathComponent("local_\(name).json"))
        }
        let copy = AccountCopy(id: "beta", label: "Beta", badge: "B", isDefault: false, dataDir: root.appendingPathComponent("Beta").path)
        #expect(desktopRecordIds(of: "c-1", account: copy, home: root) == ["local_one", "local_three"])
        #expect(desktopRecordIds(of: "c-9", account: copy, home: root).isEmpty)
    }
}
