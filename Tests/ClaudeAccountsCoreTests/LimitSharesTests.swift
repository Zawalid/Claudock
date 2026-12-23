import Foundation
import Testing
@testable import ClaudeAccountsCore

/// Times are seconds from the start of the window, which is at 1000.
@Suite struct LimitSharesTests {
    private let start = 1000

    private func answer(_ session: String, _ time: Int, _ tokens: Int, model: String = "claude-opus") -> UsageRecord {
        UsageRecord(account: "main", session: session, time: time, model: model, tokens: tokens)
    }

    private func readings(_ list: [(Int, Double)]) -> [PlanSample] { list.map { PlanSample(time: $0.0, percent: $0.1) } }

    @Test func eachRiseIsSplitBetweenWhoWasWritingByTokens() throws {
        let result = try #require(limitBreakdown(
            records: [answer("a", 1100, 300), answer("b", 1200, 100), answer("b", 2100, 50)],
            samples: readings([(1900, 8), (2800, 11)]), start: start, startKnown: true, now: 3000
        ))
        #expect(result.method == .measured)
        #expect(result.total == 11)
        #expect(result.shares.map(\.session) == ["a", "b"])
        #expect(result.shares.map(\.points) == [6, 5])
        #expect(result.elsewhere == 0)
    }

    @Test func aRiseWithNobodyWritingIsNotFromHere() throws {
        let result = try #require(limitBreakdown(
            records: [answer("a", 1100, 10)], samples: readings([(1900, 4), (2800, 9)]), start: start, startKnown: true, now: 3000
        ))
        #expect(result.shares.map(\.points) == [4])
        #expect(result.elsewhere == 5)
        #expect(result.total == 9)
    }

    /// The number is whole: work that did not move it counts toward the next step up.
    @Test func workBetweenTwoEqualReadingsCountsTowardTheNextRise() throws {
        let result = try #require(limitBreakdown(
            records: [answer("a", 1100, 10), answer("b", 2000, 30), answer("c", 2900, 10)],
            samples: readings([(1900, 2), (2800, 2), (3700, 6)]), start: start, startKnown: true, now: 4000
        ))
        let points = Dictionary(uniqueKeysWithValues: result.shares.map { ($0.session, $0.points) })
        #expect(points == ["a": 2, "b": 3, "c": 1])
    }

    @Test func aSmallDipShrinksWhatWasSharedOut() throws {
        let result = try #require(limitBreakdown(
            records: [answer("a", 1100, 10)], samples: readings([(1900, 8), (2800, 7)]), start: start, startKnown: true, now: 3000
        ))
        #expect(result.total == 7)
        #expect(result.shares.map(\.points) == [7])
    }

    /// The last reading of the window before can fall just inside this one's start.
    @Test func aLargeDropIsTheWindowStartingOver() throws {
        let result = try #require(limitBreakdown(
            records: [answer("before", 1100, 500), answer("after", 2000, 10)],
            samples: readings([(1900, 80), (2800, 5)]), start: start, startKnown: true, now: 3000
        ))
        #expect(result.total == 5)
        #expect(result.shares.map(\.session) == ["after"])
        #expect(result.shares.map(\.points) == [5])
        #expect(result.elsewhere == 0)
    }

    @Test func readingsFromBeforeTheWindowAndAfterNowAreLeftOut() throws {
        let result = try #require(limitBreakdown(
            records: [answer("old", 900, 500), answer("a", 1100, 10), answer("later", 5000, 500)],
            samples: readings([(800, 90), (1900, 3), (6000, 50)]), start: start, startKnown: true, now: 3000
        ))
        #expect(result.total == 3)
        #expect(result.shares.map(\.session) == ["a"])
    }

    @Test func readingsFarApartAreSaidToBeRough() throws {
        let close = try #require(limitBreakdown(
            records: [answer("a", 1100, 10)], samples: readings([(1900, 3), (2800, 5)]), start: start, startKnown: true, now: 3000
        ))
        #expect(!close.rough)
        let far = try #require(limitBreakdown(
            records: [answer("a", 1100, 10)], samples: readings([(9000, 30)]), start: start, startKnown: true, now: 10_000
        ))
        #expect(far.rough)
    }

    @Test func withoutReadingsOrAKnownStartItIsSharesOfTokens() throws {
        let records = [answer("a", 1100, 300), answer("b", 1200, 100)]
        let none = try #require(limitBreakdown(records: records, samples: [], start: start, startKnown: true, now: 3000))
        #expect(none.method == .tokens)
        #expect(none.total == 100)
        #expect(none.shares.map(\.points) == [75, 25])

        let unknown = try #require(limitBreakdown(records: records, samples: readings([(1900, 8)]), start: start, startKnown: false, now: 3000))
        #expect(unknown.method == .tokens)
    }

    @Test func aConversationCarriesTheModelThatWroteMostOfIt() throws {
        let result = try #require(limitBreakdown(
            records: [answer("a", 1100, 10, model: "claude-haiku"), answer("a", 1200, 90, model: "claude-opus")],
            samples: [], start: start, startKnown: true, now: 3000
        ))
        #expect(result.shares.map(\.model) == ["claude-opus"])
    }

    @Test func thereIsNothingToShowWithNoWorkAndNoReading() {
        #expect(limitBreakdown(records: [], samples: [], start: start, startKnown: true, now: 3000) == nil)
    }

    @Test func theHistoryOfAFileHoldsBothWindowsOfTheNewestOrganisation() throws {
        let json = """
        {"version":2,"samples":[{"t":1000000,"org":"old","u":{"fh":90,"sd":90}},{"t":3000000,"org":"new","u":{"fh":4}},
        {"t":2000000,"org":"new","u":{"fh":2,"sd":1}}]}
        """
        let history = try #require(PlanUsageFile.history(from: Data(json.utf8)))
        #expect(history.fiveHour == [PlanSample(time: 2000, percent: 2), PlanSample(time: 3000, percent: 4)])
        #expect(history.week == [PlanSample(time: 2000, percent: 1)])
    }
}
