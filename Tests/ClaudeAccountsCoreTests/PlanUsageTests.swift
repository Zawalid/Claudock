import Foundation
import Testing
@testable import ClaudeAccountsCore

@Suite struct PlanUsageTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// `samples` are (minutes ago, organisation, numbers).
    private func file(_ samples: [(Double, String, [String: Double])], version: Int = 2) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "version": version,
            "samples": samples.map { ["t": (now.timeIntervalSince1970 - $0.0 * 60) * 1000, "org": $0.1, "u": $0.2] as [String: Any] },
        ])
    }

    @Test func theNewestSampleGivesThePercentagesAndTheFiveHourEndFollowsItsStart() throws {
        let data = try file([(130, "o", ["fh": 0, "sd": 80]), (120, "o", ["fh": 3, "sd": 81]), (4, "o", ["fh": 12, "sd": 84, "so": 7])])

        let reading = try #require(PlanUsageFile.reading(from: data, now: now))

        #expect(reading.takenAt == now.addingTimeInterval(-240))
        // Seen starting 120 minutes ago; the samples around it are ten minutes apart.
        #expect(reading.fiveHour == .init(percent: 12, resetsAt: now.addingTimeInterval(180 * 60)))
        #expect(reading.week == .init(percent: 84))
        #expect(reading.weekOpus == .init(percent: 7))
        #expect(reading.weekSonnet == nil)
    }

    @Test func aDropOfTheWeekTellsWhenItStartsOverNext() throws {
        let day = 24.0 * 60
        let data = try file([(6 * day + 60, "o", ["sd": 90]), (6 * day, "o", ["sd": 0]), (1, "o", ["sd": 40])])

        let reading = try #require(PlanUsageFile.reading(from: data, now: now))

        #expect(reading.week == .init(percent: 40, resetsAt: now.addingTimeInterval(86_400)))
    }

    @Test func aStartNobodySawAndADropAcrossALongGapAreNotGuessed() throws {
        let data = try file([(3000, "o", ["fh": 0, "sd": 70]), (10, "o", ["fh": 30, "sd": 5])])

        let reading = try #require(PlanUsageFile.reading(from: data, now: now))

        #expect(reading.fiveHour == .init(percent: 30))
        #expect(reading.week == .init(percent: 5))
    }

    @Test func aWeekThatKeepsRisingSaysWhenItWouldBeFull() throws {
        let day = 24.0 * 60
        // Ten points a day over two days, with thirty left.
        let rising = try file([(2 * day, "o", ["sd": 50]), (day, "o", ["sd": 62]), (0, "o", ["sd": 70])])
        let full = try #require(PlanUsageFile.reading(from: rising, now: now)?.weekFullBy)
        #expect(abs(full.timeIntervalSince(now) - 3 * 86_400) < 1)

        // A few hours are not a habit, and neither is a week that hardly moves.
        #expect(PlanUsageFile.reading(from: try file([(300, "o", ["sd": 50]), (0, "o", ["sd": 70])]), now: now)?.weekFullBy == nil)
        #expect(PlanUsageFile.reading(from: try file([(2 * day, "o", ["sd": 50]), (0, "o", ["sd": 52])]), now: now)?.weekFullBy == nil)
        // The week starts over tomorrow, before it would be full.
        let ending = try file([(6 * day + 60, "o", ["sd": 90]), (6 * day, "o", ["sd": 0]), (2 * day, "o", ["sd": 50]), (0, "o", ["sd": 70])])
        #expect(PlanUsageFile.reading(from: ending, now: now)?.weekFullBy == nil)
    }

    @Test func aSaveALittleOverFifteenMinutesLaterStillShowsWhereTheWindowBegan() throws {
        // The app saves every fifteen minutes, often some seconds late.
        let data = try file([(135.9, "o", ["fh": 0]), (120, "o", ["fh": 3]), (4, "o", ["fh": 12])])

        let reading = try #require(PlanUsageFile.reading(from: data, now: now))

        #expect(reading.fiveHour == .init(percent: 12, resetsAt: now.addingTimeInterval(180 * 60)))
    }

    @Test func aStartFromAnEarlierWindowIsNotTakenForThisOne() throws {
        // A day with no readings between: the start seen back then cannot be of the window read four minutes ago.
        let data = try file([(1500, "o", ["fh": 0]), (1485, "o", ["fh": 10]), (4, "o", ["fh": 99])])

        let reading = try #require(PlanUsageFile.reading(from: data, now: now))

        #expect(reading.fiveHour == .init(percent: 99))
    }

    @Test func aNumberIsTooOldToUseOnlyWhenItsWindowWasNeverSeenToBeginAndTimeHasPassed() throws {
        func reading(_ samples: [(Double, String, [String: Double])]) throws -> PlanReading {
            try #require(PlanUsageFile.reading(from: try file(samples), now: now))
        }
        #expect(try reading([(1600, "o", ["fh": 70]), (154, "o", ["fh": 99])]).fiveHourIsOld(now: now))
        // Fresh: an open app would not have saved again by now.
        #expect(try !reading([(29, "o", ["fh": 99])]).fiveHourIsOld(now: now))
        // A window whose end is known is still that window.
        #expect(try !reading([(250, "o", ["fh": 0]), (240, "o", ["fh": 3]), (154, "o", ["fh": 60])]).fiveHourIsOld(now: now))
        // Over five hours old there is no number at all to call old.
        #expect(try !reading([(301, "o", ["fh": 99])]).fiveHourIsOld(now: now))
    }

    @Test func numbersOfWindowsThatAreOverAreLeftOut() throws {
        let day = 24.0 * 60
        let old = try #require(PlanUsageFile.reading(from: try file([(8 * day, "o", ["fh": 50, "sd": 50])]), now: now))
        #expect(old.fiveHour == nil && old.week == nil)

        // The week started over eight days ago, so it did again yesterday, after the newest sample.
        let passed = try file([(8 * day + 30, "o", ["sd": 90]), (8 * day, "o", ["sd": 0]), (2 * day, "o", ["sd": 60])])
        #expect(PlanUsageFile.reading(from: passed, now: now)?.week == nil)
    }

    @Test func onlyTheNewestOrganisationCountsAndOtherShapesAreRefused() throws {
        let data = try file([(9, "a", ["fh": 90]), (5, "b", ["fh": 4]), (30, "a", ["fh": 80])])
        #expect(PlanUsageFile.reading(from: data, now: now)?.fiveHour?.percent == 4)
        #expect(PlanUsageFile.reading(from: try file([(5, "a", ["fh": 4])], version: 3), now: now) == nil)
        #expect(PlanUsageFile.reading(from: Data("{}".utf8), now: now) == nil)
        #expect(PlanUsageFile.read(dataDir: URL(fileURLWithPath: "/nowhere/at/all"), now: now) == nil)
    }
}
