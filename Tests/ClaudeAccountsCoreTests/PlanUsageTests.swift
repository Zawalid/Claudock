import Foundation
import Testing
@testable import ClaudeAccountsCore

@Suite struct PlanUsageTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// `samples` are (minutes ago, organisation, numbers).
    private func file(_ samples: [(Int, String, [String: Double])], version: Int = 2) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "version": version,
            "samples": samples.map { ["t": (now.timeIntervalSince1970 - Double($0.0) * 60) * 1000, "org": $0.1, "u": $0.2] as [String: Any] },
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
        let day = 24 * 60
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

    @Test func numbersOfWindowsThatAreOverAreLeftOut() throws {
        let day = 24 * 60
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

    @Test func theRunningWindowKeepsItsSamplesAndTheWeekItsDays() throws {
        let day = 24 * 60
        // The week started over two and a half days ago: 20 used the first day, nothing read the second, 30 since.
        let data = try file([
            (2 * day + 720 + 10, "o", ["sd": 90, "fh": 0]), (2 * day + 720, "o", ["sd": 0, "fh": 0]), (2 * day, "o", ["sd": 20, "fh": 0]),
            (130, "o", ["sd": 30, "fh": 0]), (120, "o", ["sd": 31, "fh": 3]), (4, "o", ["sd": 50, "fh": 12]),
        ])

        let reading = try #require(PlanUsageFile.reading(from: data, now: now))

        #expect(reading.fiveHourTrace.map(\.percent) == [3, 12])
        #expect(reading.weekDays == [20, 0, 30, nil, nil, nil, nil])
    }
}
