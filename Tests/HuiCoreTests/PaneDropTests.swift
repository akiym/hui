import Testing

@testable import HuiCore

@Suite struct PaneDropTests {
    private let rect = Rect(x: 0, y: 0, width: 100, height: 80)

    @Test func centerIsSwapAndQuartersAreEdges() {
        #expect(PaneDrop.zone(x: 50, y: 40, in: rect) == .swap)
        #expect(PaneDrop.zone(x: 10, y: 40, in: rect) == .edge(.left))
        #expect(PaneDrop.zone(x: 90, y: 40, in: rect) == .edge(.right))
        #expect(PaneDrop.zone(x: 50, y: 5, in: rect) == .edge(.up))
        #expect(PaneDrop.zone(x: 50, y: 75, in: rect) == .edge(.down))
        #expect(PaneDrop.zone(x: 25, y: 40, in: rect) == .swap)  // ちょうど 1/4 は中央
        #expect(PaneDrop.zone(x: 24.9, y: 40, in: rect) == .edge(.left))
    }

    @Test func cornerPicksTheRelativelyNearerSide() {
        #expect(PaneDrop.zone(x: 5, y: 15, in: rect) == .edge(.left))  // 5/100 < 15/80
        #expect(PaneDrop.zone(x: 15, y: 4, in: rect) == .edge(.up))  // 4/80 < 15/100
    }

    @Test func movingBesideEachEdge() {
        let a = PaneID()
        let b = PaneID()
        let tree = SplitTree.split(axis: .horizontal, ratio: 0.3, first: .leaf(a), second: .leaf(b))
        #expect(
            tree.moving(a, beside: b, edge: .right)
                == .split(axis: .horizontal, ratio: 0.5, first: .leaf(b), second: .leaf(a)))
        #expect(
            tree.moving(a, beside: b, edge: .up)
                == .split(axis: .vertical, ratio: 0.5, first: .leaf(a), second: .leaf(b)))
        #expect(
            tree.moving(a, beside: b, edge: .down)
                == .split(axis: .vertical, ratio: 0.5, first: .leaf(b), second: .leaf(a)))
        #expect(tree.moving(a, beside: a, edge: .left) == nil)
        #expect(tree.moving(PaneID(), beside: b, edge: .left) == nil)
    }

    @Test func movingOutOfANestedSplitCollapsesItsParent() {
        let a = PaneID()
        let b = PaneID()
        let c = PaneID()
        let tree = SplitTree.split(
            axis: .horizontal, ratio: 0.3, first: .leaf(a),
            second: .split(axis: .vertical, ratio: 0.7, first: .leaf(b), second: .leaf(c)))
        #expect(
            tree.moving(c, beside: a, edge: .left)
                == .split(
                    axis: .horizontal, ratio: 0.3,
                    first: .split(axis: .horizontal, ratio: 0.5, first: .leaf(c), second: .leaf(a)),
                    second: .leaf(b)))
    }

    @Test func sameShapeDropChangesNothing() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        s.setRatio(0.3, at: [])
        let before = s.activeTab.tree
        let dropped = s.dropPane(a, on: b, zone: .edge(.left))
        #expect(!dropped)
        #expect(s.activeTab.tree == before)
        #expect(
            s.dropPreview(
                a, on: b, zone: .edge(.left), in: Rect(x: 0, y: 0, width: 101, height: 50), dividerThickness: 1) == nil)
    }

    @Test func dropSwapsOrMovesAndFocusesTheGrabbedPane() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        let c = s.splitPane(b, axis: .vertical, cwd: "/a")!
        let swapped = s.dropPane(a, on: c, zone: .swap)
        #expect(swapped)
        #expect(s.activeTab.tree.panes == [c, b, a])
        #expect(s.focusedPane.id == a)
        let moved = s.dropPane(b, on: a, zone: .edge(.down))
        #expect(moved)
        #expect(
            s.activeTab.tree
                == .split(
                    axis: .horizontal, ratio: 0.5, first: .leaf(c),
                    second: .split(axis: .vertical, ratio: 0.5, first: .leaf(a), second: .leaf(b))))
        #expect(s.focusedPane.id == b)
    }

    @Test func zoomedTabRefusesDrops() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        s.toggleZoom()
        let refused = s.dropPane(b, on: a, zone: .swap)
        #expect(!refused)
        #expect(s.activeTab.tree.panes == [a, b])
    }

    @Test func previewIsWhereThePaneLands() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        let area = Rect(x: 0, y: 0, width: 101, height: 51)
        let layout = Geometry.layout(s.activeTab.tree, in: area, dividerThickness: 1)
        #expect(s.dropPreview(a, on: b, zone: .swap, in: area, dividerThickness: 1) == layout.panes[b])
        // a を b の上端へ: 移した後は縦並びで a が上半分の全幅
        #expect(
            s.dropPreview(a, on: b, zone: .edge(.up), in: area, dividerThickness: 1)
                == Rect(x: 0, y: 0, width: 101, height: 25))
    }

    @Test func unknownPaneIsIgnored() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        _ = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        let tree = s.activeTab.tree
        let focused = s.focusedPane.id
        let area = Rect(x: 0, y: 0, width: 101, height: 50)
        let unknownGrabbed = s.dropPane(PaneID(), on: a, zone: .swap)
        let unknownTarget = s.dropPane(a, on: PaneID(), zone: .edge(.left))
        #expect(!unknownGrabbed)
        #expect(!unknownTarget)
        #expect(s.activeTab.tree == tree)
        #expect(s.focusedPane.id == focused)
        #expect(s.dropPreview(PaneID(), on: a, zone: .swap, in: area, dividerThickness: 1) == nil)
        #expect(s.dropPreview(a, on: PaneID(), zone: .edge(.left), in: area, dividerThickness: 1) == nil)
    }

    @Test func movingAnOuterPaneIntoANestedSplit() {
        let a = PaneID()
        let b = PaneID()
        let c = PaneID()
        let tree = SplitTree.split(
            axis: .horizontal, ratio: 0.3, first: .leaf(a),
            second: .split(axis: .vertical, ratio: 0.7, first: .leaf(b), second: .leaf(c)))
        #expect(
            tree.moving(a, beside: b, edge: .up)
                == .split(
                    axis: .vertical, ratio: 0.7,
                    first: .split(axis: .vertical, ratio: 0.5, first: .leaf(a), second: .leaf(b)),
                    second: .leaf(c)))
    }

    // 2 タブ: tab1 = [a | b](a がフォーカス)、tab2 = [c]。アクティブは tab1
    private func twoTabs() -> (state: SessionState, a: PaneID, b: PaneID, c: PaneID, tab1: TabID, tab2: TabID) {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
        let tab1 = s.activeTab.id
        let c = s.newTab(in: s.activeWorkspaceID, cwd: "/a")
        let tab2 = s.activeTab.id
        s.focusPane(a)
        return (s, a, b, c, tab1, tab2)
    }

    @Test func placingPutsAnOutsidePaneBesideTheTarget() {
        let a = PaneID()
        let b = PaneID()
        let x = PaneID()
        let tree = SplitTree.split(axis: .horizontal, ratio: 0.3, first: .leaf(a), second: .leaf(b))
        #expect(
            tree.placing(x, beside: b, edge: .up)
                == .split(
                    axis: .horizontal, ratio: 0.3, first: .leaf(a),
                    second: .split(axis: .vertical, ratio: 0.5, first: .leaf(x), second: .leaf(b))))
        #expect(tree.placing(x, beside: PaneID(), edge: .up) == nil)
        #expect(tree.placing(a, beside: b, edge: .up) == nil)
    }

    @Test func tabContainingFindsAcrossTabs() {
        let f = twoTabs()
        #expect(f.state.tab(containing: f.a)?.id == f.tab1)
        #expect(f.state.tab(containing: f.c)?.id == f.tab2)
        #expect(f.state.tab(containing: PaneID()) == nil)
    }

    @Test func crossTabSwapExchangesBothTreesAndHandsFocusToTheTarget() {
        let f = twoTabs()
        var s = f.state
        let r1 = s.dropPane(f.a, on: f.c, zone: .swap)
        #expect(r1)
        #expect(s.tab(f.tab1)?.tree == .split(axis: .horizontal, ratio: 0.5, first: .leaf(f.c), second: .leaf(f.b)))
        #expect(s.tab(f.tab2)?.tree == .leaf(f.a))
        #expect(s.tab(f.tab1)?.focusedPaneID == f.c)
        #expect(s.tab(f.tab1)?.focusHistory.contains(f.a) == false)
        #expect(s.tab(f.tab2)?.focusHistory.contains(f.c) == false)
        #expect(s.activeTab.id == f.tab2)
        #expect(s.focusedPane.id == f.a)
    }

    @Test func crossTabSwapKeepsSourceFocusWhenGrabbedPaneWasNotFocused() {
        let f = twoTabs()
        var s = f.state
        s.focusPane(f.b)
        let r2 = s.dropPane(f.a, on: f.c, zone: .swap)
        #expect(r2)
        #expect(s.tab(f.tab1)?.focusedPaneID == f.b)
        #expect(s.tab(f.tab1)?.focusHistory.contains(f.a) == false)
    }

    @Test func crossTabSwapPutsTargetWhereGrabbedPaneWasInSourceHistory() {
        let f = twoTabs()
        var s = f.state
        s.focusPane(f.b)  // 履歴: a, b
        let ok = s.dropPane(f.a, on: f.c, zone: .swap)
        #expect(ok)
        #expect(s.tab(f.tab1)?.focusHistory == [f.c, f.b])
    }

    @Test func crossTabDropClearsSourceZoomEvenWhenAnotherPaneIsZoomed() {
        let f = twoTabs()
        var s = f.state
        s.focusPane(f.b)
        s.toggleZoom()  // tab1 は b をズーム、掴むのは a
        #expect(s.tab(f.tab1)?.zoomedPaneID == f.b)
        let edgeOK = s.dropPane(f.a, on: f.c, zone: .edge(.left))
        #expect(edgeOK)
        #expect(s.tab(f.tab1)?.zoomedPaneID == nil)
        #expect(s.tab(f.tab1)?.tree == .leaf(f.b))
        #expect(s.tab(f.tab2)?.tree == .split(axis: .horizontal, ratio: 0.5, first: .leaf(f.a), second: .leaf(f.c)))

        var t = f.state
        t.focusPane(f.b)
        t.toggleZoom()
        let swapOK = t.dropPane(f.a, on: f.c, zone: .swap)
        #expect(swapOK)
        #expect(t.tab(f.tab1)?.zoomedPaneID == nil)
        #expect(t.tab(f.tab1)?.tree == .split(axis: .horizontal, ratio: 0.5, first: .leaf(f.c), second: .leaf(f.b)))
    }

    @Test func crossTabEdgeMovePlacesBesideTargetAndRefocusesSource() {
        let f = twoTabs()
        var s = f.state
        let d = s.splitPane(f.b, axis: .vertical, cwd: "/a")!  // tab1 = [a | (b / d)]、d がフォーカス
        s.focusPane(f.b)
        s.focusPane(f.a)  // 履歴: d, b, a
        let r3 = s.dropPane(f.a, on: f.c, zone: .edge(.left))
        #expect(r3)
        #expect(s.tab(f.tab1)?.tree == .split(axis: .vertical, ratio: 0.5, first: .leaf(f.b), second: .leaf(d)))
        #expect(s.tab(f.tab1)?.focusedPaneID == f.b)
        #expect(s.tab(f.tab2)?.tree == .split(axis: .horizontal, ratio: 0.5, first: .leaf(f.a), second: .leaf(f.c)))
        #expect(s.activeTab.id == f.tab2)
        #expect(s.focusedPane.id == f.a)
        #expect(s.panes.count == 4)
    }

    @Test func crossTabEdgeMoveRemovesEmptiedSourceTab() {
        var s = SessionState(initialCwd: "/a")
        let a = s.focusedPane.id
        let tab1 = s.activeTab.id
        let c = s.newTab(in: s.activeWorkspaceID, cwd: "/a")
        let tab2 = s.activeTab.id
        let r4 = s.dropPane(a, on: c, zone: .edge(.down))
        #expect(r4)
        #expect(s.activeWorkspace.tabs.map(\.id) == [tab2])
        #expect(s.tab(tab1) == nil)
        #expect(s.tab(tab2)?.tree == .split(axis: .vertical, ratio: 0.5, first: .leaf(c), second: .leaf(a)))
        #expect(s.focusedPane.id == a)
        #expect(s.panes.count == 2)
    }

    @Test func crossTabDropRefusesZoomedTargetTabAndOtherWorkspaces() {
        let f = twoTabs()
        var s = f.state
        s.selectTab(f.tab2)
        s.toggleZoom()  // 1 ペインでも zoomedPaneID は立つ
        s.selectTab(f.tab1)
        let before = s
        let r5 = s.dropPane(f.a, on: f.c, zone: .swap)
        #expect(!r5)
        let r6 = s.dropPane(f.a, on: f.c, zone: .edge(.left))
        #expect(!r6)
        #expect(s == before)
        var t = SessionState(initialCwd: "/a")
        let p = t.focusedPane.id
        let q = t.newWorkspace(cwd: "/b")
        let beforeT = t
        let r7 = t.dropPane(p, on: q, zone: .edge(.left))
        #expect(!r7)
        #expect(t == beforeT)
    }

    @Test func crossTabPreviewUsesTargetTabLayout() {
        let f = twoTabs()
        let area = Rect(x: 0, y: 0, width: 101, height: 51)
        #expect(f.state.dropPreview(f.a, on: f.c, zone: .swap, in: area, dividerThickness: 1) == area)
        #expect(
            f.state.dropPreview(f.a, on: f.c, zone: .edge(.right), in: area, dividerThickness: 1)
                == Rect(x: 51, y: 0, width: 50, height: 51))
    }

    @Test func movePaneToNewTabAppendsALeafTabAndCleansUpSource() {
        let f = twoTabs()
        var s = f.state
        let r8 = s.movePaneToNewTab(f.a)
        #expect(r8)
        let tabs = s.activeWorkspace.tabs
        #expect(tabs.count == 3)
        #expect(Array(tabs.map(\.id).prefix(2)) == [f.tab1, f.tab2])
        #expect(tabs[2].tree == .leaf(f.a))
        #expect(tabs[2].name == nil)
        #expect(s.activeTab.id == tabs[2].id)
        #expect(s.focusedPane.id == f.a)
        #expect(s.tab(f.tab1)?.tree == .leaf(f.b))
        #expect(s.tab(f.tab1)?.focusedPaneID == f.b)
        #expect(s.panes.count == 3)
    }

    @Test func movePaneToNewTabRefusesTheOnlyPaneOfATab() {
        let f = twoTabs()
        var s = f.state
        let before = s
        let r9 = s.movePaneToNewTab(f.c)
        #expect(!r9)
        #expect(s == before)
        let r10 = s.movePaneToNewTab(PaneID())
        #expect(!r10)
    }
}
