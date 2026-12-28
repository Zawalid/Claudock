import Foundation
import Testing
@testable import ClaudeAccountsUI

@Suite struct AccountSummaryTests {
    private func summary(
        open: Bool = false, signedIn: Bool = true, problems: [String] = [], waiting: Int = 0, checked: Bool = true
    ) -> AccountSummary {
        AccountSummary(
            id: "work", label: "Work", badge: "W", color: .jade, isMain: false, command: "claude2", isChecked: checked,
            isOpen: open, openUnverified: false, problems: problems, isSignedIn: signedIn,
            waiting: (0..<waiting).map { WaitingConversation(id: "s\($0)", title: "T\($0)", project: "", date: nil, isContinued: $0 % 4 == 3, sourceLabel: "Personal") },
            conversationCount: 8, lastChange: nil
        )
    }

    @Test func stateWordsFollowTheOrderOfReasons() {
        #expect(summary(checked: false).stateWord == "Checking")
        #expect(summary(problems: ["x"]).stateWord == "Needs attention")
        #expect(summary(signedIn: false).stateWord == "Not signed in yet")
        #expect(summary(open: true).stateWord == "Open")
        #expect(summary().stateWord == "Closed")
    }

    @Test func stateTextCarriesTheWaitingCount() {
        #expect(summary(waiting: 12).stateText == "Closed, 12 waiting")
        #expect(summary().stateText == "Closed, up to date")
        #expect(summary(open: true, waiting: 3).stateText == "Open, 3 waiting")
    }

    @Test func lineTextSaysWhatHappensNext() {
        #expect(summary(waiting: 12).lineText == "12 conversations come in when you open it")
        #expect(summary(waiting: 1).lineText == "1 conversation comes in when you open it")
        #expect(summary(open: true, waiting: 2).lineText == "Quit and reopen to get 2 conversations")
        #expect(summary(signedIn: false).lineText == "Open it once and sign in")
    }

    @Test func whyNothingCanBeBroughtInIsSaid() {
        #expect(summary(open: true, waiting: 3).bringInReason == "Quit Work first.")
        #expect(summary(problems: ["x"], waiting: 3).bringInReason == "Work needs attention first.")
        #expect(summary(waiting: 3).bringInReason == nil)
    }

    @Test func waitingSplitsNewFromContinued() {
        let s = summary(waiting: 12)
        #expect(s.waitingNew == 9)
        #expect(s.waitingContinued == 3)
    }

    @Test func conversationsIsSingularForOne() {
        #expect(AccountSummary.conversations(1) == "1 conversation")
        #expect(AccountSummary.conversations(0) == "0 conversations")
    }
}

@Suite struct WhenTests {
    private let gb = Locale(identifier: "en_GB")

    private func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func stampAlwaysHasTheDate() {
        let formatted = When.stamp(date(10, 21, 40))
        #expect(formatted.contains("December"))
        #expect(formatted.hasSuffix(":40"))
    }

    @Test func listStampUsesDayWordsThenDate() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = date(12, 12, 0)
        #expect(When.listStamp(date(12, 9, 5), now: now, calendar: cal).hasPrefix("Today"))
        #expect(When.listStamp(date(11, 18, 2), now: now, calendar: cal).hasPrefix("Yesterday"))
        #expect(When.listStamp(date(3, 18, 2), now: now, calendar: cal) == "3 December")
    }
}
