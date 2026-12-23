import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

@Suite struct RetentionRowTests {
    @Test func accountsThatAgreeShowTheirValue() throws {
        let row = try #require(RealRetention.build([("Main", .standard), ("Second", .days(30))]))
        #expect(row.selected == 30)
        #expect(row.choices.map(\.title) == ["30 days", "90 days", "1 year", "Keep all"])
        #expect(!row.detail.contains("Now:"))
    }

    @Test func accountsThatDifferAreListed() throws {
        let row = try #require(RealRetention.build([("Main", .standard), ("Second", .days(365))]))
        #expect(row.selected == nil)
        #expect(row.prompt == "Differs")
        #expect(row.detail.hasSuffix(" Now: Main 30 days, Second 1 year."))
    }

    @Test func aValueSetByHandIsOfferedInItsPlace() throws {
        let row = try #require(RealRetention.build([("Main", .days(60))]))
        #expect(row.selected == 60)
        #expect(row.choices.map(\.title) == ["30 days", "60 days", "90 days", "1 year", "Keep all"])
    }

    @Test func anyVeryLongValueCountsAsKeepingAll() throws {
        let row = try #require(RealRetention.build([("Main", .days(99999))]))
        #expect(row.selected == RealRetention.keepAll)
        #expect(row.choices.count == 4)
    }

    @Test func badAndUnreadableValuesAreSaid() throws {
        let bad = try #require(RealRetention.build([("Main", .notValid)]))
        #expect(bad.selected == nil && bad.prompt == "Choose")
        #expect(bad.detail.hasSuffix(" Main has a value Claude Code does not accept."))

        let unreadable = try #require(RealRetention.build([("Main", .days(90)), ("Second", .unreadable)]))
        #expect(unreadable.selected == 90)
        #expect(unreadable.detail.hasSuffix(" The settings.json of Second cannot be read, so it is left alone."))
    }

    @Test func thereIsNoRowWithoutAClaudeCodeFolder() {
        #expect(RealRetention.build([]) == nil)
    }
}

@Suite struct RetentionActivityTests {
    @Test func theChangeIsNamedInActivity() {
        let (kind, what) = ActivityReal.describe(label: "retention", paths: ["/x/.claude/settings.json"], whoText: "Main and Second", undoCopy: false)
        #expect(kind == .settings)
        #expect(what == "Changed how long conversations are kept on Main and Second")
    }
}
