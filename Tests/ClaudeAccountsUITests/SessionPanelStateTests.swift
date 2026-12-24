import Foundation
import Testing
@testable import ClaudeAccountsUI

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func session(_ id: String, _ state: PanelState, ago: TimeInterval = 60, account: String = "alpha", title: String? = nil) -> PanelSession {
    PanelSession(
        id: id, title: title ?? id, project: "shop-web", folder: "/x/shop-web", accountId: account, state: state,
        since: now.addingTimeInterval(-ago)
    )
}

private let live = [
    session("work-old", .working, ago: 600), session("ask", .question, ago: 100), session("push", .permission, ago: 300),
    session("work-new", .background, ago: 30), session("done", .finished, account: "beta"), session("quiet", .idle, ago: 9000),
]

@Suite struct SessionPanelStateTests {
    @Test func whatWaitsLongestComesFirstAndIsSelected() {
        var panel = SessionPanel()
        panel.arrange(live)
        #expect(panel.order.map(\.id) == ["push", "ask", "work-new", "work-old", "done", "quiet"])
        #expect(panel.order.map(\.group) == [.needsYou, .needsYou, .working, .working, .finished, .idle])
        #expect(panel.selected == "push")
    }

    @Test func rowsStayWhereTheyAreWhileStatesChange() {
        var panel = SessionPanel()
        panel.arrange(live)
        panel.selected = "work-old"
        var changed = live
        changed[0].state = .permission
        changed.removeAll { $0.id == "ask" }
        changed.append(session("fresh", .working))
        panel.follow(changed)
        // "work-old" now needs you but keeps its place; the new one joins the end of its own group.
        #expect(panel.order.map(\.id) == ["push", "work-new", "work-old", "fresh", "done", "quiet"])
        #expect(panel.selected == "work-old")
    }

    @Test func theSelectionMovesOnWhenItsRowGoes() {
        var panel = SessionPanel()
        panel.arrange(live)
        panel.selected = "ask"
        panel.follow(live.filter { $0.id != "ask" })
        #expect(panel.selected == "work-new")
        panel.selected = "quiet"
        panel.follow(live.filter { $0.id != "quiet" })
        #expect(panel.selected == "done")
    }

    @Test func arrowsStopAtTheEnds() {
        var panel = SessionPanel()
        panel.arrange(live)
        panel.move(-1)
        #expect(panel.selected == "push")
        panel.move(2)
        #expect(panel.selected == "work-new")
        panel.move(100)
        #expect(panel.selected == "quiet")
    }

    @Test func numbersPickRows() {
        var panel = SessionPanel()
        panel.arrange(live)
        #expect(panel.row(1) == "push")
        #expect(panel.row(6) == "quiet")
        #expect(panel.row(7) == nil)
    }

    @Test func typingReachesOldConversationsAndAnAccountCanBeChosen() {
        let old = [session("old-webhook", .closed, ago: 90_000, title: "Why the webhook ran twice"), session("old-other", .closed, title: "Other")]
        var panel = SessionPanel()
        panel.query = "webhook"
        panel.arrange(live, earlier: old)
        #expect(panel.order.map(\.id) == ["old-webhook"])
        #expect(panel.order.first?.group == .earlier)
        // Words found inside a conversation count too.
        panel.arrange(live, earlier: old, found: ["old-other"])
        #expect(panel.order.map(\.id) == ["old-other", "old-webhook"])
        panel.query = ""
        panel.account = "beta"
        panel.arrange(live, earlier: old)
        #expect(panel.order.map(\.id) == ["done"])
    }

    @Test func oldConversationsStayOutUntilSomethingIsTyped() {
        var panel = SessionPanel()
        panel.arrange([], earlier: [session("old", .closed)])
        #expect(panel.order.isEmpty)
        #expect(panel.selected == nil)
    }

    private var spread: [PanelSession] {
        func at(_ id: String, _ project: String, _ state: PanelState, ago: TimeInterval) -> PanelSession {
            var made = session(id, state, ago: ago)
            made.project = project
            return made
        }
        return [
            at("web-old", "web", .working, ago: 600), at("api-done", "Api", .finished, ago: 50), at("ask", "web", .question, ago: 100),
            at("api-work", "Api", .working, ago: 500), at("web-new", "web", .working, ago: 30), at("docs", "docs", .idle, ago: 9000),
        ]
    }

    @Test func byProjectWhatNeedsYouStaysOnTopAndProjectsGoByName() {
        var panel = SessionPanel()
        panel.grouping = .project
        panel.arrange(spread)
        #expect(panel.order.map(\.id) == ["ask", "api-work", "api-done", "docs", "web-new", "web-old"])
        #expect(panel.order.map(\.heading) == [
            .state(.needsYou), .project("Api"), .project("Api"), .project("docs"), .project("web"), .project("web"),
        ])
        #expect(panel.order.map(\.heading.title) == ["Needs you", "Api", "Api", "docs", "web", "web"])
        #expect(panel.row(2) == "api-work")
        // Old conversations found by typing keep to themselves at the end.
        panel.query = "o"
        var closed = session("old", .closed)
        closed.project = "Api"
        closed.title = "Old one"
        panel.arrange(spread, earlier: [closed])
        #expect(panel.order.last?.heading == .state(.earlier))
    }

    @Test func byProjectRowsStayPutAndNewOnesJoinTheirProject() {
        var panel = SessionPanel()
        panel.grouping = .project
        panel.arrange(spread)
        var changed = spread
        changed[0].state = .permission
        var fresh = session("api-fresh", .working)
        fresh.project = "Api"
        var other = session("cli", .working)
        other.project = "cli"
        var asks = session("late-ask", .question)
        asks.project = "zed"
        changed += [other, fresh, asks]
        panel.follow(changed)
        #expect(panel.order.map(\.id) == ["ask", "late-ask", "api-work", "api-done", "api-fresh", "cli", "docs", "web-new", "web-old"])
        #expect(panel.order.last?.heading == .project("web"))
    }

    @Test func runningProjectsNeverShareAColourHoweverManyOldOnesThereAre() {
        let old = (1...20).map { "old-\($0)" }
        let names = SessionPanelModel.colourOrder(running: ["portfolio", "Me", "Me", "api"], others: old + ["Me"])
        #expect(Array(names.prefix(3)) == ["Me", "api", "portfolio"])
        #expect(names.count == 23 && Set(names).count == 23)
        let colours = MenuBarHue.indices(names)
        #expect(Set(["Me", "api", "portfolio"].compactMap { colours[$0] }).count == 3)
    }

    @Test func keys() {
        #expect(PanelKey.from(keyCode: 5, characters: "g", command: true, shift: false) == .group)
        #expect(PanelKey.from(keyCode: 126, characters: nil, command: false, shift: false) == .up)
        #expect(PanelKey.from(keyCode: 125, characters: nil, command: false, shift: false) == .down)
        #expect(PanelKey.from(keyCode: 36, characters: "\r", command: false, shift: false) == .run)
        #expect(PanelKey.from(keyCode: 36, characters: "\r", command: true, shift: false) == .terminal)
        #expect(PanelKey.from(keyCode: 36, characters: "\r", command: true, shift: true) == .continueElsewhere)
        #expect(PanelKey.from(keyCode: 53, characters: "\u{1b}", command: false, shift: false) == .back)
        #expect(PanelKey.from(keyCode: 40, characters: "k", command: true, shift: false) == .actions)
        #expect(PanelKey.from(keyCode: 35, characters: "p", command: true, shift: false) == .accounts)
        #expect(PanelKey.from(keyCode: 16, characters: "y", command: true, shift: false) == .transcript)
        #expect(PanelKey.from(keyCode: 45, characters: "n", command: true, shift: false) == .newSession)
        #expect(PanelKey.from(keyCode: 8, characters: "c", command: true, shift: true) == .copy)
        #expect(PanelKey.from(keyCode: 8, characters: "c", command: true, shift: false) == nil)
        #expect(PanelKey.from(keyCode: 20, characters: "3", command: true, shift: false) == .jump(3))
        #expect(PanelKey.from(keyCode: 0, characters: "a", command: false, shift: false) == nil)
        // On a French keyboard the number keys type signs.
        #expect(PanelKey.from(keyCode: 18, characters: "&", command: true, shift: false) == .jump(1))
        #expect(PanelKey.from(keyCode: 25, characters: "ç", command: true, shift: false) == .jump(9))
    }
}
