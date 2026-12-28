import Foundation
import Testing
@testable import ClaudeAccountsCore

private func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text) ?? .distantPast }

private let report = """
You are currently using your subscription to power your Claude Code usage

Current session: 12% used · 2h 25m of 5h · resets Dec 28 at 3:20pm (Europe/Paris)
Current week (all models): 64% used · day 6 of 7 · resets Dec 30 at 9am (Europe/Paris)
Current week (Opus): 3% used · resets Dec 30 at 9am (Europe/Paris)
Current week (Fable): 7% used · resets Dec 30 at 9am (Europe/Paris)

What's contributing to your usage?
Last 24h · 10 requests · 1 sessions
  98%  Start fresh when you switch tasks · run /clear
"""

@Suite struct UsageReportTests {
    @Test func theReportGivesEachLimitAndWhenItStartsOver() throws {
        let now = at("2026-12-28T12:55:00+01:00")
        let reading = try #require(parseUsageReport(report, now: now))
        #expect(reading.takenAt == now)
        #expect(reading.fiveHour == .init(percent: 12, resetsAt: at("2026-12-28T15:20:00+01:00")))
        #expect(reading.week == .init(percent: 64, resetsAt: at("2026-12-30T09:00:00+01:00")))
        #expect(reading.weekOpus == .init(percent: 3, resetsAt: at("2026-12-30T09:00:00+01:00")))
        #expect(reading.weekSonnet == nil)
    }

    @Test func aReportWithNoLimitsIsNoReading() {
        let signedOut = "Estimated cost:        $0.0000\nUsage:                 0 input, 0 output"
        #expect(parseUsageReport(signedOut, now: at("2026-12-28T12:00:00Z")) == nil)
    }

    @Test func aWindowWithNothingUsedNeedsNoReset() throws {
        let reading = try #require(parseUsageReport("Current session: 0% used", now: at("2026-12-28T12:00:00Z")))
        #expect(reading.fiveHour == .init(percent: 0))
        #expect(reading.week == nil)
    }

    @Test func aResetWithNoDayIsTheNextSuchTime() throws {
        let text = "Current session: 40% used · resets 2am (Europe/Paris)"
        let reading = try #require(parseUsageReport(text, now: at("2026-12-28T23:00:00+01:00")))
        #expect(reading.fiveHour?.resetsAt == at("2026-12-29T02:00:00+01:00"))
    }

    @Test func aResetInJanuaryReadInDecemberIsNextYear() throws {
        let text = "Current week (all models): 10% used · resets Jan 2 at 9:30am (Europe/Paris)"
        let reading = try #require(parseUsageReport(text, now: at("2026-12-30T12:00:00+01:00")))
        #expect(reading.week?.resetsAt == at("2027-01-02T09:30:00+01:00"))
    }
}

@Suite struct LatestReadingTests {
    private let asked = PlanReading(
        takenAt: at("2026-12-28T10:00:00Z"),
        fiveHour: .init(percent: 20, resetsAt: at("2026-12-28T13:00:00Z")),
        week: .init(percent: 50, resetsAt: at("2026-12-30T08:00:00Z"))
    )

    @Test func whatWasAskedLastReplacesAnOlderSavedNumber() throws {
        var saved = PlanReading(takenAt: at("2026-12-28T08:00:00Z"), fiveHour: .init(percent: 99), week: .init(percent: 48))
        saved.weekFullBy = at("2026-12-29T20:00:00Z")
        let latest = try #require(PlanReading.latest(saved: saved, asked: asked, now: at("2026-12-28T10:05:00Z")))
        #expect(latest.takenAt == asked.takenAt)
        #expect(latest.fiveHour == asked.fiveHour)
        #expect(latest.week == asked.week)
        #expect(latest.weekFullBy == saved.weekFullBy)
    }

    @Test func aNewerSavedNumberKeepsTheExactReset() throws {
        let saved = PlanReading(
            takenAt: at("2026-12-28T10:15:00Z"),
            fiveHour: .init(percent: 31, resetsAt: at("2026-12-28T13:14:00Z")), week: .init(percent: 52)
        )
        let latest = try #require(PlanReading.latest(saved: saved, asked: asked, now: at("2026-12-28T10:20:00Z")))
        #expect(latest.takenAt == saved.takenAt)
        #expect(latest.fiveHour == .init(percent: 31, resetsAt: at("2026-12-28T13:00:00Z")))
        #expect(latest.week == .init(percent: 52, resetsAt: at("2026-12-30T08:00:00Z")))
    }

    @Test func aSavedNumberFromAWindowThatHasSinceEndedIsDropped() throws {
        let saved = PlanReading(takenAt: at("2026-12-28T12:00:00Z"), fiveHour: .init(percent: 80), week: .init(percent: 55))
        let latest = try #require(PlanReading.latest(saved: saved, asked: asked, now: at("2026-12-28T14:00:00Z")))
        #expect(latest.fiveHour == nil)
        #expect(latest.week?.percent == 55)
    }

    @Test func anAskedWindowThatHasEndedIsDropped() throws {
        let latest = try #require(PlanReading.latest(saved: nil, asked: asked, now: at("2026-12-28T14:00:00Z")))
        #expect(latest.fiveHour == nil)
        #expect(latest.week == asked.week)
    }

    @Test func withNothingAskedTheSavedNumbersStand() {
        let saved = PlanReading(takenAt: at("2026-12-28T12:00:00Z"), week: .init(percent: 55))
        #expect(PlanReading.latest(saved: saved, asked: nil, now: at("2026-12-28T14:00:00Z")) == saved)
        #expect(PlanReading.latest(saved: nil, asked: nil, now: at("2026-12-28T14:00:00Z")) == nil)
    }
}

@Suite struct AskingClaudeTests {
    private let home = URL(fileURLWithPath: "/Users/x", isDirectory: true)

    @Test func askingPassesOnOnlyWhatItNeeds() throws {
        let second = AccountCopy(id: "b", label: "B", badge: "B", isDefault: false, dataDir: "/d/b", cliConfigDir: "~/.claude-b")
        let main = AccountCopy(id: "a", label: "A", badge: "A", isDefault: true, dataDir: "/d/a")
        let base = [
            "USER": "x", "PATH": "/usr/bin", "HTTPS_PROXY": "http://proxy:8080",
            "ANTHROPIC_API_KEY": "k", "ANTHROPIC_BASE_URL": "u", "CLAUDE_CODE_OAUTH_TOKEN": "t",
            "CLAUDE_CONFIG_DIR": "/elsewhere", "CLAUDE_CODE_USE_BEDROCK": "1", "SECRET": "s",
        ]
        let other = try #require(usageEnvironment(program: "/c/claude", account: second, home: home, base: base))
        #expect(other["CLAUDE_CONFIG_DIR"] == "/Users/x/.claude-b")
        #expect(other["USER"] == "x" && other["HOME"] == "/Users/x" && other["HTTPS_PROXY"] == "http://proxy:8080")
        #expect(other.keys.filter { $0.hasPrefix("ANTHROPIC") || $0 == "SECRET" }.isEmpty)
        #expect(other.keys.filter { $0.hasPrefix("CLAUDE") } == ["CLAUDE_CONFIG_DIR"])
        let first = try #require(usageEnvironment(program: "/c/claude", account: main, home: home, base: base))
        #expect(first.keys.filter { $0.hasPrefix("CLAUDE") }.isEmpty)
        // Times come back in UTC, so it does not matter whose list of time zones is the older one.
        #expect(first["TZ"] == "UTC")
    }

    @Test func theKeychainNameIsThereEvenWhenTheAppHasNone() throws {
        let main = AccountCopy(id: "a", label: "A", badge: "A", isDefault: true, dataDir: "/d/a")
        let environment = try #require(usageEnvironment(program: "/c/claude", account: main, home: home, base: [:]))
        #expect(environment["USER"] == NSUserName())
    }

    @Test func askingIsNotASessionSomebodyStarted() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("asked-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ours = usageFolder().path
        // Claude Code writes a record for the usage command too. A person working in a folder of the same name shows.
        for (pid, cwd, entrypoint) in [(101, ours, "sdk-cli"), (102, "/Users/x/shop", "sdk-cli"), (103, ours, "cli")] {
            let record: [String: Any] = ["pid": pid, "sessionId": "s\(pid)", "cwd": cwd, "entrypoint": entrypoint]
            try JSONSerialization.data(withJSONObject: record).write(to: folder.appendingPathComponent("sessions/\(pid).json"))
        }
        #expect(readLiveRecords(in: folder).map(\.pid) == [102, 103])
    }

    @Test func itIsRunFromAFolderOfItsOwn() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("asked-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("claude")
        try Data("#!/bin/sh\nbasename \"$PWD\"\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        #expect(askClaudeForUsage(script.path, environment: [:]).text == "claude-accounts-usage\n")
    }

    @Test func everythingTheProgramPrintsComesBack() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("asked-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("claude")
        try Data("#!/bin/sh\necho \"args: $1 $2\"\necho \"second line\"\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let output = claudeOutput(script.path, ["-p", "/usage"], environment: [:])
        #expect(output.status == 0)
        #expect(output.text == "args: -p /usage\nsecond line\n")
    }
}
