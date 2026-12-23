import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

private func share(_ session: String, _ points: Double, model: String = "claude-opus-4-5-20251101") -> LimitShare {
    LimitShare(session: session, model: model, points: points)
}

private let names = ["s1": BreakdownName(title: "Fix the checkout flow", project: "shop-app")]

@Suite struct RealBreakdownTests {
    @Test func rowsAreWholeNumbersThatAddUpToTheReading() {
        let breakdown = LimitBreakdown(method: .measured, total: 10, shares: [share("s1", 3.4), share("s2", 3.3), share("s3", 2.3)], elsewhere: 1)
        let card = RealBreakdown.card(breakdown, window: .five, names: names, sharedWith: [], counted: true)
        #expect(card.head == "has used 10% of its 5 hours")
        #expect(card.rows.map(\.percent) == [4, 3, 2, 1])
        #expect(card.rows.map(\.title) == ["Fix the checkout flow", "A conversation with no title", "A conversation with no title", "Not from Claude Code on this Mac"])
        #expect(card.rows.map(\.detail) == ["shop-app, Opus 4.5", "Opus 4.5", "Opus 4.5", "Chat, another device, or no reading at that time"])
        #expect(card.rows.map(\.kind) == [.conversation, .conversation, .conversation, .elsewhere])
        #expect(card.note == nil)
    }

    @Test func thoseAfterTheFirstFiveAndThoseUnderOnePointAreGatheredTogether() {
        let shares = (1...7).map { share("s\($0)", 10) } + [share("s8", 0.4)]
        let card = RealBreakdown.card(LimitBreakdown(method: .measured, total: 70.4, shares: shares), window: .week, names: [:], sharedWith: [], counted: true)
        #expect(card.head == "has used 70% of its week")
        #expect(card.rows.count == 6)
        #expect(card.rows.last?.kind == .smaller)
        #expect(card.rows.last?.title == "3 smaller conversations")
        #expect(card.rows.last?.percent == 20)
        #expect(card.rows.map(\.percent).reduce(0, +) == 70)
        // They can still be looked at, one by one.
        #expect(card.smaller.map(\.id) == ["s6", "s7", "s8"])
        #expect(card.smaller.map(\.percent) == [10, 10, 0])
        #expect(card.smaller.allSatisfy { $0.kind == .conversation })
    }

    @Test func tokenSharesSayTheyAreNotOfTheLimit() {
        let breakdown = LimitBreakdown(method: .tokens, total: 100, shares: [share("s1", 75), share("s2", 25)])
        let five = RealBreakdown.card(breakdown, window: .five, names: names, sharedWith: [], counted: true)
        #expect(five.head == "is listed by tokens")
        #expect(five.note == "There are not enough readings to share out the limit, so these are shares of the tokens in the last 5 hours.")
        #expect(five.rows.map(\.percent) == [75, 25])
        let week = RealBreakdown.card(breakdown, window: .week, names: names, sharedWith: [], counted: true)
        #expect(week.note == "There are not enough readings to share out the limit, so these are shares of the tokens in the last 7 days.")
    }

    @Test func sharedConversationsAndRoughReadingsAreSaid() {
        let breakdown = LimitBreakdown(method: .measured, total: 5, shares: [share("s1", 5)], rough: true)
        let card = RealBreakdown.card(breakdown, window: .five, names: names, sharedWith: ["Second"], counted: true)
        #expect(card.note == "Readings were far apart, so this leans on token counts. Some of these may have run on Second, which shares these conversations.")
    }

    @Test func theSecondOfASharedPairDoesNotRepeatTheTokenList() {
        let breakdown = LimitBreakdown(method: .tokens, total: 100, shares: [share("s1", 100)])
        let card = RealBreakdown.card(breakdown, window: .five, names: names, sharedWith: ["Main"], counted: false)
        #expect(card.rows.isEmpty)
        #expect(card.head == "is listed by tokens")
        #expect(card.note == "It shares conversations with Main, where their tokens are listed.")
    }

    @Test func nothingUsedAndNothingKnownAreSaidPlainly() {
        let zero = RealBreakdown.card(LimitBreakdown(method: .measured, total: 0, shares: []), window: .five, names: [:], sharedWith: [], counted: true)
        #expect(zero.head == "has used 0% of its 5 hours" && zero.rows.isEmpty)
        let none = RealBreakdown.card(nil, window: .week, names: [:], sharedWith: [], counted: true)
        #expect(none.head == "has nothing to show for its week" && none.rows.isEmpty)
    }
}
