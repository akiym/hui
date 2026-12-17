import Testing

@testable import HuiCore

@Suite struct AgentNoticeTests {
    @Test func namesFollowTheKind() {
        #expect(AgentInfo(kind: .claude, state: .idle).displayName == "Claude Code")
        #expect(AgentInfo(kind: .codex, state: .idle).displayName == "Codex")
        #expect(AgentInfo(kind: .opencode, state: .idle).displayName == "OpenCode")
        #expect(AgentInfo(kind: .pi, state: .idle, app: "pi").displayName == "pi")
        #expect(AgentInfo(kind: .other, state: .idle, app: "aider").displayName == "aider")
        #expect(AgentInfo(kind: .other, state: .idle).displayName == "Agent")
    }

    @Test func requestAndDoneTitles() {
        let agent = AgentInfo(kind: .claude, state: .blocked)
        #expect(
            AgentNotice(agent: agent, transition: .request, workspace: "hui", tab: "2", session: nil, message: nil)
                == AgentNotice(title: "Claude Code needs you", subtitle: nil, body: "hui · 2"))
        #expect(
            AgentNotice(
                agent: agent, transition: .done, workspace: "hui", tab: "2", session: "Fix login",
                message: "Allow Bash?")
                == AgentNotice(title: "Claude Code finished", subtitle: "Fix login", body: "hui · 2\nAllow Bash?"))
    }

    @Test func emptySessionAndMessageAreLeftOut() {
        let notice = AgentNotice(
            agent: AgentInfo(kind: .codex, state: .idle), transition: .done,
            workspace: "w", tab: "t", session: "", message: "")
        #expect(notice.subtitle == nil)
        #expect(notice.body == "w · t")
    }

    @Test func scriptNoticeJoinsLocationAndMessage() {
        let both = AgentNotice(title: "make finished", subtitle: "", location: "ws · tab", message: "make test")
        #expect(both.title == "make finished" && both.subtitle == nil && both.body == "ws · tab\nmake test")
        #expect(AgentNotice(title: "Done", subtitle: "staging", location: "ws · tab", message: "").body == "ws · tab")
        #expect(AgentNotice(title: "Done", subtitle: nil, location: nil, message: "hi").body == "hi")
        #expect(AgentNotice(title: "Done", subtitle: nil, location: nil, message: nil).body == "")
    }
}
