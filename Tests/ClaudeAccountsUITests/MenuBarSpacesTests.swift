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

    @Test func aLimitIsComparedWithAnEvenPace() async throws {
        // Alpha's window began two hours ago and has used 80; Beta's an hour ago and has used 6.
        try await spaces([(130, ["fh": 0, "sd": 40]), (120, ["fh": 2, "sd": 40]), (60, ["fh": 40, "sd": 45]), (0, ["fh": 80, "sd": 50])],
                         [(70, ["fh": 0, "sd": 10]), (60, ["fh": 1, "sd": 10]), (1, ["fh": 6, "sd": 12])]) { model, spaces in
            let alpha = try #require(spaces.first)
            #expect(alpha.fivePace?.words == "40% ahead of pace")
            #expect(alpha.read == "read just now" && !alpha.stale)
            #expect(spaces.last?.fivePace?.words == "14% in reserve")
            // Without a seen week reset there is no pace for the week.
            #expect(alpha.weekPace == nil)
            #expect(model.planBest(spaces.map(\.card))?.accountId == "beta")
            #expect(model.menuBarGauges.map(\.used) == [80, 12])
        }
    }

    @Test func anOldNumberHasNoPaceAndSaysHowOldItIs() async throws {
        try await spaces([(200, ["fh": 0, "sd": 20]), (190, ["fh": 5, "sd": 20]), (90, ["fh": 60, "sd": 30])], []) { model, spaces in
            let alpha = try #require(spaces.first)
            #expect(alpha.fivePace == nil)
            #expect(alpha.stale && alpha.read == "read 1 h 30 min ago")
            #expect(spaces.last?.isEmpty == true && spaces.last?.read == nil)
            #expect(model.menuBarGauges == [MenuBarGauge(label: "Alpha", used: 60), MenuBarGauge(label: "Beta", used: nil)])
        }
    }

    @Test func tokensAreSummedByDayAndProject() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())
        #expect(model.menuBarStats(["alpha"]) == nil)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: box.dependencies().now())
        let days = (0..<20).map { ago in
            var day = UsageDay(daysAgo: ago, date: calendar.date(byAdding: .day, value: -ago, to: today) ?? today, tokensK: ["alpha": ago == 0 ? 30 : ago == 8 ? 90 : 10, "beta": 5])
            day.sessionTokens = ["alpha": ["s\(ago % 2)": ago == 0 ? 30_000 : 10_000]]
            day.conversationIds = ["alpha": ["s\(ago % 2)"]]
            return day
        }
        model.workspace.watch.loadMeasured(days)

        let alpha = try #require(model.menuBarStats(["alpha"]))
        #expect(alpha.today == 30 && alpha.week == 90 && alpha.conversations == 2)
        #expect(alpha.days.count == 14 && alpha.days.last?.id == 0 && alpha.busiest == 90)
        // No conversation is known, so no folder can be named.
        #expect(alpha.projects.isEmpty)
        #expect(model.menuBarStats(["alpha", "beta"])?.week == 125)
    }

    @Test func conversationsAreReadBeforeThePanelIsOpened() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        let model = AppModel(dependencies: box.dependencies())
        #expect(!model.sessionFiles.loaded)
        await model.refreshForMenuBar(panelOpened: false)
        #expect(model.sessionFiles.loaded)
    }
}
