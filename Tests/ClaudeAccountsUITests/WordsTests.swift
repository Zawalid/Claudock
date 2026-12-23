import Testing
@testable import ClaudeAccountsUI

struct WordsTests {
    @Test func aConversationThatRanForDaysIsGivenInDays() {
        #expect(Words.duration(52) == "52 min")
        #expect(Words.duration(131) == "2 h 11 min")
        #expect(Words.duration(47 * 60 + 5) == "47 h 05 min")
        #expect(Words.duration(48 * 60) == "2 days")
        #expect(Words.duration(1896 * 60 + 20) == "79 days")
    }

    @Test func aLabelUnderOneIsSingular() {
        #expect(Words.noun(1, "commit") == "commit")
        #expect(Words.noun(0, "commit") == "commits")
    }
}
