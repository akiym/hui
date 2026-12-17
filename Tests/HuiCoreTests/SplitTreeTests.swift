import Testing

@testable import HuiCore

@Suite struct SplitTreeTests {
    @Test func insertingSplitsLeafWithNewPaneSecond() {
        let a = PaneID()
        let b = PaneID()
        let tree = SplitTree.leaf(a).inserting(b, splitting: a, axis: .horizontal)
        #expect(tree == .split(axis: .horizontal, ratio: 0.5, first: .leaf(a), second: .leaf(b)))
        #expect(tree?.panes == [a, b])
    }

    @Test func insertingReturnsNilForMissingPane() {
        let a = PaneID()
        let b = PaneID()
        let c = PaneID()
        #expect(SplitTree.leaf(a).inserting(b, splitting: c, axis: .vertical) == nil)
    }

    @Test func removeCollapsesParentAndKeepsSiblingRatio() {
        let a = PaneID()
        let b = PaneID()
        let c = PaneID()
        let tree = SplitTree.split(
            axis: .horizontal, ratio: 0.3,
            first: .leaf(a),
            second: .split(axis: .vertical, ratio: 0.7, first: .leaf(b), second: .leaf(c)))
        #expect(tree.removing(b) == .split(axis: .horizontal, ratio: 0.3, first: .leaf(a), second: .leaf(c)))
        #expect(SplitTree.leaf(a).removing(a) == nil)
    }

    @Test func swappingExchangesLeaves() {
        let a = PaneID()
        let b = PaneID()
        let tree = SplitTree.leaf(a).inserting(b, splitting: a, axis: .horizontal)!
        #expect(tree.swapping(a, b).panes == [b, a])
    }

    @Test func settingRatioClampsAndIgnoresLeafPath() {
        let a = PaneID()
        let b = PaneID()
        let tree = SplitTree.leaf(a).inserting(b, splitting: a, axis: .horizontal)!
        #expect(
            tree.settingRatio(0.95, at: []) == .split(axis: .horizontal, ratio: 0.9, first: .leaf(a), second: .leaf(b)))
        #expect(
            tree.settingRatio(0.0, at: []) == .split(axis: .horizontal, ratio: 0.1, first: .leaf(a), second: .leaf(b)))
        #expect(SplitTree.leaf(a).settingRatio(0.3, at: []) == .leaf(a))
        #expect(tree.settingRatio(0.3, at: [.first]) == tree)
    }

    @Test func pathToPane() {
        let a = PaneID()
        let b = PaneID()
        let c = PaneID()
        let tree = SplitTree.split(
            axis: .horizontal, ratio: 0.3,
            first: .leaf(a),
            second: .split(axis: .vertical, ratio: 0.7, first: .leaf(b), second: .leaf(c)))
        #expect(tree.path(to: c) == [.second, .second])
        #expect(tree.path(to: a) == [.first])
        #expect(tree.path(to: PaneID()) == nil)
    }
}
