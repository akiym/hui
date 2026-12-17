import Testing

@testable import HuiCore

@Suite struct ShellQuoteTests {
    @Test func wrapsInSingleQuotes() {
        #expect(ShellQuote.single("/Applications/hui.app/hui-attach") == "'/Applications/hui.app/hui-attach'")
        #expect(ShellQuote.single("/a b/$HOME/`x`") == "'/a b/$HOME/`x`'")
    }

    @Test func closesAndReopensAroundASingleQuote() {
        #expect(ShellQuote.single("/Users/me/Bob's Apps/hui-attach") == #"'/Users/me/Bob'\''s Apps/hui-attach'"#)
        #expect(ShellQuote.single("'; touch /tmp/x; '") == #"''\''; touch /tmp/x; '\'''"#)
    }
}
