import Foundation
import Testing

@testable import HuiCore

@Suite struct SidebarDropTests {
    let a = WorkspaceID(), b = WorkspaceID(), c = WorkspaceID(), e = WorkspaceID()

    func rows(_ tree: SpaceTree) -> [SidebarDropRow] {
        tree.rows.enumerated().map { i, row in
            SidebarDropRow(node: row.node, depth: row.depth, minY: Double(i * 20), maxY: Double(i * 20 + 20))
        }
    }

    func target(_ tree: SpaceTree, _ dragging: SidebarNodeID, _ y: Double) -> SidebarDropTarget? {
        SidebarDrop.target(rows: rows(tree), dragging: dragging, y: y, tree: tree)
    }

    /// [a, d{b}, c]
    func withDirectory(collapsed: Bool = false) -> (SpaceTree, SpaceDirectory) {
        var t = SpaceTree(spaces: [a, b, c])
        let d = SpaceDirectory(name: "d")
        t.wrap(b, in: d)
        if collapsed { t.toggle(d.id) }
        return (t, d)
    }

    @Test func middleBandOfDirectoryRowDropsInto() {
        let (t, d) = withDirectory()
        #expect(target(t, .space(c), 30) == .into(d.id))
        #expect(target(t, .space(c), 24) == .gap(parent: nil, index: 1, depth: 0, lineY: 20))
        #expect(target(t, .space(c), 36) == .gap(parent: d.id, index: 0, depth: 1, lineY: 40))
    }

    @Test func gapBeforeRowUsesThatRowsParentAndDepth() {
        var t = SpaceTree(spaces: [a, b, c])
        let d = SpaceDirectory(name: "d")
        t.wrap(b, in: d)
        _ = t.move(.space(c), to: d.id, at: 1)
        #expect(target(t, .space(a), 61) == .gap(parent: d.id, index: 1, depth: 1, lineY: 60))
    }

    @Test func gapBelowLastRowIsTopLevelEnd() {
        var t = SpaceTree(spaces: [a, b])
        let d = SpaceDirectory(name: "d")
        t.wrap(b, in: d)
        #expect(target(t, .space(a), 1000) == .gap(parent: nil, index: 1, depth: 0, lineY: 60))
    }

    @Test func gapAdjacentToDraggedNodeIsNil() {
        let t = SpaceTree(spaces: [a, b, c])
        #expect(target(t, .space(b), 21) == nil)
        #expect(target(t, .space(b), 41) == nil)
    }

    @Test func intoDirectoryWhereDraggedIsLastChildIsNil() {
        var t = SpaceTree(spaces: [a, b, c])
        let d = SpaceDirectory(name: "d")
        t.wrap(a, in: d)
        _ = t.move(.space(b), to: d.id, at: 1)
        #expect(target(t, .space(b), 10) == nil)
    }

    @Test func gapInsideDraggedDirectoryIsNil() {
        var t = SpaceTree(spaces: [a, b])
        let outer = SpaceDirectory(name: "outer")
        let inner = SpaceDirectory(name: "inner")
        t.wrap(a, in: outer)
        t.createDirectory(inner, in: outer.id)
        _ = t.move(.space(a), to: inner.id, at: 0)
        #expect(t.rows.map(\.node) == [.directory(outer.id), .directory(inner.id), .space(a), .space(b)])
        let dragging = SidebarNodeID.directory(outer.id)
        #expect(target(t, dragging, 41) == nil)
        #expect(target(t, dragging, 21) == nil)
        #expect(target(t, dragging, 30) == nil)
    }

    @Test func collapsedDirectoryAcceptsInto() {
        let (t, d) = withDirectory(collapsed: true)
        #expect(target(t, .space(a), 30) == .into(d.id))
    }

    @Test func gapAfterCollapsedDirectoryIsOuterSibling() {
        let (t, _) = withDirectory(collapsed: true)
        #expect(target(t, .space(a), 41) == .gap(parent: nil, index: 1, depth: 0, lineY: 40))
    }

    @Test func indexIsAdjustedWhenDraggedPrecedesInSameParent() {
        let t = SpaceTree(spaces: [a, b, c, e])
        if case .gap(_, let index, _, _)? = target(t, .space(a), 61) {
            #expect(index == 2)
        } else {
            Issue.record("gap になるはず")
        }
    }
}
