import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

private func stamp(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
}

private func answer(_ id: String, at date: Date, output: Int, model: String = "claude-opus-4-5-20251101") -> String {
    #"{"type":"assistant","timestamp":"\#(stamp(date))","message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":0,"output_tokens":\#(output),"cache_creation_input_tokens":0}}}"#
}

@Suite struct RealUsageTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC") ?? .current
        return c
    }

    @Test func groupsByDayAccountModelHourAndConversation() throws {
        let c = calendar
        let now = try #require(c.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 15)))
        func at(_ daysAgo: Int, _ hour: Int) throws -> Int {
            let day = try #require(c.date(byAdding: .day, value: -daysAgo, to: c.startOfDay(for: now)))
            return Int(try #require(c.date(byAdding: .hour, value: hour, to: day)).timeIntervalSince1970)
        }
        let records = [
            UsageRecord(account: "a", session: "s1", time: try at(0, 9), model: "claude-opus-4-5-20251101", tokens: 4_000),
            UsageRecord(account: "a", session: "s1", time: try at(0, 9), model: "claude-opus-4-5-20251101", tokens: 1_000),
            UsageRecord(account: "a", session: "s2", time: try at(0, 14), model: "claude-sonnet-4-5-20250929", tokens: 2_000),
            UsageRecord(account: "b", session: "s3", time: try at(3, 23), model: "", tokens: 700),
            UsageRecord(account: "gone", session: "s9", time: try at(1, 1), model: "x", tokens: 9_999),
            UsageRecord(account: "a", session: "old", time: try at(200, 1), model: "x", tokens: 5),
        ]

        let days = RealUsage.days(from: records, accounts: ["a", "b"], now: now, calendar: c)

        #expect(days.count == RealUsage.window)
        #expect(days[0].daysAgo == 0 && days[89].daysAgo == 89)
        #expect(days[0].tokensK == ["a": 7])
        #expect(days[0].modelTokens["a"] == ["Opus 4.5": 5_000, "Sonnet 4.5": 2_000])
        #expect(days[0].hourTokens["a"]?[9] == 5_000 && days[0].hourTokens["a"]?[14] == 2_000)
        #expect(days[0].conversationIds["a"] == ["s1", "s2"])
        #expect(days[3].tokensK == ["b": 1] && days[3].modelTokens["b"] == ["Unknown": 700] && days[3].hourTokens["b"]?[23] == 700)
        #expect(days[1].tokensK.isEmpty)
        #expect(days.flatMap { $0.tokensK.keys }.contains("gone") == false)
    }

    @Test func csvRowsListOnlyDaysWithUseOldestFirst() throws {
        let c = calendar
        let now = try #require(c.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 15)))
        var days = RealUsage.days(from: [], accounts: ["a", "b"], now: now, calendar: c)
        days[0].tokensK = ["a": 12, "b": 0]
        days[2].tokensK = ["a": 3, "b": 8]

        let rows = RealUsage.csvRows(days: days, range: 7, ids: ["a", "b"], label: { $0.uppercased() }, calendar: c)

        #expect(rows.map(\.date) == ["2026-12-18", "2026-12-18", "2026-12-20"])
        #expect(rows.map(\.account) == ["A", "B", "A"])
        #expect(rows.map(\.tokensK) == [3, 8, 12])
    }
}

@MainActor
@Suite struct UsageFilesModelTests {
    private func put(_ folder: URL, _ path: String, _ text: String) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test func transcriptsAreCountedIntoTheStore() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        // The fixture clock is fixed, and the page counts back from it.
        let now = box.dependencies().now()
        try put(cli.main, "projects/p/s1.jsonl", [answer("m1", at: now.addingTimeInterval(-600), output: 4_000), answer("m2", at: now.addingTimeInterval(-300), output: 1_000, model: "claude-sonnet-4-5-20250929")].joined(separator: "\n"))
        try put(cli.copy, "projects/q/s2.jsonl", answer("m3", at: now.addingTimeInterval(-86_400 * 3), output: 2_000))

        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        await model.usageFiles.reload()
        let watch = model.workspace.watch

        #expect(watch.measured)
        let summary = watch.summary(range: 7, ids: ["alpha", "beta"])
        #expect(summary.total == 7)
        #expect(summary.conversations == 2)
        #expect(summary.activeDays >= 2)
        #expect(Set(watch.modelUse(summary).map(\.name)) == ["Opus 4.5", "Sonnet 4.5"])
        #expect(watch.modelUse(summary).map(\.percent).reduce(0, +) == 100)
        let grid = watch.heat(summary)
        #expect(grid.cells.count == 7 * 24 && grid.sum > 0)
        let csv = model.usageFiles.csv(range: 7, ids: ["alpha", "beta"]) { model.accountLabel($0) }
        #expect(csv.hasPrefix("date,account,tokens_thousands\n") && csv.split(separator: "\n").count == 3)
    }

    @Test func aWindowIsSharedOutBetweenTheConversationsThatFilledIt() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let now = box.dependencies().now()
        try put(cli.main, "projects/p/s1.jsonl", answer("m1", at: now.addingTimeInterval(-3_300), output: 3_000))
        try put(cli.main, "projects/p/s2.jsonl", answer("m2", at: now.addingTimeInterval(-1_200), output: 1_000))
        // The window began between the first two readings: it was at nothing, then rose twice.
        func sample(_ ago: Double, _ five: Int) -> String {
            #"{"t":\#(Int((now.timeIntervalSince1970 - ago) * 1000)),"org":"o","u":{"fh":\#(five),"sd":5}}"#
        }
        let readings = [sample(4_200, 0), sample(3_600, 1), sample(2_700, 9), sample(1_800, 9), sample(900, 12)]
        try put(URL(fileURLWithPath: cli.alpha.dataDir), "plan-usage-history.json", #"{"version":2,"samples":[\#(readings.joined(separator: ","))]}"#)

        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        await model.usageFiles.reload()

        let breakdown = try #require(model.workspace.watch.breakdowns["alpha"]?[.five])
        #expect(breakdown.method == .measured)
        #expect(breakdown.total == 12)
        #expect(breakdown.shares.map(\.session) == ["s1", "s2"])
        #expect(breakdown.shares.map(\.points) == [8, 3])
        #expect(breakdown.elsewhere == 1)
        #expect(model.breakdownCard("alpha", window: .five).rows.map(\.percent) == [8, 3, 1])
    }

    @Test func theSecondOfASharedPairListsTheTokensWhenTheFirstDoesNot() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        try FileManager.default.createSymbolicLink(atPath: cli.copy.appendingPathComponent("projects").path, withDestinationPath: "../.claude/projects")
        let now = box.dependencies().now()
        try put(cli.main, "projects/p/s1.jsonl", answer("m1", at: now.addingTimeInterval(-600), output: 3_000))
        func sample(_ ago: Double, _ five: Int) -> String {
            #"{"t":\#(Int((now.timeIntervalSince1970 - ago) * 1000)),"org":"o","u":{"fh":\#(five),"sd":5}}"#
        }
        // Only the first has readings.
        try put(URL(fileURLWithPath: cli.alpha.dataDir), "plan-usage-history.json", #"{"version":2,"samples":[\#(sample(900, 0)),\#(sample(300, 4))]}"#)

        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        await model.usageFiles.reload()

        #expect(model.breakdownCard("alpha", window: .five).byTokens == false)
        let beta = model.breakdownCard("beta", window: .five)
        #expect(beta.byTokens)
        #expect(beta.rows.map(\.percent) == [100])
    }

    @Test func terminalConversationsAreListedAndUsageIsMeasuredPerProject() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let now = box.dependencies().now()
        func user(_ text: String, cwd: String) -> String {
            #"{"type":"user","timestamp":"\#(stamp(now.addingTimeInterval(-900)))","cwd":"\#(cwd)","message":{"role":"user","content":"\#(text)"}}"#
        }
        try put(cli.main, "projects/p/t1.jsonl", [user("fix the blur", cwd: "/work/Mizzle"), answer("a1", at: now.addingTimeInterval(-800), output: 6_000)].joined(separator: "\n"))
        try put(cli.main, "projects/p/t2.jsonl", [user("write docs", cwd: "/work/Veil"), answer("a2", at: now.addingTimeInterval(-700), output: 2_000)].joined(separator: "\n"))
        try put(cli.copy, "projects/q/t3.jsonl", [user("more blur", cwd: "/work/Mizzle"), answer("a3", at: now.addingTimeInterval(-600), output: 3_000)].joined(separator: "\n"))

        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        await model.sessionFiles.reload()
        await model.usageFiles.reload()

        let sessions = model.workspace.sessions.sessions
        #expect(sessions.count == 3)
        let blur = try #require(sessions.first { $0.cliId == "t1" })
        #expect(blur.id == "cli_t1" && blur.project == "Mizzle" && blur.title == "fix the blur" && blur.bringable == false && blur.holders == ["alpha"])
        let watch = model.workspace.watch
        let summary = watch.summary(range: 7, ids: ["alpha", "beta"])
        let uses = watch.projectUse(summary, sessions: sessions)
        #expect(uses.map(\.name) == ["Mizzle", "Veil"])
        #expect(uses.first?.tokensK == 9 && uses.first?.chats == 2 && uses.first?.accounts == ["alpha", "beta"])
        #expect(uses.last?.tokensK == 2 && uses.last?.chats == 1)
        let beta = watch.summary(range: 7, ids: ["beta"])
        #expect(watch.projectUse(beta, sessions: sessions).map(\.name) == ["Mizzle"])
    }

    @Test func limitMessagesGiveWhoIsOutAndForHowLong() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let now = box.dependencies().now()
        // The fixture clock is at some hour: reset at 23:00 UTC is ahead of or behind it, so use the epoch form.
        let back = Int(now.addingTimeInterval(7_200).timeIntervalSince1970)
        func hit(_ ago: Int, _ text: String, id: String) -> String {
            #"{"type":"assistant","timestamp":"\#(stamp(now.addingTimeInterval(-Double(ago))))","error":"rate_limit","isApiErrorMessage":true,"message":{"id":"\#(id)","model":"<synthetic>","content":[{"type":"text","text":"\#(text)"}]}}"#
        }
        try put(cli.main, "projects/p/s1.jsonl", [
            answer("a1", at: now.addingTimeInterval(-3_600), output: 4_000),
            hit(600, "Claude AI usage limit reached|\(back)", id: "e1"),
        ].joined(separator: "\n"))
        // Beta hit a weekly limit two days ago, then went on working after the reset.
        try put(cli.copy, "projects/q/s2.jsonl", [
            hit(86_400 * 2, "You've hit your weekly limit · resets 9am (UTC)", id: "e2"),
            answer("b1", at: now.addingTimeInterval(-1_800), output: 1_000),
        ].joined(separator: "\n"))

        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        await model.usageFiles.reload()
        let watch = model.workspace.watch

        #expect(watch.limitEvents.count == 2)
        let out = try #require(watch.outNow("alpha", now: now))
        #expect(out.kind == .five && out.resetsAt == Date(timeIntervalSince1970: TimeInterval(back)))
        #expect(watch.outNow("beta", now: now) == nil)
        #expect(watch.limitEvents.last?.kind == .week && watch.limitEvents.last?.account == "beta")
        // Alpha spent 4 k an hour ago; counted by hours of the clock, the last 5 hours hold it, the last hour may not.
        #expect(watch.counted("alpha", hours: 5, now: now) == 4_000)
        #expect(watch.counted("beta", hours: 5, now: now) == 1_000)
        // An answer after the hit means the limit is over, even before its stated reset.
        try put(cli.main, "projects/p/s3.jsonl", answer("a2", at: now.addingTimeInterval(-60), output: 10))
        await model.usageFiles.reload()
        #expect(model.workspace.watch.outNow("alpha", now: now) == nil)
    }
}

