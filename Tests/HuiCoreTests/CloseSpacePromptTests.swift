import Testing

@testable import HuiCore

@Suite struct CloseSpacePromptTests {
    @Test func copy() {
        let p = CloseSpacePrompt(spaceName: "hui", cwd: "/Users/x/src/hui", home: "/Users/x")
        #expect(p.message == "Close the space \"hui\"?")
        #expect(p.explanation == "This is the last pane in the space. Keep Space opens a new pane in ~/src/hui.")
        #expect(CloseSpacePrompt.keepButtonTitle == "Keep Space")
        #expect(CloseSpacePrompt.closeButtonTitle == "Close Space")
    }

    @Test func explanationAbbreviatesHome() {
        func cwd(_ cwd: String) -> String {
            CloseSpacePrompt(spaceName: "x", cwd: cwd, home: "/Users/x").explanation
        }
        #expect(cwd("/Users/x") == "This is the last pane in the space. Keep Space opens a new pane in ~.")
        #expect(cwd("/Users/x/") == "This is the last pane in the space. Keep Space opens a new pane in ~.")
        #expect(cwd("/Users/x/a/") == "This is the last pane in the space. Keep Space opens a new pane in ~/a.")
        #expect(cwd("/Users/xy/a") == "This is the last pane in the space. Keep Space opens a new pane in /Users/xy/a.")
        #expect(cwd("/tmp") == "This is the last pane in the space. Keep Space opens a new pane in /tmp.")
        #expect(cwd("") == "This is the last pane in the space. Keep Space opens a new pane in the space's directory.")
    }

    @Test func emptyHomeLeavesPathAsIs() {
        #expect(CloseSpacePrompt.abbreviateHome("/a", home: "") == "/a")
        #expect(CloseSpacePrompt.abbreviateHome("/", home: "") == "/")
    }
}
