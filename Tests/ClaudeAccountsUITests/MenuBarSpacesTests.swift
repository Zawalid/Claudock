import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

@MainActor
@Suite struct MenuBarSpacesTests {
    private func write(_ rows: [(Int, [String: Double])], to folder: URL, now: Date) throws {
        try JSONSerialization.data(withJSONObject: [
            "version": 2,
            "samples": rows.map { ["t": (now.timeIntervalSince1970 - Double($0.0) * 60) * 1000, "org": "o", "u": $0.1] as [String: Any] },
        ]).write(to: folder.appendingPathComponent("plan-usage-history.json"))
    }

    /// Alpha's and Beta's numbers as samples of (minutes ago, percentages).
    private func spaces(_ alpha: [(Int, [String: Double])], _ beta: [(Int, [String: Double])], _ check: (AppModel, [AppModel.MenuBarSpace]) throws -> Void) async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        let now = box.dependencies().now()
        if !alpha.isEmpty { try write(alpha, to: box.alphaData, now: now) }
        if !beta.isEmpty { try write(beta, to: box.betaData, now: now) }
        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        await model.usageFiles.reload()
        try check(model, model.menuBarSpaces)
    }

    @Test func aFastPaceSaysWhenTheWindowFillsAndTheOtherAccountIsOffered() async throws {
        // Alpha's window began two hours ago and has used 80; Beta's has used little.
        try await spaces([(130, ["fh": 0, "sd": 40]), (120, ["fh": 2, "sd": 40]), (60, ["fh": 40, "sd": 45]), (0, ["fh": 80, "sd": 50])],
                         [(70, ["fh": 0, "sd": 10]), (60, ["fh": 1, "sd": 10]), (1, ["fh": 6, "sd": 12])]) { model, spaces in
            let alpha = try #require(spaces.first)
            #expect(alpha.verdict.headline == "Full in about 30 min")
            #expect(alpha.verdict.detail == "At this pace, 2 h 30 min before it starts over")
            #expect(alpha.verdict.bad)
            #expect(alpha.chart?.points.map(\.percent) == [0, 2, 40, 80])
            #expect(alpha.chart?.fills == true)
            #expect(spaces.last?.verdict.headline == "Lasts until it resets")
            // The test accounts have no app to open, so it is named without offering to use it.
            #expect(model.relayVerdict(spaces).headline == "Beta has the most room")
            let lane = try #require(model.relay(spaces).first)
            #expect(lane.segments.map(\.kind) == [.free, .blocked, .free])
            #expect(model.menuBarGauges.map(\.used) == [80, 12])
        }
    }

    @Test func aFullWindowSaysWhenItComesBack() async throws {
        try await spaces([(200, ["fh": 0, "sd": 20]), (190, ["fh": 5, "sd": 20]), (2, ["fh": 100, "sd": 30])], []) { model, spaces in
            let alpha = try #require(spaces.first)
            #expect(alpha.verdict.headline.hasPrefix("Back at "))
            #expect(alpha.verdict.detail == "Out of the 5 hour limit for 1 h 50 min more")
            #expect(model.relay(spaces).first?.segments.map(\.kind) == [.blocked, .free])
            #expect(spaces.last?.isEmpty == true && spaces.last?.verdict.headline == "No reading yet")
            #expect(model.relay(spaces).last?.segments.map(\.label) == ["no reading"])
            #expect(model.menuBarGauges == [MenuBarGauge(label: "Alpha", used: 100), MenuBarGauge(label: "Beta", used: nil)])
        }
    }

    @Test func anOldNumberIsNotTurnedIntoAPace() async throws {
        try await spaces([(200, ["fh": 0, "sd": 20]), (190, ["fh": 5, "sd": 20]), (90, ["fh": 60, "sd": 30])], []) { _, spaces in
            let alpha = try #require(spaces.first)
            #expect(alpha.chart?.projection == nil)
            #expect(alpha.verdict.headline == "40% of 5 hours left")
        }
    }

    @Test func aNearlySpentWeekComesFirstAndItsDaysAreCounted() async throws {
        let day = 24 * 60
        try await spaces([(5 * day + 70, ["fh": 0, "sd": 95]), (5 * day + 60, ["fh": 0, "sd": 0]), (4 * day, ["fh": 0, "sd": 50]), (3, ["fh": 9, "sd": 93])], []) { _, spaces in
            let alpha = try #require(spaces.first)
            #expect(alpha.verdict == AppModel.Verdict(headline: "7% of the week left", detail: "The week starts over in 1 d 23 h", bad: true))
            let week = try #require(alpha.week)
            #expect(week.left == "7% for 1 d 23 h")
            #expect(week.days.compactMap(\.used) == [0, 50, 0, 0, 0, 43])
            #expect(week.days.map(\.isToday) == [false, false, false, false, false, true, false])
        }
    }
}
