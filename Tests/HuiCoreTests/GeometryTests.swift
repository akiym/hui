import Testing

@testable import HuiCore

private func near(_ r: Rect, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Bool {
    abs(r.x - x) < 1e-9 && abs(r.y - y) < 1e-9 && abs(r.width - w) < 1e-9 && abs(r.height - h) < 1e-9
}

@Test func layoutSplitsWidthByRatioWithDivider() {
    let a = PaneID()
    let b = PaneID()
    let tree = SplitTree.split(axis: .horizontal, ratio: 0.25, first: .leaf(a), second: .leaf(b))
    let layout = Geometry.layout(tree, in: Rect(x: 0, y: 0, width: 101, height: 50), dividerThickness: 1)
    #expect(near(layout.panes[a]!, 0, 0, 25, 50))
    #expect(near(layout.panes[b]!, 26, 0, 75, 50))
    #expect(layout.dividers.count == 1)
    #expect(layout.dividers[0].path == [])
    #expect(layout.dividers[0].axis == .horizontal)
    #expect(near(layout.dividers[0].rect, 25, 0, 1, 50))
}

@Test func layoutClampsNegativeSizes() {
    let a = PaneID()
    let b = PaneID()
    let c = PaneID()
    let tree = SplitTree.split(
        axis: .horizontal, ratio: 0.5, first: .leaf(a),
        second: .split(axis: .vertical, ratio: 0.5, first: .leaf(b), second: .leaf(c)))
    let layout = Geometry.layout(tree, in: Rect(x: 0, y: 0, width: 0.5, height: 0.5), dividerThickness: 1)
    #expect(layout.panes.count == 3)
    for rect in layout.panes.values {
        #expect(rect.width >= 0)
        #expect(rect.height >= 0)
    }
}

private func threePaneLayout() -> (PaneID, PaneID, PaneID, Layout) {
    let a = PaneID()
    let b = PaneID()
    let c = PaneID()
    let tree = SplitTree.split(
        axis: .horizontal, ratio: 0.5,
        first: .leaf(a),
        second: .split(axis: .vertical, ratio: 0.5, first: .leaf(b), second: .leaf(c)))
    let layout = Geometry.layout(tree, in: Rect(x: 0, y: 0, width: 101, height: 50), dividerThickness: 1)
    return (a, b, c, layout)
}

@Test func neighborRightPicksLargestOverlapThenNearestCenter() {
    let (a, b, c, layout) = threePaneLayout()
    #expect(Geometry.neighbor(of: a, direction: .right, in: layout) == b)
    #expect(Geometry.neighbor(of: b, direction: .left, in: layout) == a)
    #expect(Geometry.neighbor(of: b, direction: .up, in: layout) == nil)
    #expect(Geometry.neighbor(of: b, direction: .down, in: layout) == c)
    #expect(Geometry.neighbor(of: c, direction: .up, in: layout) == b)
}

@Test func neighborPrefersLargerOverlap() {
    let a = PaneID()
    let b = PaneID()
    let c = PaneID()
    let tree = SplitTree.split(
        axis: .horizontal, ratio: 0.5,
        first: .leaf(a),
        second: .split(axis: .vertical, ratio: 0.8, first: .leaf(b), second: .leaf(c)))
    let layout = Geometry.layout(tree, in: Rect(x: 0, y: 0, width: 101, height: 101), dividerThickness: 1)
    #expect(Geometry.neighbor(of: a, direction: .right, in: layout) == b)
}

@Test func neighborDoesNotWrap() {
    let (a, _, c, layout) = threePaneLayout()
    #expect(Geometry.neighbor(of: a, direction: .left, in: layout) == nil)
    #expect(Geometry.neighbor(of: c, direction: .right, in: layout) == nil)
    #expect(Geometry.neighbor(of: c, direction: .down, in: layout) == nil)
}

@Test func neighborIgnoresPanesBeyondDividerGap() {
    // a | b | c と横に 3 つ並ぶとき、a の右は b であって c ではない
    let a = PaneID()
    let b = PaneID()
    let c = PaneID()
    let tree = SplitTree.split(
        axis: .horizontal, ratio: 0.5,
        first: .leaf(a),
        second: .split(axis: .horizontal, ratio: 0.5, first: .leaf(b), second: .leaf(c)))
    let layout = Geometry.layout(tree, in: Rect(x: 0, y: 0, width: 300, height: 100), dividerThickness: 1)
    #expect(Geometry.neighbor(of: a, direction: .right, in: layout) == b)
    #expect(Geometry.neighbor(of: c, direction: .left, in: layout) == b)
}

@Test func neighborPicksNearestCenterAmongEqualOverlaps() {
    // 左 a、右に b/c/d を高さ 100 ずつ(ディバイダ 1 を挟む)で並べる。overlap は同じなので a の中央と並ぶ c が選ばれる
    let a = PaneID()
    let b = PaneID()
    let c = PaneID()
    let d = PaneID()
    let tree = SplitTree.split(
        axis: .horizontal, ratio: 0.5,
        first: .leaf(a),
        second: .split(
            axis: .vertical, ratio: 100.0 / 301.0,
            first: .leaf(b),
            second: .split(axis: .vertical, ratio: 0.5, first: .leaf(c), second: .leaf(d))))
    let layout = Geometry.layout(tree, in: Rect(x: 0, y: 0, width: 200, height: 302), dividerThickness: 1)
    #expect(Geometry.neighbor(of: a, direction: .right, in: layout) == c)
}

@Test func neighborRequiresEdgeOverlap() {
    // 左上 a / 左下 b、右上 c / 右下 d の田の字で、a の右は c、b の右は d
    let a = PaneID()
    let b = PaneID()
    let c = PaneID()
    let d = PaneID()
    let tree = SplitTree.split(
        axis: .horizontal, ratio: 0.5,
        first: .split(axis: .vertical, ratio: 0.5, first: .leaf(a), second: .leaf(b)),
        second: .split(axis: .vertical, ratio: 0.5, first: .leaf(c), second: .leaf(d)))
    let layout = Geometry.layout(tree, in: Rect(x: 0, y: 0, width: 201, height: 201), dividerThickness: 1)
    #expect(Geometry.neighbor(of: a, direction: .right, in: layout) == c)
    #expect(Geometry.neighbor(of: b, direction: .right, in: layout) == d)
    #expect(Geometry.neighbor(of: d, direction: .up, in: layout) == c)
    #expect(Geometry.neighbor(of: d, direction: .left, in: layout) == b)
}

@Test func neighborOfUnknownPaneIsNil() {
    let (_, _, _, layout) = threePaneLayout()
    #expect(Geometry.neighbor(of: PaneID(), direction: .right, in: layout) == nil)
}

@Test func neighborPrefersMostRecentlyFocusedCandidate() {
    let (a, b, c, layout) = threePaneLayout()
    #expect(Geometry.neighbor(of: a, direction: .right, in: layout, recent: [c, a]) == c)
    #expect(Geometry.neighbor(of: a, direction: .right, in: layout, recent: [b, c, a]) == c)
    #expect(Geometry.neighbor(of: a, direction: .right, in: layout, recent: [c, b, a]) == b)
}

@Test func neighborWithoutRecentCandidateKeepsGeometryRule() {
    let (a, b, _, layout) = threePaneLayout()
    #expect(Geometry.neighbor(of: a, direction: .right, in: layout, recent: [a]) == b)
}

@Test func neighborIgnoresRecentPanesThatAreNotAdjacent() {
    let a = PaneID()
    let b = PaneID()
    let c = PaneID()
    let tree = SplitTree.split(
        axis: .horizontal, ratio: 0.5,
        first: .leaf(a),
        second: .split(axis: .horizontal, ratio: 0.5, first: .leaf(b), second: .leaf(c)))
    let layout = Geometry.layout(tree, in: Rect(x: 0, y: 0, width: 300, height: 100), dividerThickness: 1)
    #expect(Geometry.neighbor(of: a, direction: .right, in: layout, recent: [c, a]) == b)
}

@Test func neighborPrefersRecentCandidateEvenWithLessOverlap() {
    let a = PaneID()
    let b = PaneID()
    let c = PaneID()
    let tree = SplitTree.split(
        axis: .horizontal, ratio: 0.5,
        first: .leaf(a),
        second: .split(axis: .vertical, ratio: 0.7, first: .leaf(b), second: .leaf(c)))
    let layout = Geometry.layout(tree, in: Rect(x: 0, y: 0, width: 101, height: 101), dividerThickness: 1)
    #expect(Geometry.neighbor(of: a, direction: .right, in: layout) == b)
    #expect(Geometry.neighbor(of: a, direction: .right, in: layout, recent: [c, a]) == c)
    #expect(Geometry.neighbor(of: a, direction: .right, in: layout, recent: [c, b, a]) == b)
}

@Test func focusedSegmentsOfLeftPaneCoverWholeVerticalDividerOnly() {
    let (a, _, _, layout) = threePaneLayout()
    let segments = Geometry.focusedDividerSegments(of: a, in: layout)
    #expect(segments.count == 1)
    #expect(near(segments[[]]!, 50, 0, 1, 50))
}

@Test func focusedSegmentsOfTopRightPaneStopOneThicknessBelowItsBottomEdge() {
    let (_, b, _, layout) = threePaneLayout()
    let segments = Geometry.focusedDividerSegments(of: b, in: layout)
    #expect(segments.count == 2)
    // 縦線は上端から b の下辺 + 太さ(= 横線の行)まで。下半分(c に接する区間)は含まない
    #expect(near(segments[[]]!, 50, 0, 1, 25.5))
    #expect(near(segments[[.second]]!, 51, 24.5, 50, 1))
}

@Test func focusedSegmentsOfBottomRightPaneStartOneThicknessAboveItsTopEdge() {
    let (_, _, c, layout) = threePaneLayout()
    let segments = Geometry.focusedDividerSegments(of: c, in: layout)
    #expect(segments.count == 2)
    #expect(near(segments[[]]!, 50, 24.5, 1, 25.5))
    #expect(near(segments[[.second]]!, 51, 24.5, 50, 1))
}

// 2 ペインだけだとどちらにフォーカスがあっても線全体に接するので、先のペインは線の始まり側、後のペインは終わり側の半分で表す
private func twoPaneLayout(axis: SplitAxis) -> (PaneID, PaneID, Layout) {
    let a = PaneID()
    let b = PaneID()
    let tree = SplitTree.split(axis: axis, ratio: 0.25, first: .leaf(a), second: .leaf(b))
    let layout = Geometry.layout(tree, in: Rect(x: 0, y: 0, width: 81, height: 41), dividerThickness: 1)
    return (a, b, layout)
}

@Test func focusedSegmentsOfLeftPaneInTwoPaneSplitIsUpperHalf() {
    let (a, _, layout) = twoPaneLayout(axis: .horizontal)
    let segments = Geometry.focusedDividerSegments(of: a, in: layout)
    #expect(segments.count == 1)
    #expect(near(segments[[]]!, 20, 0, 1, 20.5))
}

@Test func focusedSegmentsOfRightPaneInTwoPaneSplitIsLowerHalf() {
    let (_, b, layout) = twoPaneLayout(axis: .horizontal)
    let segments = Geometry.focusedDividerSegments(of: b, in: layout)
    #expect(segments.count == 1)
    #expect(near(segments[[]]!, 20, 20.5, 1, 20.5))
}

@Test func focusedSegmentsOfTopPaneInTwoPaneSplitIsLeftHalf() {
    let (a, _, layout) = twoPaneLayout(axis: .vertical)
    let segments = Geometry.focusedDividerSegments(of: a, in: layout)
    #expect(segments.count == 1)
    #expect(near(segments[[]]!, 0, 10, 40.5, 1))
}

@Test func focusedSegmentsOfBottomPaneInTwoPaneSplitIsRightHalf() {
    let (_, b, layout) = twoPaneLayout(axis: .vertical)
    let segments = Geometry.focusedDividerSegments(of: b, in: layout)
    #expect(segments.count == 1)
    #expect(near(segments[[]]!, 40.5, 10, 40.5, 1))
}

@Test func focusedSegmentsOfUnknownPaneAreEmpty() {
    let (_, _, _, layout) = threePaneLayout()
    #expect(Geometry.focusedDividerSegments(of: PaneID(), in: layout).isEmpty)
}

@Test func dividerKnowsItsSplitRectAndTheRatioUnderAPoint() throws {
    let a = PaneID()
    let b = PaneID()
    let c = PaneID()
    let tree = SplitTree.split(
        axis: .horizontal, ratio: 0.5, first: .leaf(a),
        second: .split(axis: .vertical, ratio: 0.5, first: .leaf(b), second: .leaf(c)))
    let layout = Geometry.layout(tree, in: Rect(x: 10, y: 20, width: 201, height: 101), dividerThickness: 1)

    let outer = try #require(layout.dividers.first { $0.path == [] })
    #expect(near(outer.splitRect, 10, 20, 201, 101))
    #expect(outer.ratio(atX: 10 + 50, y: 0) == 0.25)

    // 入れ子の分割は自分の矩形(右半分)の中での比率になる
    let inner = try #require(layout.dividers.first { $0.path == [.second] })
    #expect(near(inner.splitRect, 111, 20, 100, 101))
    #expect(inner.ratio(atX: 0, y: 20 + 75) == 0.75)
}

@Test func dividerHasNoRatioWhenTheSplitIsOnlyAsWideAsTheDivider() throws {
    let tree = SplitTree.split(axis: .horizontal, ratio: 0.5, first: .leaf(PaneID()), second: .leaf(PaneID()))
    let layout = Geometry.layout(tree, in: Rect(x: 0, y: 0, width: 1, height: 50), dividerThickness: 1)
    #expect(try #require(layout.dividers.first).ratio(atX: 0, y: 0) == nil)
}
