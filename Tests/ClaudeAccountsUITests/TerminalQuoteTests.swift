import Testing
@testable import ClaudeAccountsUI

/// Text from a file must stay one word in the shell, however it is spelled.
@Suite struct TerminalQuoteTests {
    @Test func aQuoteWithAnAccentGluedToItIsStillEscaped() {
        #expect(TerminalLauncher.quote("a'\u{301};b") == "'a'\\''\u{301};b'")
    }

    @Test func aLetterGluedInFrontOfASemicolonDoesNotLetItThrough() {
        // U+0D4E is a letter that joins the character after it into one.
        #expect(RealPlugins.line(command: "claude", ["x\u{D4E};rm", "plain@1.0"]) == "claude 'x\u{D4E};rm' plain@1.0")
    }
}
