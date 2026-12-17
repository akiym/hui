import Testing

@testable import HuiCore

@Suite struct TerminalTitleTests {
    @Test func stripsSpinnerPrefix() {
        #expect(TerminalTitle.stripped("⠋ 修复标题") == "修复标题")
        #expect(TerminalTitle.stripped("✳ Done reviewing") == "Done reviewing")
        #expect(TerminalTitle.stripped("◐ Working") == "Working")
        #expect(TerminalTitle.stripped("· Idle") == "Idle")
        #expect(TerminalTitle.stripped("Done reviewing") == "Done reviewing")
        #expect(TerminalTitle.stripped("*not a spinner") == "*not a spinner")
        #expect(TerminalTitle.stripped("  ⠋  padded  ") == "padded")
        #expect(TerminalTitle.stripped("⠋") == "⠋")
    }

    @Test func spinnerFramesShowTheSameTitle() {
        #expect(TerminalTitle.showsSame("⠋ Fix login bug", "⠙ Fix login bug"))
        #expect(TerminalTitle.showsSame("✳ Fix login bug", "Fix login bug"))
        #expect(TerminalTitle.showsSame("same", "same"))
        #expect(!TerminalTitle.showsSame("⠋ Fix login bug", "⠋ Fix logout bug"))
        #expect(!TerminalTitle.showsSame("", "zsh"))
    }

    @Test func claudeDefaultTitleHasNoSessionName() {
        #expect(TerminalTitle.sessionName("✳ Claude Code", kind: .claude) == nil)
        #expect(TerminalTitle.sessionName("◐ Claude Code", kind: .claude) == nil)
        #expect(TerminalTitle.sessionName("Claude Code", kind: .claude) == nil)
    }

    @Test func claudeRenamedSessionKeepsItsName() {
        #expect(TerminalTitle.sessionName("✳ session name", kind: .claude) == "session name")
        #expect(TerminalTitle.sessionName("◑ Fix login bug", kind: .claude) == "Fix login bug")
    }

    @Test func opencodeDefaultTitleHasNoSessionName() {
        #expect(TerminalTitle.sessionName("OpenCode", kind: .opencode) == nil)
    }

    @Test func opencodeSessionTitleDropsAppPrefix() {
        #expect(TerminalTitle.sessionName("OC | Fix login bug", kind: .opencode) == "Fix login bug")
    }

    @Test func codexUnnamedThreadHasNoSessionName() {
        #expect(TerminalTitle.sessionName("hui", kind: .codex) == nil)
        #expect(TerminalTitle.sessionName("⠋ hui", kind: .codex) == nil)
        #expect(TerminalTitle.sessionName("[ ! ] Action Required | hui", kind: .codex) == nil)
    }

    @Test func codexNamedThreadDropsActivityAndProject() {
        #expect(TerminalTitle.sessionName("Fix login timeout | hui", kind: .codex) == "Fix login timeout")
        #expect(TerminalTitle.sessionName("⠋ Fix login timeout | hui", kind: .codex) == "Fix login timeout")
        #expect(
            TerminalTitle.sessionName("[ . ] Action Required | Fix login timeout | hui", kind: .codex)
                == "Fix login timeout")
        #expect(
            TerminalTitle.sessionName("● [ ! ] Action Required | Fix login timeout | hui", kind: .codex)
                == "Fix login timeout")
        #expect(TerminalTitle.sessionName("a | b | hui", kind: .codex) == "a | b")
    }

    @Test func piUnnamedSessionHasNoSessionName() {
        #expect(TerminalTitle.sessionName("π - hui", kind: .pi) == nil)
    }

    @Test func piNamedSessionDropsAppAndDirectory() {
        #expect(TerminalTitle.sessionName("π - Fix login bug - hui", kind: .pi) == "Fix login bug")
        #expect(TerminalTitle.sessionName("π - a - b - hui", kind: .pi) == "a - b")
    }

    @Test func piTitleSetByAnExtensionIsKept() {
        #expect(TerminalTitle.sessionName("Deploy - staging", kind: .pi) == "Deploy - staging")
    }

    @Test func defaultsOfOtherAgentsAreKept() {
        #expect(TerminalTitle.sessionName("✳ OpenCode", kind: .claude) == "OpenCode")
        #expect(TerminalTitle.sessionName("Claude Code", kind: .opencode) == "Claude Code")
        #expect(TerminalTitle.sessionName("✳ Fix login timeout | hui", kind: .claude) == "Fix login timeout | hui")
    }

    @Test func emptyTitleHasNoSessionName() {
        #expect(TerminalTitle.sessionName("", kind: .claude) == nil)
        #expect(TerminalTitle.sessionName("", kind: .codex) == nil)
        #expect(TerminalTitle.sessionName("", kind: .opencode) == nil)
        #expect(TerminalTitle.sessionName("", kind: .pi) == nil)
    }

    @Test func otherAgentUsesTheStrippedTitle() {
        #expect(TerminalTitle.sessionName("⠋ Deploy staging", kind: .other) == "Deploy staging")
        #expect(TerminalTitle.sessionName("", kind: .other) == nil)
    }
}
