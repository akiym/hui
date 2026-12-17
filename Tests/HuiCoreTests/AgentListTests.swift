import Foundation
import Testing

@testable import HuiCore

private func put(_ s: inout SessionState, _ pane: PaneID, _ state: AgentState, since: Date? = nil) {
    s.setAgent(pane, AgentInfo(kind: .claude, state: state, since: since))
}

private func panes(_ n: Int) -> (SessionState, [PaneID]) {
    var s = SessionState(initialCwd: "/a")
    var ids = [s.focusedPane.id]
    for _ in 1..<n { ids.append(s.splitPane(ids.last!, axis: .horizontal, cwd: "/a")!) }
    return (s, ids)
}

@Suite struct AgentListTests {
    @Test func rollupIsMaxStateOrUnknownWhenNoAgents() {
        var (s, p) = panes(3)
        #expect(s.agentRollup == .unknown)
        put(&s, p[0], .idle)
        put(&s, p[1], .working)
        #expect(s.agentRollup == .working)
        put(&s, p[2], .done)
        #expect(s.agentRollup == .done)
        put(&s, p[0], .blocked)
        #expect(s.agentRollup == .blocked)
        s.setAgent(p[0], nil)
        #expect(s.agentRollup == .done)
    }

    @Test func prioritySectionsInOrderWithoutEmptyOnes() {
        var (s, p) = panes(4)
        put(&s, p[0], .idle)
        put(&s, p[1], .working)
        put(&s, p[2], .blocked)
        put(&s, p[3], .unknown)
        let g = s.agentGroups
        #expect(g.map(\.kind) == [.needsYou, .working, .idle])
        #expect(g[2].refs.map(\.paneID) == [p[0], p[3]])
    }

    @Test func failedDoneRowIsInTheDoneSection() {
        var (s, p) = panes(2)
        put(&s, p[0], .working)
        s.setAgent(p[1], AgentInfo(kind: .other, state: .done, summary: "make failed (exit 2)", failed: true))
        let g = s.agentGroups
        #expect(g.map(\.kind) == [.done, .working])
        #expect(g[0].refs.map(\.paneID) == [p[1]])
    }

    @Test func newerSinceFirstAndUnknownSinceLast() {
        var (s, p) = panes(3)
        let now = Date()
        put(&s, p[0], .working, since: now - 10)
        put(&s, p[1], .working)
        put(&s, p[2], .working, since: now - 5)
        #expect(s.agentGroups[0].refs.map(\.paneID) == [p[2], p[0], p[1]])
    }

    @Test func pinnedComeFirstInTreeOrderAndLeaveTheirSection() {
        var (s, p) = panes(3)
        put(&s, p[0], .blocked)
        put(&s, p[1], .working)
        put(&s, p[2], .working)
        s.setPinned(p[0], true)
        s.setPinned(p[1], true)
        let g = s.agentGroups
        #expect(g.map(\.kind) == [.pinned, .working])
        #expect(g[0].refs.map(\.paneID) == [p[0], p[1]])
        #expect(g[1].refs.map(\.paneID) == [p[2]])
    }

    @Test func agentRefsInWorkspaceFollowTabThenPaneOrderAndSkipPanesWithoutAgents() {
        var s = SessionState(initialCwd: "/a")
        let first = s.activeWorkspaceID
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        let c = s.newTab(in: first, cwd: "/a")
        let other = s.newWorkspace(cwd: "/b")
        put(&s, a, .idle)
        put(&s, c, .blocked)
        put(&s, other, .working)
        s.setPinned(c, true)
        #expect(s.agentRefs(in: first).map(\.paneID) == [a, c])
        #expect(!s.agentRefs(in: first).map(\.paneID).contains(b))
        #expect(Set(s.agentRefs(in: first).map(\.tabID)).count == 2)
        #expect(s.agentRefs(in: s.activeWorkspaceID).map(\.paneID) == [other])
        #expect(s.agentRefs(in: WorkspaceID()).isEmpty)
    }

    @Test func groupsAreAlwaysPriority() {
        var (s, p) = panes(2)
        put(&s, p[0], .idle)
        put(&s, p[1], .blocked)
        #expect(s.agentGroups.map(\.kind) == [.needsYou, .idle])
    }

    @Test func nextAgentFollowsTheShownOrder() {
        var (s, p) = panes(3)
        put(&s, p[0], .working)
        put(&s, p[2], .blocked)
        s.focusPane(p[0])
        #expect(s.nextAgent()?.paneID == p[2])
        #expect(s.nextAgent()?.paneID == p[0])
    }

    @Test func previousAgentContinuesPastARowThatVanishedOnArrival() {
        var (s, p) = panes(3)
        put(&s, p[0], .done)
        put(&s, p[1], .done)
        put(&s, p[2], .working)
        let order = s.agentOrder.map(\.paneID)
        s.focusPane(order[2])
        #expect(s.previousAgent()?.paneID == order[1])
        s.setAgent(order[1], nil)
        #expect(s.previousAgent()?.paneID == order[0])
    }

    @Test func nextAgentContinuesPastARowThatVanishedOnArrival() {
        var (s, p) = panes(3)
        put(&s, p[0], .done)
        put(&s, p[1], .done)
        put(&s, p[2], .working)
        let order = s.agentOrder.map(\.paneID)
        s.focusPane(order[0])
        #expect(s.nextAgent()?.paneID == order[1])
        s.setAgent(order[1], nil)
        #expect(s.nextAgent()?.paneID == order[2])
    }

    @Test func agentMoveFromAPlainPaneStillStartsAtTheEnds() {
        var (s, p) = panes(3)
        put(&s, p[0], .done)
        put(&s, p[1], .working)
        let order = s.agentOrder.map(\.paneID)
        s.focusPane(order[1])
        _ = s.previousAgent()
        s.setAgent(order[0], nil)
        s.focusPane(p[2])
        #expect(s.previousAgent()?.paneID == order[1])
        s.focusPane(p[2])
        #expect(s.nextAgent()?.paneID == order[1])
    }

    @Test func elapsedLabels() {
        #expect(ElapsedTime.label(0) == "<1m")
        #expect(ElapsedTime.label(59) == "<1m")
        #expect(ElapsedTime.label(60) == "1m")
        #expect(ElapsedTime.label(3599) == "59m")
        #expect(ElapsedTime.label(3600) == "1h")
        #expect(ElapsedTime.label(86399) == "23h")
        #expect(ElapsedTime.label(86400) == "1d")
        #expect(ElapsedTime.label(-5) == "<1m")
    }
}
