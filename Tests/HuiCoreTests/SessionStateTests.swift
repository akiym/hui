import Foundation
import Testing

@testable import HuiCore

private func setAgent(_ s: inout SessionState, _ pane: PaneID, _ state: AgentState) {
    s.updatePane(pane) { $0.agent = AgentInfo(kind: .claude, state: state) }
}

@Suite struct SessionStateTests {
    @Test func initialStateHasOneWorkspaceTabPane() {
        let s = SessionState(initialCwd: "/Users/x/src/hui")
        #expect(s.workspaces.count == 1)
        #expect(s.workspaces[0].tabs.count == 1)
        #expect(s.panes.count == 1)
        #expect(s.activeWorkspace.customName == nil)
        #expect(s.identityCwd(of: s.activeWorkspace) == "/Users/x/src/hui")
        #expect(s.activeWorkspace.cwd == "/Users/x/src/hui")
        #expect(s.activeTab.tree == .leaf(s.focusedPane.id))
        #expect(s.focusedPane.cwd == "/Users/x/src/hui")
    }

    @Test func identityCwdFollowsFirstPaneOfFirstTab() {
        var s = SessionState(initialCwd: "/a")
        let first = s.focusedPane.id
        s.updatePane(first) { $0.cwd = "/a/sub" }
        #expect(s.identityCwd(of: s.activeWorkspace) == "/a/sub")

        let second = s.newTab(in: s.activeWorkspaceID, cwd: "/b")
        s.updatePane(second) { $0.cwd = "/b/other" }
        #expect(s.identityCwd(of: s.activeWorkspace) == "/a/sub")

        let split = s.splitPane(first, axis: .horizontal, cwd: "/c")!
        s.updatePane(split) { $0.cwd = "/c/d" }
        #expect(s.identityCwd(of: s.activeWorkspace) == "/a/sub")

        _ = s.closePane(first)
        #expect(s.identityCwd(of: s.activeWorkspace) == "/c/d")

        _ = s.closeTab(s.activeWorkspace.tabs[0].id)
        #expect(s.identityCwd(of: s.activeWorkspace) == "/b/other")
    }

    @Test func identityCwdFallsBackToWorkspaceCwd() {
        var s = SessionState(initialCwd: "/a")
        s.updatePane(s.focusedPane.id) { $0.cwd = "" }
        #expect(s.identityCwd(of: s.activeWorkspace) == "/a")
        let pane = s.newWorkspace(cwd: "/tmp/project")
        #expect(s.workspaces.count == 2)
        #expect(s.focusedPane.id == pane)
        #expect(s.activeWorkspace.cwd == "/tmp/project")
        #expect(s.identityCwd(of: s.activeWorkspace) == "/tmp/project")
    }

    @Test func splitFocusesNewPaneAndClosePaneRefocusesPrevious() {
        var s = SessionState(initialCwd: "/a")
        let original = s.focusedPane.id
        let new = s.splitPane(original, axis: .horizontal, cwd: "/b")!
        #expect(s.focusedPane.id == new)
        #expect(s.focusedPane.cwd == "/b")
        #expect(s.activeTab.tree.panes == [original, new])

        #expect(s.closePane(new) == [new])
        #expect(s.focusedPane.id == original)
        #expect(s.panes[new] == nil)
        #expect(s.activeTab.tree == .leaf(original))
    }

    @Test func splitPaneReturnsNilForUnknownPane() {
        var s = SessionState(initialCwd: "/a")
        #expect(s.splitPane(PaneID(), axis: .horizontal, cwd: "/a") == nil)
        #expect(s.panes.count == 1)
    }

    @Test func closingLastPaneClosesTabAndLastTabLeavesOneEmptyPane() {
        var s = SessionState(initialCwd: "/a")
        let old = s.focusedPane.id
        let oldTab = s.activeTab.id
        #expect(s.closePane(old) == [old])
        #expect(s.panes.count == 1)
        #expect(s.workspaces.count == 1)
        #expect(s.activeWorkspace.tabs.count == 1)
        #expect(s.focusedPane.id != old)
        #expect(s.activeTab.id != oldTab)
        #expect(s.focusedPane.cwd == "/a")
    }

    @Test func closingLastTabOfWorkspaceClosesWorkspace() {
        var s = SessionState(initialCwd: "/a")
        let firstWS = s.activeWorkspaceID
        let pane = s.newWorkspace(cwd: "/b")
        let secondWS = s.activeWorkspaceID
        #expect(s.closeTab(s.activeTab.id) == [pane])
        #expect(s.workspaces.map(\.id) == [firstWS])
        #expect(s.activeWorkspaceID == firstWS)
        #expect(s.workspace(containing: pane) == nil)
        #expect(secondWS != firstWS)
    }

    @Test func workspaceEmptiedOnlyByTheLastPaneOfTheLastTabWhenOthersExist() {
        var s = SessionState(initialCwd: "/a")
        let pane = s.focusedPane.id
        #expect(s.workspaceEmptied(byClosingPane: pane) == nil)
        #expect(s.workspaceEmptied(byClosingTab: s.activeTab.id) == nil)

        let second = s.newWorkspace(cwd: "/b")
        let ws = s.activeWorkspaceID
        #expect(s.workspaceEmptied(byClosingPane: second) == ws)
        #expect(s.workspaceEmptied(byClosingTab: s.activeTab.id) == ws)
        #expect(s.workspaceEmptied(byClosingPane: pane) == s.workspaces[0].id)

        let split = s.splitPane(second, axis: .horizontal, cwd: "/b")!
        #expect(s.workspaceEmptied(byClosingPane: second) == nil)
        #expect(s.workspaceEmptied(byClosingPane: split) == nil)
        #expect(s.workspaceEmptied(byClosingTab: s.activeTab.id) == ws)

        _ = s.newTab(in: ws, cwd: "/b")
        #expect(s.workspaceEmptied(byClosingTab: s.activeTab.id) == nil)
        #expect(s.workspaceEmptied(byClosingTab: s.workspaces[1].tabs[0].id) == nil)
        #expect(s.workspaceEmptied(byClosingPane: PaneID()) == nil)
        #expect(s.workspaceEmptied(byClosingTab: TabID()) == nil)
    }

    @Test func closingLastPaneKeepingWorkspaceReopensOnePaneAtWorkspaceCwd() {
        var (s, _, b, _) = threeSpaces()
        let dir = s.wrapInDirectory(b, name: "d")!
        s.selectWorkspace(b)
        s.renameWorkspace(b, name: "beta")
        let pane = s.focusedPane.id
        s.updatePane(pane) { $0.cwd = "/b/sub" }
        let order = s.workspaces.map(\.id)

        #expect(s.closePane(pane, keepingWorkspace: true) == [pane])
        #expect(s.workspaces.map(\.id) == order)
        #expect(s.activeWorkspaceID == b)
        #expect(s.activeWorkspace.customName == "beta")
        #expect(s.tree.parent(of: .space(b)) == dir)
        #expect(s.activeWorkspace.tabs.count == 1)
        #expect(s.panes[pane] == nil)
        let reopened = s.focusedPane
        #expect(reopened.id != pane)
        #expect(reopened.cwd == "/b")
        #expect(s.activeTab.tree == .leaf(reopened.id))
        #expect(s.activeTab.id == s.activeWorkspace.activeTabID)
        #expect(s.workspaces.count == 3)
    }

    @Test func closingLastTabKeepingWorkspaceClosesAllPanesAndReopensOne() {
        var (s, _, b, _) = threeSpaces()
        s.selectWorkspace(b)
        let first = s.focusedPane.id
        let split = s.splitPane(first, axis: .vertical, cwd: "/b")!
        let closed = s.closeTab(s.activeTab.id, keepingWorkspace: true)
        #expect(Set(closed) == [first, split])
        #expect(s.activeWorkspaceID == b)
        #expect(s.activeWorkspace.tabs.count == 1)
        #expect(s.panes.count == 3)
        #expect(s.focusedPane.cwd == "/b")
    }

    @Test func keepingWorkspaceIsNoOpWhenWorkspaceWouldNotEmpty() {
        var (s, _, b, _) = threeSpaces()
        s.selectWorkspace(b)
        let first = s.focusedPane.id
        let split = s.splitPane(first, axis: .vertical, cwd: "/b")!
        #expect(s.closePane(split, keepingWorkspace: true) == [split])
        #expect(s.activeTab.tree == .leaf(first))
        #expect(s.activeWorkspace.tabs.count == 1)

        let tab = s.newTab(in: b, cwd: "/b")
        #expect(s.closeTab(s.activeTab.id, keepingWorkspace: true) == [tab])
        #expect(s.activeWorkspace.tabs.count == 1)
        #expect(s.focusedPane.id == first)
    }

    @Test func closingLastPaneWithoutKeepingStillClosesWorkspace() {
        var (s, _, b, _) = threeSpaces()
        s.selectWorkspace(b)
        let pane = s.focusedPane.id
        #expect(s.closePane(pane, keepingWorkspace: false) == [pane])
        #expect(s.workspaces.map(\.id).contains(b) == false)
        #expect(s.workspaces.count == 2)
    }

    @Test func closeWorkspaceRefusesLast() {
        var s = SessionState(initialCwd: "/a")
        let before = s
        #expect(s.closeWorkspace(s.activeWorkspaceID).isEmpty)
        #expect(s == before)
    }

    @Test func closeWorkspaceReturnsAllPanesAndActivatesNeighbor() {
        var s = SessionState(initialCwd: "/a")
        let first = s.activeWorkspaceID
        let p1 = s.newWorkspace(cwd: "/b")
        let second = s.activeWorkspaceID
        let p2 = s.splitPane(p1, axis: .vertical, cwd: "/b")!
        let p3 = s.newTab(in: second, cwd: "/b")
        let closed = s.closeWorkspace(second)
        #expect(Set(closed) == [p1, p2, p3])
        #expect(s.activeWorkspaceID == first)
        #expect(s.panes.count == 1)
    }

    @Test func moveNodeReordersForwardAndBackward() {
        var s = SessionState(initialCwd: "/a")
        let a = s.activeWorkspaceID
        s.newWorkspace(cwd: "/b")
        let b = s.activeWorkspaceID
        s.newWorkspace(cwd: "/c")
        let c = s.activeWorkspaceID

        s.moveNode(.space(a), to: nil, at: 2)
        #expect(s.workspaces.map(\.id) == [b, c, a])
        s.moveNode(.space(a), to: nil, at: 0)
        #expect(s.workspaces.map(\.id) == [a, b, c])
        s.moveNode(.space(c), to: nil, at: 1)
        #expect(s.workspaces.map(\.id) == [a, c, b])
    }

    @Test func moveNodeKeepsActiveID() {
        var s = SessionState(initialCwd: "/a")
        s.newWorkspace(cwd: "/b")
        let b = s.activeWorkspaceID
        s.moveNode(.space(b), to: nil, at: 0)
        #expect(s.activeWorkspaceID == b)
        #expect(s.activeWorkspace.cwd == "/b")
        #expect(s.workspaces[0].id == b)
    }

    @Test func moveNodeToSamePositionIsNoop() {
        var s = SessionState(initialCwd: "/a")
        s.newWorkspace(cwd: "/b")
        let before = s
        s.moveNode(.space(s.workspaces[1].id), to: nil, at: 1)
        #expect(s == before)
    }

    @Test func moveNodeClampsIndex() {
        var s = SessionState(initialCwd: "/a")
        let a = s.activeWorkspaceID
        s.newWorkspace(cwd: "/b")
        let b = s.activeWorkspaceID
        s.moveNode(.space(a), to: nil, at: 99)
        #expect(s.workspaces.map(\.id) == [b, a])
        s.moveNode(.space(a), to: nil, at: -5)
        #expect(s.workspaces.map(\.id) == [a, b])
    }

    @Test func moveNodeIgnoresUnknownID() {
        var s = SessionState(initialCwd: "/a")
        s.newWorkspace(cwd: "/b")
        let before = s
        s.moveNode(.space(WorkspaceID()), to: nil, at: 0)
        #expect(s == before)
    }

    private func ids(_ s: SessionState) -> [WorkspaceID] { s.workspaces.map(\.id) }

    private func threeSpaces() -> (SessionState, WorkspaceID, WorkspaceID, WorkspaceID) {
        var s = SessionState(initialCwd: "/a")
        let a = s.activeWorkspaceID
        s.newWorkspace(cwd: "/b")
        let b = s.activeWorkspaceID
        s.newWorkspace(cwd: "/c")
        let c = s.activeWorkspaceID
        s.selectWorkspace(a)
        return (s, a, b, c)
    }

    @Test func workspacesFollowTreeLeavesAfterEveryTreeOperation() {
        var (s, a, b, _) = threeSpaces()
        #expect(ids(s) == s.tree.leaves)
        let dir = s.wrapInDirectory(b, name: "d")!
        #expect(ids(s) == s.tree.leaves)
        s.moveNode(.space(a), to: dir, at: 99)
        #expect(ids(s) == s.tree.leaves)
        #expect(ids(s).prefix(2) == [b, a])
        s.dissolveDirectory(dir)
        #expect(ids(s) == s.tree.leaves)
    }

    @Test func newWorkspaceJoinsActiveSpacesDirectoryAtEnd() {
        var s = SessionState(initialCwd: "/a")
        let a = s.activeWorkspaceID
        s.newWorkspace(cwd: "/b")
        let b = s.activeWorkspaceID
        let dir = s.wrapInDirectory(a, name: "d")!
        s.selectWorkspace(a)
        s.newWorkspace(cwd: "/n")
        let n = s.activeWorkspaceID
        #expect(s.tree.parent(of: .space(n)) == dir)
        #expect(s.tree.children(of: dir) == [.space(a), .space(n)])
        #expect(ids(s) == [a, n, b])
    }

    @Test func newWorkspaceAtTopLevelAppendsToEnd() {
        var (s, _, _, _) = threeSpaces()
        s.newWorkspace(cwd: "/n")
        #expect(ids(s).last == s.activeWorkspaceID)
        #expect(s.tree.parent(of: .space(s.activeWorkspaceID)) == nil)
    }

    @Test func selectWorkspaceRevealsCollapsedAncestors() {
        var (s, _, b, _) = threeSpaces()
        let dir = s.wrapInDirectory(b, name: "d")!
        s.toggleDirectory(dir)
        #expect(!s.isVisible(b))
        s.selectWorkspace(b)
        #expect(s.isVisible(b))
        #expect(s.activeWorkspaceID == b)
    }

    @Test func toggleDirectoryCanHideActiveWorkspace() {
        var (s, _, b, _) = threeSpaces()
        let dir = s.wrapInDirectory(b, name: "d")!
        s.selectWorkspace(b)
        s.toggleDirectory(dir)
        #expect(!s.isVisible(b))
        #expect(s.activeWorkspaceID == b)
    }

    @Test func focusPaneRevealsCollapsedAncestors() {
        var (s, _, b, _) = threeSpaces()
        let dir = s.wrapInDirectory(b, name: "d")!
        s.toggleDirectory(dir)
        let pane = s.workspaces.first { $0.id == b }!.tabs[0].focusedPaneID
        s.focusPane(pane)
        #expect(s.tree.directory(dir)?.collapsed == false)
        #expect(s.activeWorkspaceID == b)
    }

    @Test func refocusingHiddenActiveWorkspaceKeepsItCollapsed() {
        var s = SessionState(initialCwd: "/a")
        s.newWorkspace(cwd: "/b")
        let active = s.activeWorkspaceID
        let dir = s.wrapInDirectory(active, name: "d")!
        s.toggleDirectory(dir)
        #expect(!s.isVisible(active))

        s.focusPane(s.activeTab.focusedPaneID)
        #expect(s.tree.directory(dir)?.collapsed == true)
        #expect(!s.isVisible(active))

        s.newTab(in: s.activeWorkspaceID, cwd: "/b")
        #expect(s.tree.directory(dir)?.collapsed == true)
        #expect(!s.isVisible(active))

        s.selectTab(s.activeWorkspace.tabs[0].id)
        #expect(s.tree.directory(dir)?.collapsed == true)
        #expect(!s.isVisible(active))
        #expect(s.activeWorkspaceID == active)
    }

    @Test func nextAndPreviousWorkspaceSkipCollapsedDirectories() {
        var (s, a, b, c) = threeSpaces()
        let dir = s.wrapInDirectory(b, name: "d")!
        s.toggleDirectory(dir)
        s.selectWorkspace(a)
        s.nextWorkspace()
        #expect(s.activeWorkspaceID == c)
        s.nextWorkspace()
        #expect(s.activeWorkspaceID == a)
        s.previousWorkspace()
        #expect(s.activeWorkspaceID == c)
    }

    @Test func nextWorkspaceFromHiddenActiveGoesToNextVisible() {
        var (s, a, b, c) = threeSpaces()
        let dir = s.wrapInDirectory(b, name: "d")!
        s.selectWorkspace(b)
        s.toggleDirectory(dir)
        s.nextWorkspace()
        #expect(s.activeWorkspaceID == c)
        s.selectWorkspace(b)
        s.toggleDirectory(dir)
        s.previousWorkspace()
        #expect(s.activeWorkspaceID == a)
    }

    @Test func nextWorkspaceDoesNothingWhenNothingVisible() {
        var s = SessionState(initialCwd: "/a")
        let a = s.activeWorkspaceID
        let dir = s.wrapInDirectory(a, name: "d")!
        s.toggleDirectory(dir)
        s.nextWorkspace()
        s.previousWorkspace()
        #expect(s.activeWorkspaceID == a)
        #expect(s.tree.directory(dir)?.collapsed == true)
    }

    @Test func closeWorkspaceKeepsEmptyDirectoryAndRevealsNext() {
        var (s, _, b, c) = threeSpaces()
        let d1 = s.wrapInDirectory(b, name: "d1")!
        let d2 = s.wrapInDirectory(c, name: "d2")!
        s.toggleDirectory(d1)
        s.toggleDirectory(d2)
        s.selectWorkspace(b)
        s.toggleDirectory(d1)
        s.closeWorkspace(b)
        #expect(s.tree.directory(d1) != nil)
        #expect(s.tree.children(of: d1).isEmpty)
        #expect(s.activeWorkspaceID == c)
        #expect(s.isVisible(c))
    }

    @Test func moveNodeIntoCollapsedDirectoryKeepsItCollapsed() {
        var (s, a, b, _) = threeSpaces()
        let dir = s.wrapInDirectory(b, name: "d")!
        s.toggleDirectory(dir)
        s.moveNode(.space(a), to: dir, at: 0)
        #expect(s.tree.directory(dir)?.collapsed == true)
        #expect(!s.isVisible(a))
        #expect(s.activeWorkspaceID == a)
    }

    @Test func wrapInDirectoryReturnsNilForUnknownSpace() {
        var s = SessionState(initialCwd: "/a")
        let before = s
        #expect(s.wrapInDirectory(WorkspaceID(), name: "d") == nil)
        #expect(s == before)
    }

    @Test func createDirectoryReturnsNilForUnknownParent() {
        var s = SessionState(initialCwd: "/a")
        let before = s
        #expect(s.createDirectory(in: DirectoryID(), name: "d") == nil)
        #expect(s == before)
        let top = s.createDirectory(in: nil, name: "top")!
        #expect(s.createDirectory(in: top, name: "inner") != nil)
    }

    @Test func deleteDirectoryIgnoresNonEmpty() {
        var s = SessionState(initialCwd: "/a")
        let dir = s.wrapInDirectory(s.activeWorkspaceID, name: "d")!
        s.deleteDirectory(dir)
        #expect(s.tree.directory(dir) != nil)
        let empty = s.createDirectory(in: nil, name: "e")!
        s.deleteDirectory(empty)
        #expect(s.tree.directory(empty) == nil)
    }

    @Test func moveTabReordersForwardAndBackward() {
        var s = SessionState(initialCwd: "/a")
        let ws = s.activeWorkspaceID
        let t1 = s.activeTab.id
        s.newTab(in: ws, cwd: "/a")
        let t2 = s.activeTab.id
        s.newTab(in: ws, cwd: "/a")
        let t3 = s.activeTab.id

        s.moveTab(t1, to: 2)
        #expect(s.activeWorkspace.tabs.map(\.id) == [t2, t3, t1])
        s.moveTab(t1, to: 0)
        #expect(s.activeWorkspace.tabs.map(\.id) == [t1, t2, t3])
        s.moveTab(t3, to: 1)
        #expect(s.activeWorkspace.tabs.map(\.id) == [t1, t3, t2])
    }

    @Test func moveTabKeepsActiveTabID() {
        var s = SessionState(initialCwd: "/a")
        let ws = s.activeWorkspaceID
        s.newTab(in: ws, cwd: "/a")
        let active = s.activeTab.id
        s.moveTab(active, to: 0)
        #expect(s.activeTab.id == active)
        #expect(s.activeWorkspace.tabs[0].id == active)
    }

    @Test func moveTabRenumbersUnnamedTabsAndPositionSelection() {
        var s = SessionState(initialCwd: "/a")
        let ws = s.activeWorkspaceID
        let t1 = s.activeTab.id
        s.newTab(in: ws, cwd: "/a")
        let t2 = s.activeTab.id
        s.renameTab(t2, name: "named")
        s.newTab(in: ws, cwd: "/a")
        let t3 = s.activeTab.id

        s.moveTab(t3, to: 0)
        let names = s.activeWorkspace.tabs.map { s.displayName(of: $0, in: s.activeWorkspace) }
        #expect(names == ["1", "2", "named"])
        let selected2 = s.selectTab(position: 2)
        #expect(selected2)
        #expect(s.activeTab.id == t1)
        let selected1 = s.selectTab(position: 1)
        #expect(selected1)
        #expect(s.activeTab.id == t3)
    }

    @Test func moveTabStaysInItsWorkspace() {
        var s = SessionState(initialCwd: "/a")
        let first = s.activeWorkspaceID
        let t1 = s.activeTab.id
        s.newTab(in: first, cwd: "/a")
        let t2 = s.activeTab.id
        s.newWorkspace(cwd: "/b")
        let second = s.activeWorkspaceID
        let other = s.activeTab.id

        s.moveTab(t2, to: 0)
        #expect(s.workspaces[0].tabs.map(\.id) == [t2, t1])
        #expect(s.workspaces[1].tabs.map(\.id) == [other])
        #expect(s.activeWorkspaceID == second)
        #expect(s.workspaces[0].id == first)
    }

    @Test func moveTabClampsIndexAndIgnoresUnknownOrSamePosition() {
        var s = SessionState(initialCwd: "/a")
        let ws = s.activeWorkspaceID
        let t1 = s.activeTab.id
        s.newTab(in: ws, cwd: "/a")
        let t2 = s.activeTab.id
        s.moveTab(t1, to: 99)
        #expect(s.activeWorkspace.tabs.map(\.id) == [t2, t1])
        s.moveTab(t1, to: -5)
        #expect(s.activeWorkspace.tabs.map(\.id) == [t1, t2])
        let before = s
        s.moveTab(t2, to: 1)
        #expect(s == before)
        s.moveTab(TabID(), to: 0)
        #expect(s == before)
    }

    @Test func moveTabToFrontChangesIdentityCwd() {
        var s = SessionState(initialCwd: "/a")
        let ws = s.activeWorkspaceID
        let second = s.newTab(in: ws, cwd: "/b")
        s.updatePane(second) { $0.cwd = "/b/sub" }
        #expect(s.identityCwd(of: s.activeWorkspace) == "/a")
        s.moveTab(s.activeTab.id, to: 0)
        #expect(s.identityCwd(of: s.activeWorkspace) == "/b/sub")
    }

    @Test func newTabActivatesAndFocuses() {
        var s = SessionState(initialCwd: "/a")
        let pane = s.newTab(in: s.activeWorkspaceID, cwd: "/c")
        #expect(s.activeWorkspace.tabs.count == 2)
        #expect(s.activeTab.id == s.activeWorkspace.tabs[1].id)
        #expect(s.focusedPane.id == pane)
        #expect(s.focusedPane.cwd == "/c")
    }

    @Test func tabDisplayNameIsPositionUntilRenamed() {
        var s = SessionState(initialCwd: "/a")
        let ws = s.activeWorkspaceID
        _ = s.newTab(in: ws, cwd: "/a")
        _ = s.newTab(in: ws, cwd: "/a")
        var w = s.activeWorkspace
        #expect(w.tabs.map { s.displayName(of: $0, in: w) } == ["1", "2", "3"])

        s.renameTab(w.tabs[1].id, name: "logs")
        w = s.activeWorkspace
        #expect(w.tabs.map { s.displayName(of: $0, in: w) } == ["1", "logs", "3"])

        _ = s.closeTab(w.tabs[0].id)
        w = s.activeWorkspace
        #expect(w.tabs.map { s.displayName(of: $0, in: w) } == ["logs", "2"])

        s.renameTab(w.tabs[0].id, name: "")
        w = s.activeWorkspace
        #expect(s.displayName(of: w.tabs[0], in: w) == "1")
    }

    @Test func renameWorkspace() {
        var s = SessionState(initialCwd: "/a")
        s.renameWorkspace(s.activeWorkspaceID, name: "main")
        #expect(s.activeWorkspace.customName == "main")
        s.renameWorkspace(s.activeWorkspaceID, name: "")
        #expect(s.activeWorkspace.customName == nil)
    }

    @Test func rollupTakesMaximumState() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        #expect(s.state(of: s.activeTab) == nil)
        #expect(s.state(of: s.activeWorkspace) == nil)

        setAgent(&s, a, .idle)
        setAgent(&s, b, .blocked)
        #expect(s.state(of: s.activeTab) == .blocked)

        let firstTab = s.activeTab
        _ = s.newTab(in: s.activeWorkspaceID, cwd: "/a")
        #expect(s.state(of: s.activeTab) == nil)
        #expect(s.state(of: firstTab) == .blocked)
        #expect(s.state(of: s.activeWorkspace) == .blocked)

        #expect(AgentState.working > AgentState.idle)
        #expect(AgentState.blocked > AgentState.done)
    }

    @Test func agentRefsFollowWorkspaceTabTreeOrder() {
        var s = SessionState(initialCwd: "/a")
        let ws1 = s.activeWorkspaceID
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        let c = s.newTab(in: ws1, cwd: "/a")
        let d = s.newWorkspace(cwd: "/b")
        for p in [d, c, b, a] { setAgent(&s, p, .working) }
        #expect(s.agentRefs.map(\.paneID) == [a, b, c, d])
        #expect(s.agentRefs[3].workspaceID == s.activeWorkspaceID)
        #expect(s.agentRefs[2].tabID == s.workspaces[0].tabs[1].id)
    }

    @Test func nextAgentSkipsClosedPane() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        let c = s.splitPane(b, axis: .horizontal, cwd: "/a")!
        for p in [a, b, c] { setAgent(&s, p, .working) }
        _ = s.closePane(b)
        s.focusPane(a)
        #expect(s.nextAgent()?.paneID == c)
        #expect(s.focusedPane.id == c)
        #expect(!s.agentRefs.contains { $0.paneID == b })
    }

    @Test func nextAgentWrapsAndStartsFromHeadWhenFocusIsNotAgent() {
        var s = SessionState(initialCwd: "/a")
        #expect(s.nextAgent() == nil)
        #expect(s.previousAgent() == nil)

        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        let c = s.splitPane(b, axis: .horizontal, cwd: "/a")!
        let plain = s.newTab(in: s.activeWorkspaceID, cwd: "/a")
        for p in [a, b, c] { setAgent(&s, p, .idle) }

        #expect(s.focusedPane.id == plain)
        #expect(s.nextAgent()?.paneID == a)
        #expect(s.focusedPane.id == a)
        #expect(s.activeTab.tree.contains(a))

        s.focusPane(plain)
        #expect(s.previousAgent()?.paneID == c)

        #expect(s.nextAgent()?.paneID == a)
        #expect(s.previousAgent()?.paneID == c)
        #expect(s.previousAgent()?.paneID == b)
    }

    @Test func focusPaneActivatesItsTabAndWorkspace() {
        var s = SessionState(initialCwd: "/a")
        let ws1 = s.activeWorkspaceID
        let tab1 = s.activeTab.id
        let a = s.focusedPane.id
        _ = s.newTab(in: ws1, cwd: "/a")
        _ = s.newWorkspace(cwd: "/b")
        s.focusPane(a)
        #expect(s.activeWorkspaceID == ws1)
        #expect(s.activeTab.id == tab1)
        #expect(s.focusedPane.id == a)
        #expect(s.workspace(containing: a)?.id == ws1)
        #expect(s.tab(tab1)?.focusedPaneID == a)
    }

    @Test func zoomClearsOnSplitOrFocusChange() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!

        s.toggleZoom()
        #expect(s.activeTab.zoomedPaneID == b)
        s.toggleZoom()
        #expect(s.activeTab.zoomedPaneID == nil)

        s.toggleZoom()
        s.focusPane(b)
        #expect(s.activeTab.zoomedPaneID == b)
        s.focusPane(a)
        #expect(s.activeTab.zoomedPaneID == nil)

        s.toggleZoom()
        #expect(s.activeTab.zoomedPaneID == a)
        _ = s.splitPane(a, axis: .vertical, cwd: "/a")
        #expect(s.activeTab.zoomedPaneID == nil)
    }

    @Test func focusNeighborMovesFocusUsingLayout() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        let layout = Geometry.layout(
            s.activeTab.tree, in: Rect(x: 0, y: 0, width: 101, height: 50),
            dividerThickness: 1)
        #expect(s.focusNeighbor(.right, layout: layout) == nil)
        #expect(s.focusedPane.id == b)
        #expect(s.focusNeighbor(.left, layout: layout) == a)
        #expect(s.focusedPane.id == a)
    }

    @Test func closingFocusedPaneReturnsToPreviouslyFocusedPane() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        let c = s.splitPane(b, axis: .vertical, cwd: "/a")!
        s.focusPane(a)
        #expect(s.closePane(a) == [a])
        #expect(s.focusedPane.id == c)
        #expect(s.activeTab.focusHistory == [b, c])
    }

    @Test func closingFocusedPaneWithoutHistoryFallsBackToTreeOrder() throws {
        let a = UUID()
        let b = UUID()
        let c = UUID()
        let tree = TreeSnapshot.split(
            axis: .horizontal, ratio: 0.5, first: .pane(a),
            second: .split(axis: .vertical, ratio: 0.5, first: .pane(b), second: .pane(c)))
        let snapshot = SessionSnapshot(
            workspaces: [
                WorkspaceSnapshot(cwd: "/a", tabs: [TabSnapshot(name: nil, focused: a, zoomed: nil, tree: tree)])
            ],
            activeIndex: 0,
            panes: Dictionary(uniqueKeysWithValues: [a, b, c].map { ($0.uuidString, PaneSnapshot(cwd: "/a")) }))
        var s = try #require(SessionState(restoring: snapshot))
        #expect(s.activeTab.focusHistory == [PaneID(uuid: a)])
        #expect(s.closePane(PaneID(uuid: a)) == [PaneID(uuid: a)])
        #expect(s.focusedPane.id == PaneID(uuid: b))

        let middleFocused = SessionSnapshot(
            workspaces: [
                WorkspaceSnapshot(cwd: "/a", tabs: [TabSnapshot(name: nil, focused: b, zoomed: nil, tree: tree)])
            ],
            activeIndex: 0,
            panes: Dictionary(uniqueKeysWithValues: [a, b, c].map { ($0.uuidString, PaneSnapshot(cwd: "/a")) }))
        var middle = try #require(SessionState(restoring: middleFocused))
        #expect(middle.activeTab.focusHistory == [PaneID(uuid: b)])
        #expect(middle.closePane(PaneID(uuid: b)) == [PaneID(uuid: b)])
        #expect(middle.focusedPane.id == PaneID(uuid: a))
        #expect(middle.activeTab.focusHistory == [PaneID(uuid: a)])
    }

    @Test func closingUnfocusedPaneKeepsFocusAndForgetsIt() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        let c = s.splitPane(b, axis: .vertical, cwd: "/a")!
        s.focusPane(a)
        #expect(s.closePane(b) == [b])
        #expect(s.focusedPane.id == a)
        #expect(s.activeTab.focusHistory == [c, a])
    }

    @Test func focusNeighborReturnsToPaneYouCameFrom() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        let c = s.splitPane(b, axis: .vertical, cwd: "/a")!
        let layout = Geometry.layout(
            s.activeTab.tree, in: Rect(x: 0, y: 0, width: 101, height: 50), dividerThickness: 1)
        #expect(s.focusNeighbor(.left, layout: layout) == a)
        #expect(s.focusNeighbor(.right, layout: layout) == c)
        s.focusPane(b)
        #expect(s.focusNeighbor(.left, layout: layout) == a)
        #expect(s.focusNeighbor(.right, layout: layout) == b)
    }

    @Test func switchTabByPositionOutOfRangeReturnsFalse() {
        var s = SessionState(initialCwd: "/a")
        let ws = s.activeWorkspaceID
        let first = s.activeTab.id
        _ = s.newTab(in: ws, cwd: "/a")
        let second = s.activeTab.id
        #expect(s.selectTab(position: 0) == false)
        #expect(s.selectTab(position: 3) == false)
        #expect(s.activeTab.id == second)
        #expect(s.selectTab(position: 1) == true)
        #expect(s.activeTab.id == first)
    }

    @Test func nextAndPreviousTabWrap() {
        var s = SessionState(initialCwd: "/a")
        let ws = s.activeWorkspaceID
        let first = s.activeTab.id
        _ = s.newTab(in: ws, cwd: "/a")
        let second = s.activeTab.id
        s.nextTab()
        #expect(s.activeTab.id == first)
        s.previousTab()
        #expect(s.activeTab.id == second)
        s.selectTab(first)
        #expect(s.activeTab.id == first)
    }

    @Test func nextAndPreviousWorkspaceWrap() {
        var s = SessionState(initialCwd: "/a")
        let first = s.activeWorkspaceID
        _ = s.newWorkspace(cwd: "/b")
        let second = s.activeWorkspaceID
        s.nextWorkspace()
        #expect(s.activeWorkspaceID == first)
        s.previousWorkspace()
        #expect(s.activeWorkspaceID == second)
        s.selectWorkspace(first)
        #expect(s.activeWorkspaceID == first)
    }

    @Test func setRatioAppliesToActiveTab() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        s.setRatio(0.3, at: [])
        #expect(s.activeTab.tree == .split(axis: .horizontal, ratio: 0.3, first: .leaf(a), second: .leaf(b)))
    }

    @Test func swapPaneMovesFocusedPaneAndWraps() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        let c = s.splitPane(b, axis: .vertical, cwd: "/a")!
        #expect(s.activeTab.tree.panes == [a, b, c])
        #expect(s.focusedPane.id == c)

        let swappedPrevious = s.swapPane(by: -1)
        #expect(swappedPrevious)
        #expect(s.activeTab.tree.panes == [a, c, b])
        #expect(s.focusedPane.id == c)

        let swappedNext = s.swapPane(by: 1)
        #expect(swappedNext)
        #expect(s.activeTab.tree.panes == [a, b, c])

        // 末尾から next でラップして先頭と入れ替わる
        let swappedWrap = s.swapPane(by: 1)
        #expect(swappedWrap)
        #expect(s.activeTab.tree.panes == [c, b, a])
        #expect(s.focusedPane.id == c)
    }

    @Test func swapPaneIsNoopWithSinglePaneAndClearsZoom() {
        var s = SessionState(initialCwd: "/a")
        let swappedSingle = s.swapPane(by: 1)
        #expect(!swappedSingle)
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        s.toggleZoom()
        #expect(s.activeTab.zoomedPaneID == b)
        let swappedZoomed = s.swapPane(by: 1)
        #expect(swappedZoomed)
        #expect(s.activeTab.zoomedPaneID == nil)
        #expect(s.activeTab.tree.panes == [b, a])
    }

    @Test func pinIsDroppedWhenTheAgentEnds() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        s.setAgent(a, AgentInfo(kind: .claude, state: .working))
        s.setPinned(a, true)
        s.setAgent(a, AgentInfo(kind: .claude, state: .idle))
        #expect(s.panes[a]?.pinned == true)
        s.setAgent(a, nil)
        #expect(s.panes[a]?.pinned == false)
    }

    @Test func pinSurvivesRestoreBeforeDetection() throws {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        s.setPinned(a, true)
        var restored = try #require(SessionState(restoring: SessionSnapshot(state: s)))
        #expect(restored.panes[a]?.pinned == true)
        restored.setAgent(a, nil)
        #expect(restored.panes[a]?.pinned == true)
    }

    @Test func processLabelPrefersAgentKindThenAppThenProcess() {
        var s = SessionState(initialCwd: "/a")
        let pane = s.focusedPane.id
        s.updatePane(pane) { $0.processName = "node" }
        #expect(s.processLabel(of: s.activeTab) == "node")
        s.updatePane(pane) { $0.agent = AgentInfo(kind: .claude, state: .working, app: "claude-code") }
        #expect(s.processLabel(of: s.activeTab) == "claude")
        s.updatePane(pane) { $0.agent = AgentInfo(kind: .other, state: .working, app: "my-agent") }
        #expect(s.processLabel(of: s.activeTab) == "my-agent")
        s.updatePane(pane) { $0.agent = AgentInfo(kind: .other, state: .working) }
        #expect(s.processLabel(of: s.activeTab) == "node")
    }

    @Test func processLabelFollowsTheFocusedPane() {
        var s = SessionState(initialCwd: "/a")
        let first = s.focusedPane.id
        let second = s.splitPane(first, axis: .horizontal, cwd: "/a")!
        s.updatePane(first) { $0.processName = "vim" }
        s.updatePane(second) { $0.processName = "less" }
        #expect(s.processLabel(of: s.activeTab) == "less")
        s.focusPane(first)
        #expect(s.processLabel(of: s.activeTab) == "vim")
    }

    @Test func processLabelIsNilWithoutAnyName() {
        var s = SessionState(initialCwd: "/a")
        #expect(s.processLabel(of: s.activeTab) == nil)
        s.updatePane(s.focusedPane.id) { $0.processName = "" }
        #expect(s.processLabel(of: s.activeTab) == nil)
    }
}
